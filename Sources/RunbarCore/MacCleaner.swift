import Darwin
import Foundation

/// Carries out a finding's steps, each one checked again right before it runs. A path only goes if
/// it is inside a place Runbar knows, is not one of the folders a Mac is built on, and is not a link.
public enum MacCleaner {
    public struct Refused: Error, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    /// Folders that never go themselves, whatever a finding says.
    public static func protected(_ probe: ToolProbe) -> Set<String> {
        let h = Paths.home
        var out: Set<String> = ["/", "/Applications", "/Library", "/System", "/Users", "/private", "/usr", "/bin", "/sbin", "/opt", "/Volumes", h]
        for rel in ["Library", "Library/Caches", "Library/Application Support", "Library/Containers", "Library/Group Containers",
                    "Library/Preferences", "Library/Logs", "Library/Developer", "Library/Developer/Xcode", "Library/Mobile Documents",
                    "Library/CloudStorage", "Library/Mail", "Library/Messages", "Library/Keychains", "Desktop", "Documents", "Downloads",
                    "Pictures", "Movies", "Music", "Public", "Applications", "Developer", ".ssh", ".gnupg", ".config", ".local",
                    ".local/share", ".cache", ".cache/huggingface", ".cache/huggingface/token", ".Trash", ".npm", ".cargo", ".cargo/bin",
                    ".colima", ".ollama", ".lmstudio", "go", "Library/Developer/Xcode/Archives",
                    "Library/Developer/Xcode/Archives/Kept dSYMs"] {
            out.insert(h + "/" + rel)
        }
        return out
    }

    /// Where Runbar may delete for good. `inside`: anything strictly below. `exact`: that path only.
    public static func deletable(_ probe: ToolProbe) -> (inside: [String], exact: Set<String>) {
        let h = Paths.home
        let lib = h + "/Library"
        let cacheHome = probe.env["XDG_CACHE_HOME"].map(Paths.expand) ?? h + "/.cache"
        var inside = [lib + "/Caches", lib + "/Logs", lib + "/Developer/Xcode", lib + "/Developer/CoreSimulator/Caches", cacheHome,
                      h + "/.cache", h + "/.colima/_lima", h + "/.local/share/claude/versions", h + "/.Trash",
                      h + "/.lmstudio/models", h + "/.cargo/registry", h + "/.cargo/git"]
        inside.append(probe.env["OLLAMA_MODELS"].map(Paths.expand) ?? h + "/.ollama/models")
        if let cargo = probe.env["CARGO_HOME"].map(Paths.expand) { inside += [cargo + "/registry", cargo + "/git"] }
        if let hf = probe.env["HF_HUB_CACHE"].map(Paths.expand) { inside.append(hf) }
        if let hf = probe.env["HF_HOME"].map(Paths.expand) { inside.append(hf + "/hub") }
        let npm = probe.env["npm_config_cache"].map(Paths.expand) ?? h + "/.npm"
        var exact: Set<String> = [npm + "/_cacache", npm + "/_npx", h + "/.yarn/berry/cache", h + "/.bun/install/cache",
                                  lib + "/Application Support/Claude/vm_bundles",
                                  lib + "/Application Support/Google/GoogleUpdater/crx_cache",
                                  lib + "/Application Support/Google/Chrome/OptGuideOnDeviceModel"]
        for key in ["UV_CACHE_DIR", "GOCACHE"] { if let v = probe.env[key] { exact.insert(Paths.expand(v)) } }
        return (inside, exact)
    }

    /// An app's cache folder inside its Application Support folder or its container.
    static func isAppSupportCache(_ path: String) -> Bool {
        let lib = Paths.home + "/Library"
        let name = (path as NSString).lastPathComponent
        guard MacScanner.appSupportCacheNames.contains(name) else { return false }
        let parent = (path as NSString).deletingLastPathComponent
        let grand = (parent as NSString).deletingLastPathComponent
        if grand == lib + "/Application Support" { return true }
        // ~/Library/Containers/<id>/Data/Library/Application Support/<app>/<cache>
        return grand.hasPrefix(lib + "/Containers/") && grand.hasSuffix("/Data/Library/Application Support")
    }

    static func isContainerCaches(_ path: String) -> Bool {
        let lib = Paths.home + "/Library"
        return path.hasPrefix(lib + "/Containers/") && path.hasSuffix("/Data/Library/Caches")
    }

    public static func checkDeletable(_ path: String, probe: ToolProbe) throws -> String {
        let target = DiskScanner.standard(path)
        if protected(probe).contains(target) { throw Refused("Runbar never deletes \(Paths.abbreviate(target)) itself") }
        let places = deletable(probe)
        let allowed = places.exact.contains(target) || places.inside.contains { target.hasPrefix($0 + "/") }
            || isAppSupportCache(target) || isContainerCaches(target)
        guard allowed else { throw Refused("\(Paths.abbreviate(target)) isn't a place Runbar clears") }
        var st = stat()
        if lstat(target, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw Refused("\(Paths.abbreviate(target)) is a link; Runbar leaves links alone")
        }
        return target
    }

    /// Deletes for good. A path that is already gone counts as done.
    public static func delete(_ path: String, probe: ToolProbe) throws {
        let target = try checkDeletable(path, probe: probe)
        guard DiskSize.exists(target) else { return }
        do {
            try FileManager.default.removeItem(atPath: target)
        } catch {
            // Read-only files (a module cache) stop removeItem: make them writable and try once more.
            DiskSize.walk(target) { p, st in chmod(p, (st.st_mode & 0o7777) | S_IWUSR | ((st.st_mode & S_IFMT) == S_IFDIR ? S_IXUSR : 0)) }
            do { try FileManager.default.removeItem(atPath: target) } catch {
                throw Refused("couldn't delete \(Paths.abbreviate(target)): \(error.localizedDescription)")
            }
        }
    }

    /// Deletes the files under `root` not changed in `days` days, outside `keep`. Folders stay.
    @discardableResult
    public static func deleteOld(_ root: String, days: Int, keep: [String], probe: ToolProbe) throws -> (files: Int, bytes: UInt64) {
        let base = DiskScanner.standard(root)
        guard base == Paths.home + "/Library/Logs" else { throw Refused("Runbar only clears old files in ~/Library/Logs") }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970
        var doomed: [(String, UInt64)] = []
        DiskSize.walk(base) { path, st in
            guard (st.st_mode & S_IFMT) == S_IFREG, TimeInterval(st.st_mtimespec.tv_sec) < cutoff,
                  !keep.contains(where: { path.hasPrefix($0 + "/") }) else { return }
            doomed.append((path, UInt64(st.st_blocks) * 512))
        }
        var files = 0
        var bytes: UInt64 = 0
        for (path, size) in doomed where unlink(path) == 0 {
            files += 1
            bytes += size
        }
        return (files, bytes)
    }

    /// Moves to the Trash. Only inside the home folder (or a second Xcode in /Applications), never one
    /// of the folders a home is built on.
    public static func trash(_ path: String, probe: ToolProbe) throws {
        let target = DiskScanner.standard(path)
        let h = Paths.home
        let xcode = target.hasPrefix("/Applications/Xcode") && target.hasSuffix(".app") && !target.dropFirst(14).contains("/")
        guard xcode || (target.hasPrefix(h + "/") && target.split(separator: "/").count >= h.split(separator: "/").count + 2) else {
            throw Refused("\(Paths.abbreviate(target)) isn't something Runbar moves to the Trash")
        }
        if protected(probe).contains(target) { throw Refused("Runbar never moves \(Paths.abbreviate(target)) to the Trash") }
        if target.hasPrefix(h + "/.Trash/") { return }
        guard DiskSize.exists(target) else { return }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: target), resultingItemURL: nil)
        } catch {
            throw Refused("couldn't move \(Paths.abbreviate(target)) to the Trash: \(error.localizedDescription)")
        }
    }

    /// Where the dSYMs of archives sent to the Trash are kept.
    public static var keptDSYMs: String { Paths.home + "/Library/Developer/Xcode/Archives/Kept dSYMs" }

    /// An Xcode archive to the Trash, its dSYMs copied out first so crash reports still turn back into code.
    public static func trashArchive(_ path: String, probe: ToolProbe) throws {
        let target = DiskScanner.standard(path)
        guard target.hasPrefix(Paths.home + "/Library/Developer/Xcode/Archives/"), target.hasSuffix(".xcarchive") else {
            throw Refused("\(Paths.abbreviate(target)) isn't an Xcode archive")
        }
        let dsyms = target + "/dSYMs"
        if !DiskSize.children(dsyms).isEmpty {
            let name = ((target as NSString).lastPathComponent as NSString).deletingPathExtension
            let day = ((target as NSString).deletingLastPathComponent as NSString).lastPathComponent
            let dest = keptDSYMs + "/" + day + "/" + name
            let fm = FileManager.default
            if !DiskSize.exists(dest) {
                do {
                    try fm.createDirectory(atPath: (dest as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try fm.copyItem(atPath: dsyms, toPath: dest)
                } catch {
                    throw Refused("couldn't keep the dSYMs of \(name), so its archive stays: \(error.localizedDescription)")
                }
            }
        }
        try trash(target, probe: probe)
    }

    /// Deletes an Ollama model the way `ollama rm` does: the manifest, then each blob no other manifest names.
    public static func removeOllamaModel(manifest: String, models: String, probe: ToolProbe) throws {
        let base = DiskScanner.standard(models)
        let file = DiskScanner.standard(manifest)
        guard file.hasPrefix(base + "/manifests/"), DiskScanner.standard(probe.env["OLLAMA_MODELS"].map(Paths.expand) ?? Paths.home + "/.ollama/models") == base else {
            throw Refused("\(Paths.abbreviate(file)) isn't an Ollama manifest")
        }
        guard let digests = MacScanner.ollamaDigests(file) else { return }
        guard unlink(file) == 0 || errno == ENOENT else { throw Refused("couldn't delete \(Paths.abbreviate(file))") }
        var used = Set<String>()
        if let walker = FileManager.default.enumerator(atPath: base + "/manifests") {
            while let rel = walker.nextObject() as? String {
                if let other = MacScanner.ollamaDigests(base + "/manifests/" + rel) { used.formUnion(other.keys) }
            }
        }
        for digest in digests.keys where !used.contains(digest) {
            let blob = base + "/blobs/" + digest.replacingOccurrences(of: ":", with: "-")
            guard !blob.contains("..") else { continue }
            unlink(blob)
        }
        // Empty tag and model folders go too, so `ollama list` doesn't show them.
        var dir = (file as NSString).deletingLastPathComponent
        while dir.hasPrefix(base + "/manifests/"), DiskSize.children(dir).isEmpty {
            rmdir(dir)
            dir = (dir as NSString).deletingLastPathComponent
        }
    }

    /// Empties the Trash for good. Needs Full Disk Access; without it Finder does it (`emptyTrashScript`).
    public static func emptyTrash(probe: ToolProbe) throws {
        let trash = Paths.home + "/.Trash"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: trash) else {
            throw Refused("Runbar can't open the Trash without Full Disk Access")
        }
        for name in names { try delete(trash + "/" + name, probe: probe) }
    }

    public static let emptyTrashScript = "tell application \"Finder\" to empty trash"

    // MARK: - Password

    /// One root script for every step that needs the password, so macOS asks once. Each step reports
    /// its exit code on a line of its own (`@@<index> <code>`), followed by its last lines of output.
    public static func adminScript(_ commands: [String]) -> String {
        commands.enumerated().map { index, command in
            "out=$( { \(command) ; } 2>&1 ); s=$?; printf '@@%d %d\\n' \(index) $s; printf '%s\\n' \"$out\" | /usr/bin/tail -n 3 | /usr/bin/sed 's/^/@@> /'"
        }.joined(separator: "\n")
    }

    public struct AdminResult: Sendable {
        /// The exit code of each command, in order. Nil for one that never ran.
        public var codes: [Int32?]
        public var output: [Int: [String]]
        public var cancelled: Bool
    }

    /// Runs `commands` as root behind one password prompt. Blocks until the person answers and the
    /// commands finish.
    public static func runAdmin(_ commands: [String], prompt: String) -> AdminResult {
        let script = "do shell script \"\(appleScriptEscaped(adminScript(commands)))\" with prompt \"\(appleScriptEscaped(prompt))\" with administrator privileges"
        let result = Command.run(["/usr/bin/osascript", "-e", script], timeout: 3600, mergeErrors: true)
        var codes = [Int32?](repeating: nil, count: commands.count)
        var output: [Int: [String]] = [:]
        var current: Int?
        for line in result.output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init) {
            if line.hasPrefix("@@> ") {
                if let current { output[current, default: []].append(String(line.dropFirst(4))) }
            } else if line.hasPrefix("@@") {
                let parts = line.dropFirst(2).split(separator: " ")
                if parts.count == 2, let i = Int(parts[0]), let code = Int32(parts[1]), i < codes.count {
                    codes[i] = code
                    current = i
                }
            }
        }
        let cancelled = result.status != 0 && codes.allSatisfy { $0 == nil } && result.output.contains("-128")
        return AdminResult(codes: codes, output: output, cancelled: cancelled)
    }

    /// Measures folders only root can read (`du -skx`), behind one password prompt. Path → bytes.
    public static func measureAsRoot(_ script: String, prompt: String) -> [String: UInt64]? {
        let full = "do shell script \"\(appleScriptEscaped(script))\" with prompt \"\(appleScriptEscaped(prompt))\" with administrator privileges"
        let result = Command.run(["/usr/bin/osascript", "-e", full], timeout: 600)
        guard result.status == 0 else { return nil }
        var out: [String: UInt64] = [:]
        for line in result.output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let cols = line.split(separator: "\t", maxSplits: 1).map(String.init)
            if cols.count == 2, let kb = UInt64(cols[0]) { out[cols[1]] = kb * 1024 }
        }
        return out
    }

    static func appleScriptEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

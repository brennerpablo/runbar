import Darwin
import Foundation

/// What happens after a finding is cleared. It decides how a finding is grouped, whether Runbar ever
/// picks it for you and where it goes: deleted, or moved to the Trash.
public enum Afterwards: String, Sendable, CaseIterable, Comparable {
    /// Caches and logs. Nothing of yours; each app or tool fills them again.
    case rebuilds
    /// Downloads or rebuilds on next use: VMs, simulator runtimes, models, old versions.
    case comesBack
    /// Your files. Never picked for you, and they go to the Trash.
    case yourCall
    /// System items. One password prompt covers the whole basket.
    case password

    public var title: String {
        switch self {
        case .rebuilds: return "Rebuilds itself"
        case .comesBack: return "Comes back"
        case .yourCall: return "Your call"
        case .password: return "Needs your password"
        }
    }

    public var note: String {
        switch self {
        case .rebuilds: return "nothing of yours"
        case .comesBack: return "downloads or rebuilds"
        case .yourCall: return "goes to the Trash"
        case .password: return "asked once"
        }
    }

    private var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (a: Afterwards, b: Afterwards) -> Bool { a.order < b.order }
}

/// Where on the Mac a finding was found. Each one is measured on its own and has its own screen,
/// except the three kinds of cache, which share one.
public enum MacSection: String, Sendable, CaseIterable, Identifiable {
    case devCaches, appCaches, logs, vms, xcode, models, worktrees, largeFiles, leftovers, trash, photos, system

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .devCaches: return "Dev tool caches"
        case .appCaches: return "App caches"
        case .logs: return "Logs and crash reports"
        case .vms: return "Docker and VMs"
        case .xcode: return "Xcode and simulators"
        case .models: return "AI models"
        case .worktrees: return "Agent worktrees"
        case .largeFiles: return "Large files"
        case .leftovers: return "Leftovers of removed apps"
        case .trash: return "Trash"
        case .photos: return "Photos library"
        case .system: return "System"
        }
    }
}

/// One thing Runbar does to clear a finding. The dry run in the basket lists them as they are.
public enum CleanStep: Sendable, Equatable {
    /// Deletes a folder or a file for good, after `MacCleaner` checks it is one of the places it knows.
    case delete(String)
    /// Deletes the files under a folder that haven't changed in `days` days. Folders stay.
    case deleteOld(String, days: Int, keep: [String])
    /// Moves it to the Trash.
    case trash(String)
    /// An Xcode archive to the Trash, its dSYMs copied out first.
    case trashArchive(String)
    /// An Ollama model: its manifest, then the blobs no other model uses.
    case ollamaModel(manifest: String, models: String)
    /// Empties the Trash, for good.
    case emptyTrash
    /// A tool's own command, in the login shell (`brew cleanup --prune=all`).
    case run(String)
    /// A command run as root. Every one in the basket shares one password prompt.
    case admin(String, says: String)
    /// A linked git worktree, with `git worktree remove` once `WorktreeCleaner` has checked it again.
    case removeWorktree(path: String, repo: String)

    public var needsPassword: Bool {
        if case .admin = self { return true }
        return false
    }

    public var movesToTrash: Bool {
        switch self {
        case .trash, .trashArchive: return true
        default: return false
        }
    }

    /// The dry run's line: what Runbar runs or deletes, as it is.
    public var describe: String {
        switch self {
        case .delete(let path): return "deletes \(Paths.abbreviate(path))"
        case .deleteOld(let path, let days, _): return "deletes files in \(Paths.abbreviate(path)) older than \(days) days"
        case .trash(let path): return "moves \(Paths.abbreviate(path)) to the Trash"
        case .trashArchive(let path): return "copies the dSYMs out, then moves \(Paths.abbreviate(path)) to the Trash"
        case .ollamaModel(let manifest, _): return "deletes the manifest \(Paths.abbreviate(manifest)) and the layers no other model uses"
        case .emptyTrash: return "empties the Trash"
        case .run(let command): return command
        case .admin(_, let says): return "with your password: \(says)"
        case .removeWorktree(let path, _): return "checks \(Paths.abbreviate(path)) again, then git worktree remove · the branch stays"
        }
    }
}

/// An app that has to be closed before a finding is cleared.
public struct AppRef: Sendable, Hashable {
    public var name: String
    public var bundleID: String?

    public init(name: String, bundleID: String?) {
        self.name = name
        self.bundleID = bundleID
    }
}

/// Something on the Mac that can be cleared, with its size and the steps that clear it.
public struct MacFinding: Sendable, Identifiable, Equatable {
    public var id: String
    public var section: MacSection
    public var after: Afterwards
    /// Heading inside its screen ("Dev tools", "Simulators", "Ollama").
    public var group: String?
    public var name: String
    /// Second line: where it is, or what it is.
    public var detail: String
    public var bytes: UInt64
    /// Snapshots: macOS doesn't say how much each one holds.
    public var sizeKnown = true
    public var steps: [CleanStep]
    /// Apps that quit first. Runbar asks; one that refuses keeps its finding.
    public var apps: [AppRef] = []
    /// Part of the usual set: what the screen's big button adds. Your files never are.
    public var picked: Bool
    public var lastUsed: Date?
    /// What to do after it's gone ("npx playwright install").
    public var then: String?
    /// What stays next to it ("WebStorage: your extensions' data").
    public var keeps: String?
    /// How it comes back, for the report.
    public var comesBack: String?
    /// What it costs, said before it's added (Colima's volumes).
    public var warning: String?
    /// False for what's only shown so the numbers add up (Photos, Apple Intelligence).
    public var addable = true

    public init(id: String, section: MacSection, after: Afterwards, group: String? = nil, name: String, detail: String,
                bytes: UInt64, steps: [CleanStep], picked: Bool) {
        self.id = id
        self.section = section
        self.after = after
        self.group = group
        self.name = name
        self.detail = detail
        self.bytes = bytes
        self.steps = steps
        self.picked = picked && after != .yourCall
    }

    public var needsPassword: Bool { steps.contains(where: \.needsPassword) }
    public var movesToTrash: Bool { steps.contains(where: \.movesToTrash) }
}

// MARK: - Commands

/// Runs a tool and reads what it prints, with a time limit. Blocks: callers are on a background queue.
public enum Command {
    public struct Result: Sendable {
        public var status: Int32
        public var output: String
        public var timedOut: Bool
    }

    @discardableResult
    public static func run(_ argv: [String], timeout: TimeInterval = 30, environment: [String: String]? = nil,
                           directory: String? = nil, mergeErrors: Bool = false) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: argv[0])
        p.arguments = Array(argv.dropFirst())
        if let environment { p.environment = environment }
        if let directory { p.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true) }
        let out = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = mergeErrors ? out : FileHandle.nullDevice
        do { try p.run() } catch { return Result(status: 127, output: "", timedOut: false) }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let timedOut = !timer.isCancelled && p.terminationReason == .uncaughtSignal
        timer.cancel()
        return Result(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self), timedOut: timedOut)
    }

    /// In the person's login shell, where their tools are on the PATH, from the home folder: an app
    /// starts in `/`, which is read-only, and `pnpm store path` and `pnpm store prune` fail there (EROFS).
    @discardableResult
    public static func shell(_ shell: String, _ script: String, timeout: TimeInterval = 30, mergeErrors: Bool = false) -> Result {
        var env = ProcessInfo.processInfo.environment
        for key in ["__CFBundleIdentifier", "XPC_SERVICE_NAME", "XPC_FLAGS", "TERM_SESSION_ID", "OLDPWD", "PWD"] { env[key] = nil }
        env["CI"] = "1"
        return run([shell, "-l", "-c", script], timeout: timeout, environment: env, directory: Paths.home, mergeErrors: mergeErrors)
    }
}

// MARK: - The person's tools

/// Where the person's tools are and where they keep their caches, read once from the login shell
/// (`$HF_HOME`, `pnpm store path`), so a cache that was moved is still found.
public struct ToolProbe: Sendable, Equatable {
    public var tools: [String: String] = [:]
    public var env: [String: String] = [:]
    public var values: [String: String] = [:]

    public init(tools: [String: String] = [:], env: [String: String] = [:], values: [String: String] = [:]) {
        self.tools = tools
        self.env = env
        self.values = values
    }

    public func has(_ tool: String) -> Bool { tools[tool] != nil }

    static let toolNames = ["npm", "pnpm", "yarn", "bun", "brew", "uv", "go", "colima", "docker", "ollama", "git"]
    static let envNames = ["HF_HOME", "HF_HUB_CACHE", "OLLAMA_MODELS", "XDG_CACHE_HOME", "npm_config_cache", "UV_CACHE_DIR",
                           "GOCACHE", "GOMODCACHE", "CARGO_HOME", "CODEX_HOME"]

    public static func read(shell: String) -> ToolProbe {
        let script = """
        for t in \(toolNames.joined(separator: " ")); do p=$(command -v "$t" 2>/dev/null); [ -n "$p" ] && printf 'tool.%s=%s\\n' "$t" "$p"; done
        for v in \(envNames.joined(separator: " ")); do x=$(printenv "$v"); [ -n "$x" ] && printf 'env.%s=%s\\n' "$v" "$x"; done
        command -v pnpm >/dev/null 2>&1 && printf 'value.pnpmStore=%s\\n' "$(pnpm store path 2>/dev/null)"
        command -v colima >/dev/null 2>&1 && colima delete --help 2>&1 | grep -q -- '--data' && printf 'value.colimaData=1\\n'
        command -v colima >/dev/null 2>&1 && colima status >/dev/null 2>&1 && printf 'value.colimaRunning=1\\n'
        true
        """
        let result = Command.shell(shell, script, timeout: 20)
        var probe = ToolProbe()
        for line in result.output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[1].trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if parts[0].hasPrefix("tool.") { probe.tools[String(parts[0].dropFirst(5))] = parts[1] }
            if parts[0].hasPrefix("env.") { probe.env[String(parts[0].dropFirst(4))] = parts[1] }
            if parts[0].hasPrefix("value.") { probe.values[String(parts[0].dropFirst(6))] = parts[1] }
        }
        return probe
    }
}

// MARK: - Installed apps

/// The apps on this Mac by bundle ID, read from their Info.plist: to name caches and to tell a
/// removed app's leftovers from an installed app's folders.
public struct InstalledApps: Sendable {
    public struct App: Sendable, Equatable {
        public var bundleID: String
        public var name: String
        public var path: String
        public var version: String?
    }

    /// Lowercased bundle ID → app.
    public var byID: [String: App] = [:]
    /// Lowercased app names, with and without spaces.
    public var names: Set<String> = []
    /// Lowercased first two parts of each bundle ID ("com.google"): a vendor with an app still here.
    public var vendors: Set<String> = []

    public init() {}

    public func app(_ bundleID: String) -> App? { byID[bundleID.lowercased()] }

    /// Installed, or a helper of an installed app (`com.microsoft.VSCode.ShipIt`).
    public func owns(_ id: String) -> Bool {
        let id = id.lowercased()
        if byID[id] != nil { return true }
        var parts = id.split(separator: ".")
        while parts.count > 2 {
            parts.removeLast()
            if byID[parts.joined(separator: ".")] != nil { return true }
        }
        return byID.keys.contains { $0.hasPrefix(id + ".") }
    }

    public func vendorHere(_ id: String) -> Bool {
        let parts = id.lowercased().split(separator: ".")
        guard parts.count >= 2 else { return false }
        return vendors.contains(parts.prefix(2).joined(separator: "."))
    }

    public static func read() -> InstalledApps {
        var index = InstalledApps()
        let fm = FileManager.default
        let home = Paths.home
        var roots = ["/Applications", home + "/Applications", "/System/Applications", "/System/Library/CoreServices",
                     "/Library/Application Support", "/Applications/Utilities", "/System/Applications/Utilities"]
        roots.append(contentsOf: (try? fm.contentsOfDirectory(atPath: "/Applications"))?
            .filter { !$0.hasSuffix(".app") }.map { "/Applications/" + $0 } ?? [])
        var seen = Set<String>()
        func add(_ appPath: String, depth: Int) {
            guard seen.insert(appPath).inserted, let info = NSDictionary(contentsOfFile: appPath + "/Contents/Info.plist") else { return }
            if let id = info["CFBundleIdentifier"] as? String {
                // The name Finder and the Dock show: "Visual Studio Code", not its CFBundleName "Code".
                let fileName = ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension
                let plistName = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
                let name = fileName.count >= (plistName?.count ?? 0) || plistName == nil ? fileName : plistName!
                let app = App(bundleID: id, name: name, path: appPath, version: info["CFBundleShortVersionString"] as? String)
                if index.byID[id.lowercased()] == nil || depth == 0 { index.byID[id.lowercased()] = app }
                for n in [name, fileName, plistName ?? name] {
                    index.names.insert(n.lowercased())
                    index.names.insert(n.lowercased().replacingOccurrences(of: " ", with: ""))
                }
                let parts = id.lowercased().split(separator: ".")
                if parts.count >= 2 { index.vendors.insert(parts.prefix(2).joined(separator: ".")) }
            }
            // Helpers and login items inside the app have bundle IDs of their own.
            guard depth < 2 else { return }
            for sub in ["Contents/Library/LoginItems", "Contents/Helpers", "Contents/Frameworks", "Contents/Library/Helpers", "Contents/MacOS"] {
                for name in (try? fm.contentsOfDirectory(atPath: appPath + "/" + sub)) ?? [] where name.hasSuffix(".app") {
                    add(appPath + "/" + sub + "/" + name, depth: depth + 1)
                }
            }
        }
        for root in roots {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where name.hasSuffix(".app") {
                add(root + "/" + name, depth: 0)
            }
        }
        // Apps anywhere else Spotlight knows (a second Xcode in Downloads, apps on another volume).
        let found = Command.run(["/usr/bin/mdfind", "kMDItemContentType == 'com.apple.application-bundle'"], timeout: 15)
        for line in found.output.split(whereSeparator: \.isNewline) {
            let path = String(line)
            if !path.contains(".app/") { add(path, depth: 1) }
        }
        return index
    }
}

// MARK: - Measuring

public enum DiskSize {
    /// Space the folder or file takes on disk (allocated blocks, hard links counted once), like `du -sk`.
    /// `onlyUnlinked` counts only files no other path links to: what deleting really frees in a
    /// store whose files are hard-linked into projects (pnpm).
    public static func of(_ path: String, onlyUnlinked: Bool = false) -> UInt64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR { return UInt64(st.st_blocks) * 512 }
        if !onlyUnlinked { return DiskScanner.allocatedSize(path) }
        var total: UInt64 = 0
        walk(path) { _, st in
            if (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink <= 1 { total += UInt64(st.st_blocks) * 512 }
        }
        return total
    }

    public static func of(_ paths: [String]) -> UInt64 {
        paths.reduce(0) { $0 + of($1) }
    }

    /// Calls `body` for every file and folder under `path`, without following links or leaving the volume.
    public static func walk(_ path: String, _ body: (String, stat) -> Void) {
        guard let cpath = strdup(path) else { return }
        defer { free(cpath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cpath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(fts) }
        while let entry = fts_read(fts) {
            let info = Int32(entry.pointee.fts_info)
            guard info != FTS_DP, info != FTS_DNR, info != FTS_ERR, info != FTS_NS, let st = entry.pointee.fts_statp?.pointee else { continue }
            body(String(cString: entry.pointee.fts_path), st)
        }
    }

    /// The latest time anything under `path` was read, for "last used".
    public static func lastRead(_ path: String, limit: Int = 4000) -> Date? {
        var latest: Int = 0
        var count = 0
        walk(path) { _, st in
            guard count < limit else { return }
            count += 1
            if (st.st_mode & S_IFMT) == S_IFREG { latest = max(latest, st.st_atimespec.tv_sec) }
        }
        return latest > 0 ? Date(timeIntervalSince1970: TimeInterval(latest)) : nil
    }

    public static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    public static func isDirectory(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    public static func children(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
    }
}

public enum DiskAccess {
    /// Runbar can read what macOS hides without Full Disk Access (the Trash, Mail, Safari, every
    /// app's container). Opening the TCC database is the one test that doesn't ask anything.
    public static func hasFullDiskAccess() -> Bool {
        let probes = [Paths.home + "/Library/Application Support/com.apple.TCC/TCC.db", Paths.home + "/Library/Safari/Bookmarks.plist"]
        for path in probes {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return true
            }
        }
        return false
    }

    public static let settingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
}

public struct VolumeSpace: Sendable, Equatable {
    public var capacity: UInt64
    /// Free for anything, what macOS can purge on its own included (what Finder shows).
    public var free: UInt64
    /// Free right now, without purging.
    public var available: UInt64

    public init(capacity: UInt64, free: UInt64, available: UInt64) {
        self.capacity = capacity
        self.free = free
        self.available = min(available, free)
    }

    public var purgeable: UInt64 { free > available ? free - available : 0 }
    public var used: UInt64 { capacity > free ? capacity - free : 0 }

    public static func read() -> VolumeSpace? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey]
        guard let values = try? URL(fileURLWithPath: Paths.home).resourceValues(forKeys: keys),
              let capacity = values.volumeTotalCapacity else { return nil }
        let free = values.volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) } ?? 0
        let available = values.volumeAvailableCapacity.map { UInt64(max(0, $0)) } ?? free
        return VolumeSpace(capacity: UInt64(max(0, capacity)), free: free, available: min(available, free))
    }
}

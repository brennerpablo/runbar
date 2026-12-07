import CoreServices
import Darwin
import Foundation

/// What a scan of the Mac needs, read once and shared by every section.
public struct MacScanContext: Sendable {
    public var probe: ToolProbe
    public var apps: InstalledApps
    public var fullDiskAccess: Bool
    /// Bundle IDs of the apps open right now.
    public var running: Set<String>
    /// The login shell, for tools that answer only there (`docker`).
    public var shell: String
    /// The projects' folders in config.json: where Agent worktrees looks for repositories first.
    public var repoHints: [String]
    public var now: Date

    public init(probe: ToolProbe, apps: InstalledApps, fullDiskAccess: Bool, running: Set<String>, shell: String,
                repoHints: [String] = [], now: Date = Date()) {
        self.probe = probe
        self.repoHints = repoHints
        self.shell = shell
        self.apps = apps
        self.fullDiskAccess = fullDiskAccess
        self.running = running
        self.now = now
    }

    var home: String { Paths.home }
    func h(_ rel: String) -> String { Paths.home + "/" + rel }
    var cacheHome: String { probe.env["XDG_CACHE_HOME"].map(Paths.expand) ?? h(".cache") }
    var library: String { h("Library") }
}

/// Measures the places on a Mac that fill up, section by section. Reads only.
public enum MacScanner {
    public static func scan(_ section: MacSection, _ ctx: MacScanContext) -> [MacFinding] {
        let found: [MacFinding]
        switch section {
        case .devCaches: found = devCaches(ctx)
        case .appCaches: found = appCaches(ctx)
        case .logs: found = logs(ctx)
        case .vms: found = vms(ctx)
        case .xcode: found = xcode(ctx)
        case .models: found = models(ctx)
        case .worktrees: found = worktrees(ctx)
        case .largeFiles: found = largeFiles(ctx)
        case .leftovers: found = leftovers(ctx)
        case .trash: found = trash(ctx)
        case .photos: found = photos(ctx)
        case .system: found = system(ctx)
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.id).inserted }.sorted { $0.bytes > $1.bytes }
    }

    static let mb: UInt64 = 1_000_000

    // MARK: - Dev tool caches

    /// Folders in ~/Library/Caches that a dev tool rule covers, so App caches leaves them alone.
    static let devCacheNames: Set<String> = [
        "Homebrew", "pip", "pnpm", "Yarn", "ms-playwright", "node-gyp", "typescript", "CocoaPods", "go-build", "deno",
        "turbo", "org.swift.swiftpm", "pypoetry", "electron", "electron-builder", "Cypress", "colima", "Google",
        "com.anthropic.claudefordesktop.ShipIt",
    ]

    static func devCaches(_ ctx: MacScanContext) -> [MacFinding] {
        let lib = ctx.library
        let caches = lib + "/Caches"
        var out: [MacFinding] = []

        func rule(_ id: String, _ name: String, _ paths: [String], after: Afterwards = .rebuilds,
                  steps custom: [CleanStep]? = nil, unlinked: Set<String> = [], apps: [AppRef] = [],
                  then: String? = nil, comesBack: String? = nil, keeps: String? = nil, detail: String? = nil) {
            let present = paths.filter(DiskSize.exists)
            guard !present.isEmpty else { return }
            let bytes = present.reduce(UInt64(0)) { $0 + DiskSize.of($1, onlyUnlinked: unlinked.contains($1)) }
            guard bytes >= mb else { return }
            var f = MacFinding(id: "dev." + id, section: .devCaches, after: after, group: "Dev tools", name: name,
                               detail: detail ?? present.map(Paths.abbreviate).joined(separator: ", "), bytes: bytes,
                               steps: custom ?? present.map { .delete($0) }, picked: true)
            f.apps = apps
            f.then = then
            f.comesBack = comesBack
            f.keeps = keeps
            out.append(f)
        }

        let p = ctx.probe
        let npm = p.env["npm_config_cache"].map(Paths.expand) ?? ctx.h(".npm")
        rule("npm", "npm", [npm + "/_cacache", npm + "/_npx"])

        let pnpmMeta = caches + "/pnpm"
        if p.has("pnpm"), let store = p.values["pnpmStore"].map(Paths.expand), DiskSize.exists(store) {
            let steps: [CleanStep] = [.run("pnpm store prune")] + (DiskSize.exists(pnpmMeta) ? [.delete(pnpmMeta)] : [])
            rule("pnpm", "pnpm store", [store, pnpmMeta], steps: steps, unlinked: [store],
                 detail: "\(Paths.abbreviate(store)) · what no project links to")
        } else {
            rule("pnpm", "pnpm", [pnpmMeta])
        }
        rule("yarn", "Yarn", [caches + "/Yarn", ctx.h(".yarn/berry/cache")])
        rule("bun", "Bun", [ctx.h(".bun/install/cache")])
        let brew = caches + "/Homebrew"
        rule("brew", "Homebrew", [brew], steps: p.has("brew") ? [.run("brew cleanup --prune=all"), .delete(brew)] : [.delete(brew)],
             detail: Paths.abbreviate(brew) + (p.has("brew") ? " · and old versions" : ""))
        let uv = p.env["UV_CACHE_DIR"].map(Paths.expand) ?? ctx.cacheHome + "/uv"
        rule("uv", "uv", [uv], steps: p.has("uv") ? [.run("uv cache clean")] : nil)
        rule("pip", "pip", [caches + "/pip"])
        rule("poetry", "Poetry", [caches + "/pypoetry/cache", caches + "/pypoetry/artifacts"],
             keeps: "its virtualenvs, in the same folder")
        rule("cocoapods", "CocoaPods", [caches + "/CocoaPods"])
        rule("playwright", "Playwright browsers", [caches + "/ms-playwright"], after: .comesBack,
             then: "npx playwright install", comesBack: "run npx playwright install before the next test run")
        rule("gocache", "Go build cache", [p.env["GOCACHE"].map(Paths.expand) ?? caches + "/go-build"])
        if p.has("go") {
            let mod = p.env["GOMODCACHE"].map(Paths.expand) ?? ctx.h("go/pkg/mod")
            rule("gomod", "Go modules", [mod], after: .comesBack, steps: [.run("go clean -modcache")],
                 comesBack: "go downloads the modules again on the next build")
        }
        let cargo = p.env["CARGO_HOME"].map(Paths.expand) ?? ctx.h(".cargo")
        rule("cargo", "Cargo", [cargo + "/registry/cache", cargo + "/registry/src", cargo + "/git/checkouts"], after: .comesBack,
             comesBack: "cargo downloads the crates again on the next build", keeps: "~/.cargo/bin and your credentials",
             detail: "\(Paths.abbreviate(cargo))/registry, git/checkouts")
        rule("swiftpm", "Swift packages", [caches + "/org.swift.swiftpm"])
        rule("derived", "Xcode DerivedData", [lib + "/Developer/Xcode/DerivedData"],
             apps: [AppRef(name: "Xcode", bundleID: "com.apple.dt.Xcode")])
        rule("nodegyp", "node-gyp", [caches + "/node-gyp"])
        rule("typescript", "TypeScript", [caches + "/typescript"])
        rule("prisma", "Prisma engines", [ctx.cacheHome + "/prisma"], after: .comesBack, comesBack: "Prisma downloads its engines again")
        rule("deno", "Deno", [caches + "/deno"])
        rule("turbo", "Turborepo", [caches + "/turbo"])
        rule("electron", "Electron downloads", [caches + "/electron", caches + "/electron-builder"])
        rule("cypress", "Cypress", [caches + "/Cypress"], after: .comesBack, then: "npx cypress install",
             comesBack: "run npx cypress install before the next test run")
        rule("puppeteer", "Puppeteer browsers", [ctx.cacheHome + "/puppeteer"], after: .comesBack,
             comesBack: "Puppeteer downloads its browser again on the next install")
        rule("precommit", "pre-commit", [ctx.cacheHome + "/pre-commit"])
        rule("claude-shipit", "Claude, old update", [caches + "/com.anthropic.claudefordesktop.ShipIt"])

        // Claude Code keeps every version it updated from; only the one in use matters.
        let versions = ctx.h(".local/share/claude/versions")
        let names = DiskSize.children(versions)
        if names.count > 1 {
            let current = (try? FileManager.default.destinationOfSymbolicLink(atPath: ctx.h(".local/bin/claude")))
                .map { ($0 as NSString).lastPathComponent }
            let newest = names.max { a, b in modified(versions + "/" + a) < modified(versions + "/" + b) }
            let keep = Set([current, newest].compactMap { $0 })
            let old = names.filter { !keep.contains($0) }.map { versions + "/" + $0 }
            if !old.isEmpty {
                let kept = current ?? newest ?? ""
                rule("claude-code", "Old Claude Code versions", old,
                     detail: "\(old.count) old \(old.count == 1 ? "version" : "versions") · keeps \(kept), the one you run")
            }
        }
        return out
    }

    // MARK: - App caches

    /// Cache folders inside an app's own Application Support folder (Electron and Chromium apps).
    static let appSupportCacheNames = ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache",
                                       "CachedData", "CachedExtensionVSIXs", "CachedProfilesData", "Crashpad", "logs", "ShaderCache"]

    /// Editors built on VS Code: their Application Support folder and app.
    static let codeEditors: [(folder: String, bundleID: String)] = [
        ("Code", "com.microsoft.VSCode"), ("Code - Insiders", "com.microsoft.VSCodeInsiders"),
        ("Cursor", "com.todesktop.230313mzl4w4u92"), ("Windsurf", "com.exafunction.windsurf"), ("VSCodium", "com.vscodium"),
    ]

    static func appCaches(_ ctx: MacScanContext) -> [MacFinding] {
        let lib = ctx.library
        let caches = lib + "/Caches"
        let support = lib + "/Application Support"
        // Lowercased bundle ID (or name) → (app, paths).
        var byApp: [String: (app: AppRef, paths: [String], keeps: String?)] = [:]
        func add(_ key: String, _ app: AppRef, _ path: String, keeps: String? = nil) {
            var entry = byApp[key] ?? (app, [], nil)
            entry.paths.append(path)
            if let keeps { entry.keeps = keeps }
            byApp[key] = entry
        }

        for name in DiskSize.children(caches) where DiskSize.isDirectory(caches + "/" + name) {
            if isApple(name) || devCacheNames.contains(name) || appleCacheFolders.contains(name) { continue }
            let path = caches + "/" + name
            if looksLikeBundleID(name) {
                let id = trimHelperSuffix(name)
                guard let app = ctx.apps.app(id) ?? ctx.apps.app(name) ?? ownerApp(id, ctx.apps) else {
                    // A removed app's cache is a leftover; a vendor's updater (GoogleUpdater) stays here.
                    if ctx.apps.vendorHere(id) { add(id.lowercased(), AppRef(name: prettyName(id), bundleID: nil), path) }
                    continue
                }
                add(app.bundleID.lowercased(), AppRef(name: app.name, bundleID: app.bundleID), path)
            } else if let app = appNamed(name, ctx.apps) {
                add(app.bundleID.lowercased(), AppRef(name: app.name, bundleID: app.bundleID), path)
            } else {
                add(name.lowercased(), AppRef(name: name, bundleID: nil), path)
            }
        }

        // Chrome: its cache sits under "Google", and the updater keeps a cache of downloads.
        if let chrome = ctx.apps.app("com.google.Chrome") {
            let ref = AppRef(name: chrome.name, bundleID: chrome.bundleID)
            for path in [caches + "/Google/Chrome", support + "/Google/GoogleUpdater/crx_cache"] where DiskSize.exists(path) {
                add(chrome.bundleID.lowercased(), ref, path)
            }
        }

        // VS Code and its kin: caches beside WebStorage, which holds extensions' data.
        var claimed = Set<String>(["Google", "Claude"])
        for editor in codeEditors {
            claimed.insert(editor.folder)
            guard let app = ctx.apps.app(editor.bundleID) else { continue }
            let base = support + "/" + editor.folder
            for sub in appSupportCacheNames where DiskSize.exists(base + "/" + sub) {
                add(app.bundleID.lowercased(), AppRef(name: app.name, bundleID: app.bundleID), base + "/" + sub,
                    keeps: "WebStorage: your extensions' data and chat history")
            }
        }

        // Electron and Chromium apps keep their caches in Application Support.
        for name in DiskSize.children(support) where !claimed.contains(name) && !isApple(name) {
            let base = support + "/" + name
            guard DiskSize.isDirectory(base) else { continue }
            let subs = ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "ShaderCache"]
                .filter { DiskSize.isDirectory(base + "/" + $0) }
            guard !subs.isEmpty else { continue }
            let app = looksLikeBundleID(name) ? ctx.apps.app(name) : appNamed(name, ctx.apps)
            guard let app else { continue }
            for sub in subs { add(app.bundleID.lowercased(), AppRef(name: app.name, bundleID: app.bundleID), base + "/" + sub) }
        }
        // Claude desktop: its caches, not its VM (Docker and VMs) or conversations.
        if let claude = ctx.apps.app("com.anthropic.claudefordesktop") {
            for sub in ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache"]
            where DiskSize.isDirectory(support + "/Claude/" + sub) {
                add(claude.bundleID.lowercased(), AppRef(name: claude.name, bundleID: claude.bundleID), support + "/Claude/" + sub)
            }
        }

        // Sandboxed apps keep their caches in their container, which only Full Disk Access opens.
        if ctx.fullDiskAccess {
            let containers = lib + "/Containers"
            for id in DiskSize.children(containers) where !isApple(id) {
                guard let app = ctx.apps.app(id) else { continue }
                let ref = AppRef(name: app.name, bundleID: app.bundleID)
                let data = containers + "/" + id + "/Data/Library"
                if DiskSize.isDirectory(data + "/Caches") { add(app.bundleID.lowercased(), ref, data + "/Caches") }
                for folder in DiskSize.children(data + "/Application Support") {
                    for sub in ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache"]
                    where DiskSize.isDirectory(data + "/Application Support/" + folder + "/" + sub) {
                        add(app.bundleID.lowercased(), ref, data + "/Application Support/" + folder + "/" + sub)
                    }
                }
            }
        }

        var out: [MacFinding] = []
        for (key, entry) in byApp {
            let sizes = Dictionary(Set(entry.paths).map { ($0, DiskSize.of($0)) }, uniquingKeysWith: { a, _ in a })
            let paths = sizes.keys.sorted { sizes[$0]! != sizes[$1]! ? sizes[$0]! > sizes[$1]! : $0 < $1 }
            let bytes = sizes.values.reduce(0, +)
            guard bytes >= 5 * mb else { continue }
            var f = MacFinding(id: "app." + key, section: .appCaches, after: .rebuilds, group: "Apps", name: entry.app.name,
                               detail: pathSummary(paths.map { libraryRelative($0, ctx) }), bytes: bytes,
                               steps: paths.map { .delete($0) }, picked: true)
            if entry.app.bundleID != nil { f.apps = [entry.app] }
            f.keeps = entry.keeps
            out.append(f)
        }
        return out
    }

    // MARK: - Logs

    static func logs(_ ctx: MacScanContext) -> [MacFinding] {
        let root = ctx.library + "/Logs"
        let keep = [Paths.logsDir.path]
        let cutoff = ctx.now.addingTimeInterval(-30 * 86400).timeIntervalSince1970
        var files = 0
        var bytes: UInt64 = 0
        DiskSize.walk(root) { path, st in
            guard (st.st_mode & S_IFMT) == S_IFREG, !keep.contains(where: { path.hasPrefix($0 + "/") }) else { return }
            if TimeInterval(st.st_mtimespec.tv_sec) < cutoff {
                files += 1
                bytes += UInt64(st.st_blocks) * 512
            }
        }
        guard bytes >= mb else { return [] }
        return [MacFinding(id: "logs", section: .logs, after: .rebuilds, group: "Logs", name: "Logs and crash reports",
                           detail: "older than 30 days · \(files.formatted()) \(files == 1 ? "file" : "files")", bytes: bytes,
                           steps: [.deleteOld(root, days: 30, keep: keep)], picked: true)]
    }

    // MARK: - Docker and VMs

    static func vms(_ ctx: MacScanContext) -> [MacFinding] {
        var out: [MacFinding] = []
        let p = ctx.probe

        let colima = ctx.h(".colima")
        let disks = [colima + "/_lima/colima", colima + "/_lima/_disks/colima"].filter(DiskSize.exists)
        if !disks.isEmpty {
            let bytes = DiskSize.of(disks)
            let images = ctx.library + "/Caches/colima"
            var steps: [CleanStep]
            if p.has("colima") {
                steps = [.run("colima delete --force" + (p.values["colimaData"] != nil ? " --data" : ""))]
            } else {
                steps = disks.map { .delete($0) }
            }
            if DiskSize.exists(images) { steps.append(.delete(images)) }
            if bytes >= 100 * mb {
                var f = MacFinding(id: "vm.colima", section: .vms, after: .comesBack, group: "Docker", name: "Colima's disk",
                                   detail: p.values["colimaRunning"] != nil ? "running · images pull again on the next docker compose up"
                                       : "images pull again on the next docker compose up",
                                   bytes: bytes + DiskSize.of(images), steps: steps, picked: false)
                f.warning = "Its Docker volumes go too, and with them any local database kept in one."
                f.comesBack = "colima start makes a new disk; images pull again on the next docker compose up"
                out.append(f)
            }
        }

        if p.has("docker") {
            let df = Command.shell(ctx.shell, "docker system df --format '{{.Type}}\t{{.Reclaimable}}' 2>/dev/null", timeout: 15)
            var reclaim: UInt64 = 0
            for line in df.output.split(whereSeparator: \.isNewline) {
                let cols = line.split(separator: "\t").map(String.init)
                guard cols.count == 2, cols[0] != "Local Volumes" else { continue }
                reclaim += dockerSize(cols[1])
            }
            if reclaim >= 200 * mb {
                var f = MacFinding(id: "vm.docker", section: .vms, after: .comesBack, group: "Docker",
                                   name: "Unused Docker images and build cache", detail: "docker system prune -a · volumes stay",
                                   bytes: reclaim, steps: [.run("docker system prune -a -f")], picked: true)
                f.comesBack = "images pull again on the next docker compose up"
                out.append(f)
            }
        }

        let claudeVM = ctx.library + "/Application Support/Claude/vm_bundles"
        if DiskSize.exists(claudeVM) {
            let bytes = DiskSize.of(claudeVM)
            if bytes >= 100 * mb {
                var f = MacFinding(id: "vm.claude", section: .vms, after: .comesBack, group: "VMs", name: "Claude's VM",
                                   detail: "the Claude app downloads it again when it needs it", bytes: bytes,
                                   steps: [.delete(claudeVM)], picked: true)
                f.apps = [AppRef(name: "Claude", bundleID: "com.anthropic.claudefordesktop")]
                f.lastUsed = DiskSize.lastRead(claudeVM)
                f.comesBack = "the Claude app downloads it again, about 2 GB, the next time it needs it"
                out.append(f)
            }
        }
        return out
    }

    /// "3.1GB (59%)" → bytes. Docker counts in powers of 1000.
    static func dockerSize(_ s: String) -> UInt64 {
        let token = s.split(separator: " ").first.map(String.init) ?? ""
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1)]
        for (unit, factor) in units where token.hasSuffix(unit) {
            return UInt64((Double(token.dropLast(unit.count)) ?? 0) * factor)
        }
        return 0
    }

    // MARK: - Xcode

    static func xcode(_ ctx: MacScanContext) -> [MacFinding] {
        var out: [MacFinding] = []
        let dev = ctx.library + "/Developer"
        let simulator = AppRef(name: "Simulator", bundleID: "com.apple.iphonesimulator")
        let xcodeApp = AppRef(name: "Xcode", bundleID: "com.apple.dt.Xcode")
        let hasSimctl = Command.run(["/usr/bin/xcrun", "--find", "simctl"], timeout: 10).status == 0

        if hasSimctl {
            let list = Command.run(["/usr/bin/xcrun", "simctl", "runtime", "list", "-j"], timeout: 30)
            if let json = try? JSONSerialization.jsonObject(with: Data(list.output.utf8)) as? [String: Any] {
                struct Runtime { var id: String; var platform: String; var version: String; var bytes: UInt64; var lastUsed: Date? }
                var runtimes: [Runtime] = []
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let plain = ISO8601DateFormatter()
                for case let entry as [String: Any] in json.values {
                    guard (entry["deletable"] as? Bool) == true, let id = entry["identifier"] as? String else { continue }
                    let platform = platformName(entry["platformIdentifier"] as? String ?? "")
                    let used = (entry["lastUsedAt"] as? String).flatMap { iso.date(from: $0) ?? plain.date(from: $0) }
                    runtimes.append(Runtime(id: id, platform: platform, version: entry["version"] as? String ?? "",
                                            bytes: (entry["sizeBytes"] as? NSNumber)?.uint64Value ?? 0, lastUsed: used))
                }
                let newest = Dictionary(grouping: runtimes, by: \.platform).mapValues { list in
                    list.max { versionLess($0.version, $1.version) }?.id
                }
                for r in runtimes {
                    let isNewest = newest[r.platform] == r.id
                    let recent = r.lastUsed.map { ctx.now.timeIntervalSince($0) < 90 * 86400 } ?? false
                    var f = MacFinding(id: "xcode.runtime." + r.id, section: .xcode, after: .comesBack, group: "Simulators",
                                       name: "\(r.platform) \(r.version) runtime",
                                       detail: r.lastUsed.map { "last used \(dayLabel($0, ctx.now))" } ?? "never booted",
                                       bytes: r.bytes, steps: [.run("xcrun simctl runtime delete \(r.id)")],
                                       picked: !isNewest && !recent)
                    if isNewest { f.detail += " · the newest \(r.platform)" }
                    f.apps = [simulator]
                    f.lastUsed = r.lastUsed
                    f.comesBack = "Xcode downloads a runtime again from Settings › Components"
                    out.append(f)
                }
            }

            let devices = Command.run(["/usr/bin/xcrun", "simctl", "list", "devices", "unavailable", "-j"], timeout: 30)
            if let json = try? JSONSerialization.jsonObject(with: Data(devices.output.utf8)) as? [String: Any],
               let byRuntime = json["devices"] as? [String: [[String: Any]]] {
                let dead = byRuntime.values.flatMap { $0 }
                let bytes = dead.compactMap { $0["dataPath"] as? String }.reduce(UInt64(0)) { $0 + DiskSize.of(($1 as NSString).deletingLastPathComponent) }
                if !dead.isEmpty {
                    var f = MacFinding(id: "xcode.unavailable", section: .xcode, after: .rebuilds, group: "Simulators",
                                       name: "Simulators that can't start",
                                       detail: "\(dead.count) whose runtime was removed before", bytes: bytes,
                                       steps: [.run("xcrun simctl delete unavailable")], picked: true)
                    f.apps = [simulator]
                    out.append(f)
                }
            }
        }

        // Device Support: one version folder per iOS a device ran. The newest stays.
        let xcodeDir = dev + "/Xcode"
        for platformDir in DiskSize.children(xcodeDir) where platformDir.hasSuffix(" DeviceSupport") {
            let base = xcodeDir + "/" + platformDir
            let versions = DiskSize.children(base).filter { DiskSize.isDirectory(base + "/" + $0) }
            guard versions.count > 1 else { continue }
            let sorted = versions.sorted { versionLess(deviceVersion($0), deviceVersion($1)) }
            let keep = sorted.last!
            let old = sorted.dropLast().map { base + "/" + $0 }
            let platform = platformDir.replacingOccurrences(of: " DeviceSupport", with: "")
            var f = MacFinding(id: "xcode.devicesupport." + platform, section: .xcode, after: .rebuilds, group: "Rebuilds itself",
                               name: "\(platform) Device Support",
                               detail: "\(Self.list(sorted.dropLast().map(deviceVersion))) · keeps \(deviceVersion(keep))",
                               bytes: DiskSize.of(Array(old)), steps: old.map { .delete($0) }, picked: true)
            f.comesBack = "Xcode copies a version again when you plug in a device that runs it"
            out.append(f)
        }

        func folder(_ id: String, _ name: String, _ path: String, apps: [AppRef] = []) {
            guard DiskSize.exists(path) else { return }
            let bytes = DiskSize.of(path)
            guard bytes >= mb else { return }
            var f = MacFinding(id: "xcode." + id, section: .xcode, after: .rebuilds, group: "Rebuilds itself", name: name,
                               detail: Paths.abbreviate(path), bytes: bytes, steps: [.delete(path)], picked: true)
            f.apps = apps
            out.append(f)
        }
        folder("simcaches", "Simulator caches", dev + "/CoreSimulator/Caches", apps: [simulator])
        folder("previews", "SwiftUI previews", xcodeDir + "/UserData/Previews", apps: [xcodeApp])
        folder("docs", "Documentation cache", xcodeDir + "/DocumentationCache", apps: [xcodeApp])

        // Archives: the last two of each app stay, and every dSYM, which turns a crash report back into code.
        let archivesRoot = xcodeDir + "/Archives"
        var archives: [(path: String, app: String, date: Date)] = []
        for day in DiskSize.children(archivesRoot) where DiskSize.isDirectory(archivesRoot + "/" + day) {
            for name in DiskSize.children(archivesRoot + "/" + day) where name.hasSuffix(".xcarchive") {
                let path = archivesRoot + "/" + day + "/" + name
                let info = NSDictionary(contentsOfFile: path + "/Info.plist")
                let props = info?["ApplicationProperties"] as? [String: Any]
                let app = (props?["CFBundleIdentifier"] as? String) ?? (info?["Name"] as? String) ?? name
                archives.append((path, app, (info?["CreationDate"] as? Date) ?? modified(path)))
            }
        }
        let older = Dictionary(grouping: archives, by: \.app).values.flatMap { list in
            list.sorted { $0.date > $1.date }.dropFirst(2)
        }
        if !older.isEmpty {
            out.append(MacFinding(id: "xcode.archives", section: .xcode, after: .yourCall, group: "Your call", name: "Older archives",
                                  detail: "\(older.count) \(older.count == 1 ? "build" : "builds") · keeps the last two of each app, and every dSYM",
                                  bytes: DiskSize.of(older.map(\.path)), steps: older.map { .trashArchive($0.path) }, picked: false))
        }

        // A second Xcode: the one xcode-select points to stays, or else the newest.
        let selected = Command.run(["/usr/bin/xcode-select", "-p"], timeout: 10).output
            .trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/Contents/Developer", with: "")
        let xcodes: [(path: String, version: String)] = DiskSize.children("/Applications").compactMap { name in
            guard name.hasPrefix("Xcode"), name.hasSuffix(".app") else { return nil }
            let info = NSDictionary(contentsOfFile: "/Applications/" + name + "/Contents/Info.plist")
            guard (info?["CFBundleIdentifier"] as? String) == "com.apple.dt.Xcode" else { return nil }
            return ("/Applications/" + name, info?["CFBundleShortVersionString"] as? String ?? "?")
        }
        if xcodes.count > 1 {
            let kept = xcodes.first { $0.path == selected } ?? xcodes.max { versionLess($0.version, $1.version) }!
            for x in xcodes where x.path != kept.path {
                var f = MacFinding(id: "xcode.app." + x.path, section: .xcode, after: .yourCall, group: "Your call", name: "Xcode \(x.version)",
                                   detail: "\(x.path) · Xcode \(kept.version) stays", bytes: DiskSize.of(x.path),
                                   steps: [.trash(x.path)], picked: false)
                f.lastUsed = lastUsedDate(x.path)
                out.append(f)
            }
        }
        return out
    }

    static func platformName(_ id: String) -> String {
        if id.contains("iphone") { return "iOS" }
        if id.contains("watch") { return "watchOS" }
        if id.contains("appletv") { return "tvOS" }
        if id.contains("xr") || id.contains("vision") { return "visionOS" }
        return "Simulator"
    }

    /// "iPhone15,2 17.0 (21A329)" → "17.0".
    static func deviceVersion(_ folder: String) -> String {
        folder.split(separator: " ").map(String.init).first { $0.contains(".") && $0.first?.isNumber == true } ?? folder
    }

    public static func versionLess(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedAscending
    }

    // MARK: - AI models

    static func models(_ ctx: MacScanContext) -> [MacFinding] {
        var out: [MacFinding] = []
        let month: TimeInterval = 30 * 86400
        func stale(_ date: Date?) -> Bool { date.map { ctx.now.timeIntervalSince($0) > month } ?? true }

        // Ollama: a manifest per model and tag, pointing at blobs that models share.
        let ollama = ctx.probe.env["OLLAMA_MODELS"].map(Paths.expand) ?? ctx.h(".ollama/models")
        let manifests = ollama + "/manifests"
        var models: [(path: String, name: String, digests: [String: UInt64])] = []
        if let walker = FileManager.default.enumerator(atPath: manifests) {
            while let rel = walker.nextObject() as? String {
                let path = manifests + "/" + rel
                let parts = rel.split(separator: "/").map(String.init)
                guard parts.count == 4, !DiskSize.isDirectory(path), let digests = ollamaDigests(path) else { continue }
                let name = parts[0] == "registry.ollama.ai" && parts[1] == "library"
                    ? "\(parts[2]):\(parts[3])" : (parts[0] == "registry.ollama.ai" ? "" : parts[0] + "/") + "\(parts[1])/\(parts[2]):\(parts[3])"
                models.append((path, name, digests))
            }
        }
        for model in models {
            let others = Set(models.filter { $0.path != model.path }.flatMap { $0.digests.keys })
            let own = model.digests.filter { !others.contains($0.key) }
            let blobs = model.digests.keys.map { ollama + "/blobs/" + $0.replacingOccurrences(of: ":", with: "-") }
            let read = blobs.compactMap(accessed).max()
            var f = MacFinding(id: "model.ollama." + model.name, section: .models, after: .comesBack, group: "Ollama", name: model.name,
                               detail: read.map { "last read \(dayLabel($0, ctx.now))" } ?? "never read",
                               bytes: own.values.reduce(0, +), steps: [.ollamaModel(manifest: model.path, models: ollama)],
                               picked: stale(read))
            if own.count < model.digests.count { f.detail += " · shares layers with another model" }
            f.lastUsed = read
            f.comesBack = "ollama pull \(model.name) downloads it again"
            out.append(f)
        }

        // LM Studio: a folder per model, under its publisher.
        for root in [ctx.h(".lmstudio/models"), ctx.h(".cache/lm-studio/models")] {
            for publisher in DiskSize.children(root) where DiskSize.isDirectory(root + "/" + publisher) {
                for model in DiskSize.children(root + "/" + publisher) where DiskSize.isDirectory(root + "/" + publisher + "/" + model) {
                    let path = root + "/" + publisher + "/" + model
                    let bytes = DiskSize.of(path)
                    guard bytes >= 10 * mb else { continue }
                    let read = DiskSize.lastRead(path)
                    var f = MacFinding(id: "model.lms." + publisher + "/" + model, section: .models, after: .comesBack, group: "LM Studio",
                                       name: "\(publisher)/\(model)", detail: read.map { "last loaded \(dayLabel($0, ctx.now))" } ?? "never loaded",
                                       bytes: bytes, steps: [.delete(path)], picked: stale(read))
                    f.lastUsed = read
                    f.comesBack = "LM Studio downloads it again from Discover"
                    out.append(f)
                }
            }
        }

        // Hugging Face: a folder per repo. Newer versions keep the weights in the hub's own blobs folder,
        // shared between repos, and link to them; a repo frees what only it links to. The token, your sign-in, stays.
        let hub = huggingFaceHub(ctx)
        var repos: [(name: String, path: String, shared: [String: UInt64])] = []
        for name in DiskSize.children(hub) where ["models--", "datasets--", "spaces--"].contains(where: name.hasPrefix) {
            let path = hub + "/" + name
            var shared: [String: UInt64] = [:]
            for blob in DiskSize.children(path + "/blobs") {
                guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: path + "/blobs/" + blob) else { continue }
                let target = DiskScanner.standard(dest.hasPrefix("/") ? dest : path + "/blobs/" + dest)
                if target.hasPrefix(hub + "/blobs/") { shared[target] = DiskSize.of(target) }
            }
            repos.append((name, path, shared))
        }
        for repo in repos {
            let others = Set(repos.filter { $0.path != repo.path }.flatMap { $0.shared.keys })
            let own = repo.shared.filter { !others.contains($0.key) }
            let bytes = DiskSize.of(repo.path) + own.values.reduce(0, +)
            guard bytes >= 10 * mb else { continue }
            let kind = [("models--", ""), ("datasets--", "dataset "), ("spaces--", "space ")].first { repo.name.hasPrefix($0.0) }!
            let label = repo.name.dropFirst(kind.0.count).replacingOccurrences(of: "--", with: "/")
            let read = (repo.shared.keys.compactMap(accessed) + [DiskSize.lastRead(repo.path + "/blobs")].compactMap { $0 }).max()
            var f = MacFinding(id: "model.hf." + repo.name, section: .models, after: .comesBack, group: "Hugging Face cache",
                               name: kind.1 + label, detail: read.map { "last read \(dayLabel($0, ctx.now))" } ?? "never read",
                               bytes: bytes, steps: [.delete(repo.path)] + own.keys.sorted().map { .delete($0) }, picked: stale(read))
            if own.count < repo.shared.count { f.detail += " · shares files with another repo" }
            f.lastUsed = read
            f.keeps = "\(Paths.abbreviate((hub as NSString).deletingLastPathComponent))/token, your sign-in"
            f.comesBack = "transformers and the hf tool download it again"
            out.append(f)
        }

        // Chrome's on-device model.
        let nano = ctx.library + "/Application Support/Google/Chrome/OptGuideOnDeviceModel"
        if DiskSize.exists(nano) {
            let bytes = DiskSize.of(nano)
            if bytes >= 100 * mb {
                var f = MacFinding(id: "model.chrome", section: .models, after: .comesBack, group: "Chrome", name: "Gemini Nano",
                                   detail: "Chrome's on-device model · Application Support/Google/Chrome", bytes: bytes,
                                   steps: [.delete(nano)], picked: false)
                f.apps = [AppRef(name: "Google Chrome", bundleID: "com.google.Chrome")]
                f.warning = "Chrome downloads it again on its own, unless you turn off on-device AI in Chrome's settings first."
                f.comesBack = "Chrome downloads Gemini Nano again unless on-device AI is off"
                out.append(f)
            }
        }

        for (id, name, path) in [("whisper", "Whisper models", ctx.cacheHome + "/whisper"),
                                 ("torch", "PyTorch hub checkpoints", ctx.cacheHome + "/torch/hub/checkpoints")] where DiskSize.exists(path) {
            let bytes = DiskSize.of(path)
            guard bytes >= 50 * mb else { continue }
            let read = DiskSize.lastRead(path)
            var f = MacFinding(id: "model." + id, section: .models, after: .comesBack, group: "Other", name: name,
                               detail: Paths.abbreviate(path), bytes: bytes, steps: [.delete(path)], picked: stale(read))
            f.lastUsed = read
            f.comesBack = "downloaded again the next time code asks for it"
            out.append(f)
        }
        return out
    }

    static func huggingFaceHub(_ ctx: MacScanContext) -> String {
        if let hub = ctx.probe.env["HF_HUB_CACHE"] { return Paths.expand(hub) }
        return (ctx.probe.env["HF_HOME"].map(Paths.expand) ?? ctx.cacheHome + "/huggingface") + "/hub"
    }

    /// Digest → size for every layer and the config of an Ollama manifest.
    public static func ollamaDigests(_ path: String) -> [String: UInt64]? {
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var out: [String: UInt64] = [:]
        let entries = ((json["layers"] as? [[String: Any]]) ?? []) + ((json["config"] as? [String: Any]).map { [$0] } ?? [])
        for entry in entries {
            if let digest = entry["digest"] as? String { out[digest] = (entry["size"] as? NSNumber)?.uint64Value ?? 0 }
        }
        return out.isEmpty ? nil : out
    }

    // MARK: - Large files

    static let packageExtensions: Set<String> = ["app", "photoslibrary", "xcarchive", "bundle", "framework", "musiclibrary",
                                                 "tvlibrary", "imovielibrary", "fcpbundle", "sparsebundle", "logicx", "band", "pkg"]

    public static func fileKind(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "iso", "dmg", "img", "sparseimage", "vmdk", "qcow2", "vdi", "utm": return "Disk images"
        case "zip", "xip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst": return "Archives"
        case "mov", "mp4", "m4v", "mkv", "avi", "webm", "mpg": return "Videos"
        case "pkg", "mpkg": return "Installers"
        case "gguf", "safetensors", "onnx", "mlmodel", "pt", "ckpt": return "Models"
        case "sql", "dump", "bak", "parquet", "csv", "sqlite", "db", "jsonl", "duckdb", "arrow", "feather", "h5", "npy": return "Data"
        default: return "Other"
        }
    }

    static func largeFiles(_ ctx: MacScanContext) -> [MacFinding] {
        var out: [MacFinding] = []
        let home = ctx.home
        let result = Command.run(["/usr/bin/mdfind", "-onlyin", home, "kMDItemFSSize > 300000000"], timeout: 40)
        let appNames = ctx.apps.byID.values.map { ($0.name.lowercased().filter(\.isLetter), $0.name) }.filter { $0.0.count >= 3 }
        for line in result.output.split(whereSeparator: \.isNewline).prefix(400) {
            let path = String(line)
            guard path.hasPrefix(home + "/") else { continue }
            let parts = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
            guard let first = parts.first, first != "Library", !parts.contains(where: { $0.hasPrefix(".") }),
                  !parts.contains("node_modules"),
                  !parts.dropLast().contains(where: { packageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) else { continue }
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            let name = parts.last ?? path
            let kind = fileKind(name)
            let ext = (name as NSString).pathExtension.lowercased()
            let opened = lastUsedDate(path)
            var notes: [String] = []
            if ["dmg", "pkg", "xip", "zip"].contains(ext) {
                let letters = name.lowercased().filter(\.isLetter)
                if let app = appNames.first(where: { letters.hasPrefix($0.0) }) { notes.append("installer · \(app.1) is installed") }
            }
            if kind == "Data" { notes.append("your data") }
            var f = MacFinding(id: "file." + path, section: .largeFiles, after: .yourCall, group: kind, name: name,
                               detail: Paths.abbreviate((path as NSString).deletingLastPathComponent)
                                   + " · " + (opened.map { "opened \(agoLabel($0, ctx.now))" }
                                       ?? "changed \(agoLabel(Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)), ctx.now))"),
                               bytes: UInt64(st.st_blocks) * 512, steps: [.trash(path)], picked: false)
            f.lastUsed = opened ?? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            f.warning = notes.contains("your data") ? "Data you made or exported. Runbar can't tell whether you need it." : nil
            f.then = notes.first { $0.hasPrefix("installer") }
            out.append(f)
        }

        // iPhone and iPad backups, kept by Finder.
        let backups = ctx.library + "/Application Support/MobileSync/Backup"
        for name in DiskSize.children(backups) where DiskSize.isDirectory(backups + "/" + name) {
            let path = backups + "/" + name
            let info = NSDictionary(contentsOfFile: path + "/Info.plist")
            let device = info?["Device Name"] as? String ?? "a device"
            let date = info?["Last Backup Date"] as? Date
            out.append(MacFinding(id: "file." + path, section: .largeFiles, after: .yourCall, group: "Backups",
                                  name: "Backup of \(device)", detail: date.map { "made \(dayLabel($0, ctx.now))" } ?? "Finder backup",
                                  bytes: DiskSize.of(path), steps: [.trash(path)], picked: false))
        }
        return out
    }

    // MARK: - Leftovers

    static let userLeftoverRoots = ["Caches", "Application Support", "HTTPStorages", "Logs", "Preferences", "Saved Application State",
                                    "WebKit", "Cookies", "LaunchAgents"]

    static func leftovers(_ ctx: MacScanContext) -> [MacFinding] {
        let lib = ctx.library
        let uid = getuid()
        var roots = userLeftoverRoots.map { lib + "/" + $0 }
        if ctx.fullDiskAccess { roots += [lib + "/Containers", lib + "/Group Containers"] }

        struct Group {
            var id: String
            var user: [String] = []
            var userAgents: [String] = []
            var systemAgents: [(plist: String, label: String)] = []
            var systemPaths: [String] = []
            var loaded = false
            var nameHint: String?
        }
        var groups: [String: Group] = [:]
        func orphan(_ raw: String) -> String? {
            let id = normalizedID(raw)
            guard looksLikeBundleID(id), !isApple(id), !ctx.apps.owns(id), !ctx.apps.vendorHere(id),
                  !ctx.running.contains(where: { $0.lowercased().hasPrefix(id.lowercased()) }) else { return nil }
            return trimHelperSuffix(id).lowercased()
        }

        for root in roots {
            let isAgents = root.hasSuffix("/LaunchAgents")
            for name in DiskSize.children(root) {
                let path = root + "/" + name
                if isAgents {
                    let label = launchLabel(path) ?? (name as NSString).deletingPathExtension
                    guard let key = orphan(label) ?? (programMissing(path) && !isApple(label) ? trimHelperSuffix(label).lowercased() : nil) else { continue }
                    var g = groups[key] ?? Group(id: key)
                    g.userAgents.append(path)
                    if Command.run(["/bin/launchctl", "print", "gui/\(uid)/\(label)"], timeout: 5).status == 0 { g.loaded = true }
                    groups[key] = g
                } else if !devCacheNames.contains(name), let key = orphan(name) {
                    var g = groups[key] ?? Group(id: key)
                    g.user.append(path)
                    groups[key] = g
                }
            }
        }
        // Updaters of removed apps that start with the Mac.
        for dir in ["/Library/LaunchAgents", "/Library/LaunchDaemons"] {
            for name in DiskSize.children(dir) where name.hasSuffix(".plist") {
                let path = dir + "/" + name
                let label = launchLabel(path) ?? (name as NSString).deletingPathExtension
                guard !isApple(label), let key = orphan(label) ?? (programMissing(path) ? trimHelperSuffix(label).lowercased() : nil) else { continue }
                var g = groups[key] ?? Group(id: key)
                g.systemAgents.append((path, label))
                let domain = dir.hasSuffix("Daemons") ? "system" : "gui/\(uid)"
                if Command.run(["/bin/launchctl", "print", "\(domain)/\(label)"], timeout: 5).status == 0 { g.loaded = true }
                let helper = "/Library/PrivilegedHelperTools/" + label
                if DiskSize.exists(helper) { g.systemPaths.append(helper) }
                groups[key] = g
            }
        }
        for name in DiskSize.children("/Library/Application Support") where looksLikeBundleID(name) {
            guard let key = orphan(name), groups[key] != nil else { continue }
            groups[key]?.systemPaths.append("/Library/Application Support/" + name)
        }

        // Folders named after the app rather than its ID ("Application Support/Postman").
        var claimedNames = Set<String>()
        for key in groups.keys {
            let candidates = nameCandidates(key)
            for root in [lib + "/Application Support", lib + "/Logs"] {
                for name in DiskSize.children(root) where !looksLikeBundleID(name) && !isApple(name) {
                    let flat = name.lowercased().replacingOccurrences(of: " ", with: "")
                    guard candidates.contains(flat), !ctx.apps.names.contains(flat), !ctx.apps.names.contains(name.lowercased()) else { continue }
                    groups[key]?.user.append(root + "/" + name)
                    if groups[key]?.nameHint == nil { groups[key]?.nameHint = name }
                    claimedNames.insert(root + "/" + name)
                }
            }
        }

        var out: [MacFinding] = []
        // Only what an app leaves: command-line tools keep settings and sign-ins in Application Support
        // and Preferences too (`com.vercel.token`), without ever having been an app.
        let appTraces = ["Caches", "HTTPStorages", "WebKit", "Saved Application State", "Containers", "Group Containers", "Cookies"]
            .map { lib + "/" + $0 + "/" }
        for g in groups.values {
            let background = !g.userAgents.isEmpty || !g.systemAgents.isEmpty
            guard background || g.user.contains(where: { path in appTraces.contains { path.hasPrefix($0) } }) else { continue }
            let userPaths = Array(Set(g.user)).sorted()
            let userBytes = DiskSize.of(userPaths) + DiskSize.of(g.userAgents)
            let systemBytes = DiskSize.of(g.systemPaths) + DiskSize.of(g.systemAgents.map(\.plist))
            guard userBytes + systemBytes >= mb || background else { continue }
            var steps: [CleanStep] = []
            for plist in g.userAgents {
                steps.append(.run("launchctl bootout gui/$(id -u) \(shellQuote(plist)) 2>/dev/null; true"))
                steps.append(.trash(plist))
            }
            for agent in g.systemAgents {
                let domain = agent.plist.hasPrefix("/Library/LaunchDaemons") ? "system" : "gui/\(uid)"
                steps.append(.admin("/bin/launchctl bootout \(domain) \(shellQuote(agent.plist)) 2>/dev/null; /bin/rm -f \(shellQuote(agent.plist))",
                                    says: "turns off \(agent.label) and deletes \(agent.plist)"))
            }
            for path in g.systemPaths {
                steps.append(.admin("/bin/rm -rf \(shellQuote(path))", says: "deletes \(path)"))
            }
            steps += userPaths.map { .trash($0) }
            let count = userPaths.count + g.userAgents.count + g.systemAgents.count + g.systemPaths.count
            var what = "\(g.id) · \(count) \(count == 1 ? "item" : "items")"
            if background { what = "\(g.id) · " + (g.systemAgents.isEmpty ? "a login item" : "a background updater") + " · \(count) items" }
            let admin = !g.systemAgents.isEmpty || !g.systemPaths.isEmpty
            var f = MacFinding(id: "leftover." + g.id, section: .leftovers, after: admin ? .password : .yourCall, group: "Removed apps",
                               name: g.nameHint ?? prettyName(g.id), detail: what, bytes: userBytes + systemBytes, steps: steps,
                               picked: false)
            f.lastUsed = (userPaths + g.userAgents).map(modified).max()
            if g.loaded { f.warning = "Still runs in the background, though its app is gone. Runbar turns it off before deleting." }
            out.append(f)
        }

        // Folders Runbar couldn't tie to an app, installed or not: shown, never added for you.
        let support = lib + "/Application Support"
        for name in DiskSize.children(support) {
            let path = support + "/" + name
            let flat = name.lowercased().replacingOccurrences(of: " ", with: "")
            guard DiskSize.isDirectory(path), !looksLikeBundleID(name), !isApple(name), !appleSupportFolders.contains(name),
                  !claimedNames.contains(path), !ctx.apps.names.contains(flat), !ctx.apps.names.contains(name.lowercased()),
                  !knownToolFolders.contains(name) else { continue }
            let bytes = DiskSize.of(path)
            guard bytes >= 100 * mb else { continue }
            var f = MacFinding(id: "unsure." + name, section: .leftovers, after: .yourCall, group: "Check these yourself", name: name,
                               detail: "Application Support · no app here by that name", bytes: bytes, steps: [.trash(path)], picked: false)
            f.lastUsed = modified(path)
            out.append(f)
        }
        return out
    }

    /// Folders in Application Support that Apple's own apps and services keep without a bundle ID.
    static let appleSupportFolders: Set<String> = [
        "AddressBook", "Animoji", "App Store", "AppStore", "CallHistoryDB", "CallHistoryTransactions", "CloudDocs", "CrashReporter",
        "DiskImages", "Dock", "FaceTime", "FileProvider", "Knowledge", "MobileSync", "Mail", "Notes", "Safari", "SyncServices",
        "iCloud", "icdd", "networkserviceproxy", "transparencyd", "Spotlight", "Photos", "Wallpaper", "Accounts", "CoreParsec",
        "DifferentialPrivacy", "FamilyCircle", "Music", "TV", "Podcasts", "Books", "Maps", "Siri", "ScreenTime", "UserNotifications",
        "Dictation", "AskPermission", "BiomeAgent", "Mobile Documents", "Caches", "default.store", "rapportd", "Quick Look",
        "CloudKit", "Calendars", "Reminders", "Stocks", "Weather", "Home", "Shortcuts", "Passwords", "Freeform", "Journal",
    ]

    /// Folders in Application Support that belong to tools, not apps.
    static let knownToolFolders: Set<String> = ["Runbar", "Claude", "Code", "Google", "Mozilla", "pnpm", "Yarn", "uv", "lm-studio", "LM Studio", "ollama"]

    static let appleCacheFolders: Set<String> = ["CloudKit", "GameKit", "GeoServices", "PassKit", "FamilyCircle", "Metadata", "familycircled",
                                                 "com.crashlytics.data", "INSTALLATION"]

    // MARK: - Trash and Photos

    static func trash(_ ctx: MacScanContext) -> [MacFinding] {
        let path = ctx.h(".Trash")
        guard ctx.fullDiskAccess else {
            var f = MacFinding(id: "trash", section: .trash, after: .yourCall, group: "Your library", name: "Trash",
                               detail: "needs Full Disk Access", bytes: 0, steps: [], picked: false)
            f.sizeKnown = false
            f.addable = false
            return [f]
        }
        let items = DiskSize.children(path).filter { $0 != ".DS_Store" }
        let bytes = DiskSize.of(path)
        guard !items.isEmpty, bytes >= mb else { return [] }
        var f = MacFinding(id: "trash", section: .trash, after: .yourCall, group: "Your library", name: "Empty the Trash",
                           detail: "\(items.count) \(items.count == 1 ? "item" : "items") · for good, there is no putting back",
                           bytes: bytes, steps: [.emptyTrash], picked: false)
        f.warning = "Emptying the Trash can't be undone."
        return [f]
    }

    static func photos(_ ctx: MacScanContext) -> [MacFinding] {
        let pictures = ctx.h("Pictures")
        let libraries = DiskSize.children(pictures).filter { $0.hasSuffix(".photoslibrary") }
        guard ctx.fullDiskAccess else {
            guard !libraries.isEmpty else { return [] }
            var f = MacFinding(id: "photos", section: .photos, after: .yourCall, group: "Your library", name: "Photos library",
                               detail: "needs Full Disk Access", bytes: 0, steps: [], picked: false)
            f.sizeKnown = false
            f.addable = false
            return [f]
        }
        return libraries.map { name in
            var f = MacFinding(id: "photos." + name, section: .photos, after: .yourCall, group: "Your library",
                               name: (name as NSString).deletingPathExtension,
                               detail: "Photos › Settings › iCloud › Optimize Mac Storage keeps the originals in iCloud",
                               bytes: DiskSize.of(pictures + "/" + name), steps: [], picked: false)
            f.addable = false
            return f
        }
    }

    // MARK: - System

    /// Folders macOS manages: measured with the password only, never offered.
    public static let systemAreas: [(path: String, name: String, note: String)] = [
        ("/System/Volumes/Data/System/Library/AssetsV2", "Siri and Apple Intelligence", "AssetsV2 · also used by dictation, keyboard, Photos"),
        ("/System/Volumes/Data/private/var/vm", "Swap", "private/var/vm · a restart frees it"),
        ("/System/Volumes/Data/private/var/folders", "Temporary files", "private/var/folders · a restart frees part"),
        ("/System/Volumes/Data/.Spotlight-V100", "Spotlight index", ".Spotlight-V100"),
        ("/System/Volumes/Data/private/var/db/uuidtext", "System logs", "uuidtext"),
        ("/System/Volumes/Data/private/var/db/diagnostics", "Diagnostics", "diagnostics"),
    ]

    /// Caches outside the home folder that only root can delete.
    static let systemCaches: [(id: String, name: String, path: String)] = [
        ("logi", "Logi Options+ cache", "/Library/Application Support/Logi/LogiOptionsPlus/cache"),
    ]

    static func system(_ ctx: MacScanContext) -> [MacFinding] {
        var out: [MacFinding] = []
        let installer = "/System/Volumes/Data/macOS Install Data"
        if DiskSize.exists(installer) {
            let bytes = DiskSize.of(installer)
            var f = MacFinding(id: "system.installer", section: .system, after: .password, group: "Can go", name: "Old macOS installer",
                               detail: "/macOS Install Data · left by an update that never finished", bytes: bytes,
                               steps: [.admin("/usr/bin/find \(shellQuote(installer)) -mindepth 1 -maxdepth 1 ! -name 'Locked Files' -exec /bin/rm -rf {} +",
                                              says: "deletes /macOS Install Data, except Locked Files, which macOS protects")],
                               picked: true)
            f.sizeKnown = bytes > 0
            f.warning = "If an update is waiting for a restart, Software Update downloads it again."
            out.append(f)
        }

        let snapshots = Command.run(["/usr/bin/tmutil", "listlocalsnapshots", "/"], timeout: 15).output
            .split(whereSeparator: \.isNewline).compactMap { line -> String? in
                let s = String(line)
                guard s.hasPrefix("com.apple.TimeMachine."), s.hasSuffix(".local") else { return nil }
                return String(s.dropFirst("com.apple.TimeMachine.".count).dropLast(".local".count))
            }
        if !snapshots.isEmpty {
            var f = MacFinding(id: "system.snapshots", section: .system, after: .password, group: "Can go",
                               name: snapshots.count == 1 ? "1 local snapshot" : "\(snapshots.count) local snapshots",
                               detail: "Time Machine · macOS frees them when space runs low", bytes: 0,
                               steps: snapshots.map { .admin("/usr/bin/tmutil deletelocalsnapshots \(shellQuote($0))", says: "tmutil deletelocalsnapshots \($0)") },
                               picked: true)
            f.sizeKnown = false
            out.append(f)
        }

        for cache in systemCaches where DiskSize.exists(cache.path) {
            let bytes = DiskSize.of(cache.path)
            guard bytes >= 10 * mb else { continue }
            out.append(MacFinding(id: "system." + cache.id, section: .system, after: .password, group: "Can go", name: cache.name,
                                  detail: cache.path, bytes: bytes,
                                  steps: [.admin("/bin/rm -rf \(shellQuote(cache.path))", says: "deletes \(cache.path)")], picked: true))
        }
        return out
    }

    /// The root script that measures `systemAreas`: one `du` line per folder.
    public static var systemMeasureScript: String {
        systemAreas.map { "/usr/bin/du -skx \(shellQuote($0.path)) 2>/dev/null" }.joined(separator: "; ") + "; true"
    }

    // MARK: - Names and IDs

    static let tlds: Set<String> = ["com", "org", "net", "io", "dev", "app", "co", "me", "us", "de", "uk", "fr", "jp", "ru", "ai", "so",
                                    "sh", "tv", "cc", "info", "edu", "ch", "nl", "se", "eu", "ca", "au", "br", "cn", "it", "es", "at",
                                    "be", "dk", "fi", "no", "pl", "pt", "cz", "kr", "tw", "hk", "sg", "il", "nz", "is", "ly", "to", "im",
                                    "xyz", "tech", "pro", "one", "fm", "gg", "page", "tools", "studio", "cloud", "inc", "ltd", "md", "ee"]

    /// Reverse-DNS, like an app's bundle ID: "com.whoosh.whooshgame".
    public static func looksLikeBundleID(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, !name.contains(" "), !name.contains("/") else { return false }
        return tlds.contains(parts[0].lowercased()) && parts.allSatisfy { !$0.isEmpty }
    }

    /// "group.com.x", "ABCDE12345.com.x", "com.x.plist" → "com.x".
    public static func normalizedID(_ name: String) -> String {
        var id = name
        for suffix in [".plist", ".savedState", ".binarycookies", ".sfl2", ".sfl3"] where id.hasSuffix(suffix) {
            id = String(id.dropLast(suffix.count))
        }
        if id.hasPrefix("group.") { id = String(id.dropFirst(6)) }
        if let dot = id.firstIndex(of: "."), id.distance(from: id.startIndex, to: dot) == 10,
           id[..<dot].allSatisfy({ $0.isUppercase || $0.isNumber }) {
            id = String(id[id.index(after: dot)...])
        }
        return id
    }

    static func trimHelperSuffix(_ id: String) -> String {
        var out = id
        for suffix in [".ShipIt", ".shipit", ".helper", ".Helper", ".agent", ".Agent", ".daemon", ".updater", ".Updater",
                       ".LaunchAgent", ".loginitem", ".LoginItem", ".launcher"] where out.hasSuffix(suffix) {
            out = String(out.dropLast(suffix.count))
        }
        return out
    }

    public static func isApple(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasPrefix("com.apple.") || n.hasPrefix("apple") || n.contains(".apple.") || n.hasPrefix("group.com.apple.")
    }

    static func ownerApp(_ id: String, _ apps: InstalledApps) -> InstalledApps.App? {
        var parts = id.split(separator: ".")
        while parts.count > 2 {
            parts.removeLast()
            if let app = apps.app(parts.joined(separator: ".")) { return app }
        }
        return nil
    }

    static func appNamed(_ name: String, _ apps: InstalledApps) -> InstalledApps.App? {
        let n = name.lowercased()
        let flat = n.replacingOccurrences(of: " ", with: "")
        return apps.byID.values.first { $0.name.lowercased() == n || $0.name.lowercased().replacingOccurrences(of: " ", with: "") == flat }
    }

    static let genericParts: Set<String> = ["mac", "macos", "osx", "app", "desktop", "client", "main", "gui", "ipn", "electron", "prod"]

    /// "com.postmanlabs.mac" → "Postmanlabs"; the folder named after the app wins when there is one.
    public static func prettyName(_ id: String) -> String {
        let parts = id.split(separator: ".").map(String.init).dropFirst()
        let meaningful = parts.reversed().first { !genericParts.contains($0.lowercased()) } ?? parts.last ?? id
        return meaningful.prefix(1).uppercased() + meaningful.dropFirst()
    }

    /// Lowercased names an app's own folders might have, from its ID.
    static func nameCandidates(_ id: String) -> Set<String> {
        var out = Set<String>()
        for part in id.split(separator: ".").dropFirst().map({ $0.lowercased() }) where !genericParts.contains(part) && part.count >= 3 {
            out.insert(part)
            for suffix in ["labs", "app", "inc", "hq", "software", "studio", "dev", "game"] where part.hasSuffix(suffix) && part.count > suffix.count + 2 {
                out.insert(String(part.dropLast(suffix.count)))
            }
        }
        return out
    }

    static func launchLabel(_ plist: String) -> String? {
        NSDictionary(contentsOfFile: plist)?["Label"] as? String
    }

    /// A launch item whose program is gone: its app was deleted and left it behind.
    static func programMissing(_ plist: String) -> Bool {
        guard let info = NSDictionary(contentsOfFile: plist) else { return false }
        let program = (info["Program"] as? String) ?? (info["ProgramArguments"] as? [String])?.first
        guard let program, program.hasPrefix("/") else { return false }
        return !DiskSize.exists(program)
    }

    static func libraryRelative(_ path: String, _ ctx: MacScanContext) -> String {
        let lib = ctx.library + "/"
        return path.hasPrefix(lib) ? String(path.dropFirst(lib.count)) : Paths.abbreviate(path)
    }

    /// "Application Support/Code · Cache, CachedData +10" when every path shares a folder. Largest first;
    /// a deep path keeps its last two parts ("GoogleUpdater/crx_cache").
    static func pathSummary(_ paths: [String]) -> String {
        let generic: Set<String> = ["Caches", "Application Support", "Library", "Logs", "Containers"]
        let parents = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        if paths.count > 2, parents.count == 1, let parent = parents.first {
            return parent + " · " + shortList(paths.map { ($0 as NSString).lastPathComponent })
        }
        // Folders that share a parent read as the parent: "Application Support/Code, Caches/com.microsoft.VSCode".
        var seen = Set<String>()
        let roots = paths.compactMap { path -> String? in
            let parent = (path as NSString).deletingLastPathComponent
            let siblings = paths.filter { ($0 as NSString).deletingLastPathComponent == parent }.count
            let root = siblings > 1 && !generic.contains((parent as NSString).lastPathComponent) ? parent : path
            return seen.insert(root).inserted ? root : nil
        }
        return shortList(roots.map { root in
            let parts = root.split(separator: "/")
            return parts.count > 3 ? parts.suffix(2).joined(separator: "/") : root
        })
    }

    static func shortList(_ items: [String]) -> String {
        items.count <= 2 ? items.joined(separator: ", ") : items.prefix(2).joined(separator: ", ") + " +\(items.count - 2)"
    }

    public static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    static func modified(_ path: String) -> Date {
        var st = stat()
        guard lstat(path, &st) == 0 else { return .distantPast }
        return Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
    }

    static func accessed(_ path: String) -> Date? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_atimespec.tv_sec))
    }

    /// When the person last opened it, as Spotlight saw it.
    static func lastUsedDate(_ path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    private static let monthDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return f
    }()

    private static let monthYear: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM yyyy"
        return f
    }()

    /// "today", "yesterday", "Apr 3", "Mar 2024".
    public static func dayLabel(_ date: Date, _ now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return "today" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return "yesterday" }
        return now.timeIntervalSince(date) < 300 * 86400 ? monthDay.string(from: date) : monthYear.string(from: date)
    }

    /// "3 days ago", "14 months ago", "2 years ago".
    public static func agoLabel(_ date: Date, _ now: Date = Date()) -> String {
        let days = Int(now.timeIntervalSince(date) / 86400)
        if days < 1 { return "today" }
        if days < 2 { return "yesterday" }
        if days < 45 { return "\(days) days ago" }
        let months = days / 30
        if months < 24 { return "\(months) months ago" }
        return "\(days / 365) years ago"
    }

    public static func shellQuote(_ s: String) -> String {
        s.allSatisfy { $0.isLetter || $0.isNumber || "/._-@+:".contains($0) } ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

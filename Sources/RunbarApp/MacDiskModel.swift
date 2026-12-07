import AppKit
import Foundation
import Observation
import RunbarCore

/// The Disk tab's two views: what each project takes, and the whole Mac.
enum DiskScope: String, Hashable { case projects, mac }

/// Screens of "This Mac", one per kind of finding, then the basket and what happened.
enum MacScreen: Hashable {
    case caches, vms, xcode, models, largeFiles, leftovers, system, basket, running, report

    var sections: [MacSection] {
        switch self {
        case .caches: return [.devCaches, .appCaches, .logs]
        case .vms: return [.vms]
        case .xcode: return [.xcode]
        case .models: return [.models]
        case .largeFiles: return [.largeFiles]
        case .leftovers: return [.leftovers]
        case .system: return [.system, .trash, .photos]
        case .basket, .running, .report: return []
        }
    }

    static func of(_ section: MacSection) -> MacScreen {
        switch section {
        case .devCaches, .appCaches, .logs: return .caches
        case .vms: return .vms
        case .xcode: return .xcode
        case .models: return .models
        // Never asked: This Mac doesn't measure worktrees, they have their own tab.
        case .worktrees: return .largeFiles
        case .largeFiles: return .largeFiles
        case .leftovers: return .leftovers
        case .trash, .photos, .system: return .system
        }
    }
}

/// One thing in the basket: something found on the Mac, or a project folder from the Projects view.
enum BasketItem: Identifiable, Equatable {
    case mac(MacFinding)
    case project(DiskItem)

    var id: String {
        switch self {
        case .mac(let f): return f.id
        case .project(let item): return "project." + item.id
        }
    }

    var bytes: UInt64 {
        switch self {
        case .mac(let f): return f.bytes
        case .project(let item): return item.bytes
        }
    }

    var sizeKnown: Bool {
        if case .mac(let f) = self { return f.sizeKnown }
        return true
    }

    var after: Afterwards {
        switch self {
        case .mac(let f): return f.after
        case .project: return .comesBack
        }
    }

    var name: String {
        switch self {
        case .mac(let f):
            switch f.section {
            case .leftovers: return f.group == "Removed apps" ? "\(f.name) leftovers" : f.name
            default: return f.name
            }
        case .project(let item): return "\(item.name) in \(DiskModel.place(of: item))"
        }
    }

    var detail: String {
        switch self {
        case .mac(let f): return f.detail
        case .project(let item):
            switch item.category {
            case .build: return "rebuilt on the next start"
            case .tools: return "linters and test runners make them again"
            case .dependencies: return item.install.map { "\(DiskModel.shortCommand($0)) brings it back" } ?? "no lockfile to reinstall it from"
            }
        }
    }

    var apps: [AppRef] {
        if case .mac(let f) = self { return f.apps }
        return []
    }

    var needsPassword: Bool {
        if case .mac(let f) = self { return f.needsPassword }
        return false
    }

    var movesToTrash: Bool {
        if case .mac(let f) = self { return f.movesToTrash }
        return false
    }

    /// Files that go to the Trash: one per trash step.
    var trashCount: Int {
        if case .mac(let f) = self { return f.steps.filter(\.movesToTrash).count }
        return 0
    }

    var reinstalls: Bool {
        if case .project(let item) = self { return item.category == .dependencies }
        return false
    }

    /// The dry run: each step as Runbar will carry it out.
    @MainActor var plan: [String] {
        switch self {
        case .mac(let f):
            var lines = f.steps.map(\.describe)
            if !f.apps.isEmpty { lines.insert("asks \(MacScanner.list(f.apps.map(\.name))) to quit first, if open", at: 0) }
            if let keeps = f.keeps { lines.append("keeps \(keeps)") }
            return lines
        case .project(let item):
            var lines: [String] = []
            let running = DiskModel.shared.servicesUsing(item).map(\.id)
            if !running.isEmpty { lines.append("stops \(DiskModel.list(running))") }
            lines += item.paths.map { "deletes \(Paths.abbreviate($0))" }
            if item.category == .dependencies, let install = item.install {
                lines.append("\(install) brings it back, when you choose")
            } else if !running.isEmpty {
                lines.append("starts \(DiskModel.list(running)) again")
            }
            return lines
        }
    }

    var comesBack: String? {
        switch self {
        case .mac(let f): return f.comesBack
        case .project(let item):
            return item.category == .build ? "the first start of \(DiskModel.place(of: item)) builds \(item.name) again, and takes longer" : nil
        }
    }
}

/// What happened to one item when the basket was cleared.
enum BasketOutcome: Equatable {
    case cleared
    case trashed
    case skipped(String)
    case failed(String)

    var ok: Bool {
        switch self {
        case .cleared, .trashed: return true
        default: return false
        }
    }

    var reason: String? {
        switch self {
        case .skipped(let r), .failed(let r): return r
        default: return nil
        }
    }
}

struct BasketRun: Equatable {
    enum Phase: Equatable { case quitting, password, clearing, reopening, measuring }
    var items: [BasketItem]
    var outcomes: [String: BasketOutcome] = [:]
    var current: String?
    var phase: Phase = .quitting
    var startedAt = Date()
    var freeBefore: UInt64?
    var stopping = false
    /// Apps asked to quit, and whether they did.
    var quitApps: [String] = []
}

struct BasketReport: Equatable {
    var date: Date
    var freeBefore: UInt64?
    var freeAfter: UInt64?
    var items: [BasketItem]
    var outcomes: [String: BasketOutcome]
    var reopened: [String]
    var trashEmptied = false

    var cleared: [BasketItem] { items.filter { outcomes[$0.id] == .cleared } }
    var trashed: [BasketItem] { items.filter { outcomes[$0.id] == .trashed } }
    var missed: [BasketItem] { items.filter { outcomes[$0.id]?.ok != true } }
    var freedNow: UInt64 { cleared.reduce(0) { $0 + $1.bytes } }
    var inTrash: UInt64 { trashed.reduce(0) { $0 + $1.bytes } }
    /// Dependencies the basket deleted, to install again.
    var reinstall: [DiskItem] {
        cleared.compactMap { if case .project(let item) = $0, item.category == .dependencies, item.install != nil { return item } else { return nil } }
    }
}

/// Measures the whole Mac (caches, VMs, models, leftovers, system), keeps the basket and clears it.
@MainActor @Observable
final class MacDiskModel {
    static let shared = MacDiskModel()

    private(set) var findings: [MacSection: [MacFinding]] = [:]
    private(set) var scanning: Set<MacSection> = []
    private(set) var scannedAt: Date?
    private(set) var fullDiskAccess = DiskAccess.hasFullDiskAccess()
    private(set) var space: VolumeSpace?
    private(set) var volumeName = "Macintosh HD"
    private(set) var probe = ToolProbe()
    /// Bundle IDs of the apps open now.
    private(set) var openApps: Set<String> = []
    /// The screen over the overview, or none.
    var screen: MacScreen?
    var scope: DiskScope = DiskScope(rawValue: UserDefaults.standard.string(forKey: "diskScope") ?? "") ?? .projects {
        didSet { UserDefaults.standard.set(scope.rawValue, forKey: "diskScope") }
    }

    private(set) var basket: [BasketItem] = []
    /// The last item taken out, to put back.
    private(set) var lastOut: (item: BasketItem, index: Int)?
    var showSteps = false
    private(set) var run: BasketRun?
    private(set) var report: BasketReport?

    /// Folders macOS manages, measured with the password (path → bytes).
    private(set) var systemSizes: [String: UInt64]?
    private(set) var measuringSystem = false

    @ObservationIgnored private let scanQueue = DispatchQueue(label: "runbar.mac.scan", qos: .utility, attributes: .concurrent)
    @ObservationIgnored private var scanGeneration = 0

    nonisolated static var logURL: URL { Paths.logsDir.appendingPathComponent("cleanup.log") }

    var isScanning: Bool { !scanning.isEmpty }
    var hasMeasured: Bool { scannedAt != nil || !findings.isEmpty }

    func items(_ section: MacSection) -> [MacFinding] { findings[section] ?? [] }

    func items(on screen: MacScreen) -> [MacFinding] { screen.sections.flatMap { items($0) } }

    /// Everything that can be added, across the Mac (projects not included).
    var addable: [MacFinding] { findings.values.flatMap { $0 }.filter(\.addable) }

    var total: UInt64 { addable.reduce(0) { $0 + $1.bytes } }

    func total(_ sections: [MacSection]) -> UInt64 {
        sections.flatMap { items($0) }.filter(\.addable).reduce(0) { $0 + $1.bytes }
    }

    // MARK: - Measuring

    func refreshOpenApps() {
        openApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    func isOpen(_ app: AppRef) -> Bool {
        guard let id = app.bundleID else { return false }
        return openApps.contains(id)
    }

    func refreshSpace() {
        space = VolumeSpace.read()
        if let name = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName { volumeName = name }
    }

    /// Whenever the panel opens on This Mac: Full Disk Access may have just been turned on.
    func checkAccess() {
        let had = fullDiskAccess
        fullDiskAccess = DiskAccess.hasFullDiskAccess()
        refreshOpenApps()
        refreshSpace()
        if !had && fullDiskAccess && hasMeasured { scan() }
    }

    func scanIfStale(maxAge: TimeInterval = 1800) {
        refreshSpace()
        refreshOpenApps()
        guard !isScanning, run == nil else { return }
        if let scannedAt, Date().timeIntervalSince(scannedAt) < maxAge { return }
        scan()
    }

    /// Measures every section in the background; each one shows up as soon as it's ready.
    /// What This Mac measures. Agent worktrees have their own tab (`WorktreesModel`).
    static let sections = MacSection.allCases.filter { $0 != .worktrees }

    func scan(only sections: Set<MacSection>? = nil) {
        let targets = (sections ?? Set(Self.sections)).subtracting(scanning)
        guard !targets.isEmpty else { return }
        fullDiskAccess = DiskAccess.hasFullDiskAccess()
        refreshOpenApps()
        refreshSpace()
        scanning.formUnion(targets)
        scanGeneration += 1
        let generation = scanGeneration
        let shell = AppModel.shared.config.settings.shell
        let hints = Self.repoHints
        let running = openApps
        let fda = fullDiskAccess
        // Quick ones first; Xcode, leftovers and large files take longest.
        let order: [MacSection] = [.devCaches, .appCaches, .logs, .vms, .models, .trash, .photos, .system, .leftovers, .xcode, .largeFiles]
            .filter(targets.contains)
        scanQueue.async {
            let probe = ToolProbe.read(shell: shell)
            let apps = InstalledApps.read()
            let context = MacScanContext(probe: probe, apps: apps, fullDiskAccess: fda, running: running, shell: shell, repoHints: hints)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.probe = probe } }
            let group = DispatchGroup()
            for section in order {
                group.enter()
                self.scanQueue.async {
                    let found = MacScanner.scan(section, context)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self.store(section, found) }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) {
                MainActor.assumeIsolated {
                    guard generation == self.scanGeneration || self.scanning.isEmpty else { return }
                    self.scannedAt = Date()
                    self.refreshSpace()
                }
            }
        }
    }

    /// The projects' folders, where the Worktrees tab looks for repositories first.
    static var repoHints: [String] {
        AppModel.shared.config.projects.flatMap { DiskScanner.roots(of: $0) }
    }

    private func store(_ section: MacSection, _ found: [MacFinding]) {
        scanning.remove(section)
        findings[section] = found
        // The basket follows the new sizes; what's gone from the Mac leaves it.
        let fresh = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        basket = basket.compactMap { item in
            guard case .mac(let f) = item, f.section == section else { return item }
            return fresh[f.id].map(BasketItem.mac)
        }
    }

    /// Snapshot mode: measures every section before drawing.
    func scanNow() {
        fullDiskAccess = DiskAccess.hasFullDiskAccess()
        refreshOpenApps()
        refreshSpace()
        let shell = AppModel.shared.config.settings.shell
        let probe = ToolProbe.read(shell: shell)
        let context = MacScanContext(probe: probe, apps: InstalledApps.read(), fullDiskAccess: fullDiskAccess, running: openApps, shell: shell,
                                     repoHints: Self.repoHints)
        self.probe = probe
        for section in Self.sections { store(section, MacScanner.scan(section, context)) }
        scannedAt = Date()
    }

    /// Snapshot mode: a report drawn from the basket as if it had been cleared. Nothing is.
    func loadSnapshotReport() {
        var outcomes: [String: BasketOutcome] = [:]
        let refused = basket.first { !$0.apps.isEmpty }
        for item in basket {
            outcomes[item.id] = item.movesToTrash ? .trashed
                : (item.id == refused?.id ? .skipped("\(item.apps[0].name) didn't quit, so Runbar left it alone") : .cleared)
        }
        let free = space?.free ?? 0
        let freed = basket.filter { outcomes[$0.id] == .cleared }.reduce(0) { $0 + $1.bytes }
        report = BasketReport(date: Date(), freeBefore: free, freeAfter: free + freed, items: basket, outcomes: outcomes, reopened: [])
    }

    /// Siri and Apple Intelligence, swap, Spotlight: sizes only root can read.
    func measureSystem() {
        guard !measuringSystem else { return }
        measuringSystem = true
        DispatchQueue.global(qos: .userInitiated).async {
            let sizes = MacCleaner.measureAsRoot(MacScanner.systemMeasureScript,
                                                 prompt: "Runbar wants to measure the folders macOS manages. It only reads their sizes.")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.measuringSystem = false
                    if let sizes { self.systemSizes = sizes }
                }
            }
        }
    }

    // MARK: - Basket

    func contains(_ id: String) -> Bool { basket.contains { $0.id == id } }

    func add(_ finding: MacFinding) {
        guard finding.addable, !contains(finding.id) else { return }
        basket.append(.mac(finding))
        lastOut = nil
    }

    func add(_ list: [MacFinding]) {
        for f in list { add(f) }
    }

    func add(project item: DiskItem) {
        let entry = BasketItem.project(item)
        guard !contains(entry.id) else { return }
        basket.append(entry)
        lastOut = nil
    }

    func toggle(_ finding: MacFinding) {
        if contains(finding.id) { remove(finding.id) } else { add(finding) }
    }

    func toggle(project item: DiskItem) {
        let id = BasketItem.project(item).id
        if contains(id) { remove(id) } else { add(project: item) }
    }

    func remove(_ id: String) {
        guard let index = basket.firstIndex(where: { $0.id == id }) else { return }
        lastOut = (basket[index], index)
        basket.remove(at: index)
    }

    func remove(_ list: [MacFinding]) {
        let ids = Set(list.map(\.id))
        basket.removeAll { ids.contains($0.id) }
        lastOut = nil
    }

    func putBack() {
        guard let last = lastOut else { return }
        basket.insert(last.item, at: min(last.index, basket.count))
        lastOut = nil
    }

    func emptyBasket() {
        basket = []
        lastOut = nil
    }

    var basketBytes: UInt64 { basket.reduce(0) { $0 + $1.bytes } }
    /// What the basket frees as soon as it's cleared; the Trash holds the rest until it's emptied.
    var freesNow: UInt64 { basket.filter { !$0.movesToTrash }.reduce(0) { $0 + $1.bytes } }
    var toTrash: UInt64 { basket.filter(\.movesToTrash).reduce(0) { $0 + $1.bytes } }

    /// Open apps the basket asks to quit.
    var appsToQuit: [AppRef] {
        var seen = Set<String>()
        return basket.flatMap(\.apps).filter { app in
            guard let id = app.bundleID, openApps.contains(id) else { return false }
            return seen.insert(id).inserted
        }
    }

    // MARK: - Clearing

    func clearBasket() {
        guard run == nil, !basket.isEmpty else { return }
        refreshOpenApps()
        run = BasketRun(items: basket, freeBefore: VolumeSpace.read()?.free)
        screen = .running
        Task { @MainActor in await self.perform() }
    }

    func stopAfterCurrent() {
        run?.stopping = true
    }

    private func outcome(_ id: String, _ outcome: BasketOutcome) {
        run?.outcomes[id] = outcome
    }

    private func perform() async {
        guard let started = run else { return }
        let items = started.items
        let probe = self.probe
        let shell = AppModel.shared.config.settings.shell
        Self.log("── Runbar · \(Format.stamp(Date())) · clearing the basket: \(items.count) items, \(Format.memory(items.reduce(0) { $0 + $1.bytes }))")

        // 1. Ask open apps to quit. An app that won't keeps its items.
        run?.phase = .quitting
        var reopen: [URL] = []
        var refused = Set<String>()
        let needed = Set(items.flatMap(\.apps).compactMap(\.bundleID))
        let open = NSWorkspace.shared.runningApplications.filter { app in
            guard let id = app.bundleIdentifier else { return false }
            return needed.contains(id) && id != Bundle.main.bundleIdentifier
        }
        if !open.isEmpty {
            run?.quitApps = open.compactMap(\.localizedName)
            for app in open {
                if let url = app.bundleURL { reopen.append(url) }
                app.terminate()
                Self.log("asked \(app.localizedName ?? app.bundleIdentifier ?? "an app") to quit")
            }
            let deadline = Date().addingTimeInterval(20)
            while open.contains(where: { !$0.isTerminated }), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(300))
            }
            for app in open where !app.isTerminated {
                if let id = app.bundleIdentifier { refused.insert(id) }
                Self.log("\(app.localizedName ?? "an app") didn't quit; its items stay")
                reopen.removeAll { $0 == app.bundleURL }
            }
        }
        for item in items {
            if let app = item.apps.first(where: { $0.bundleID.map(refused.contains) ?? false }) {
                outcome(item.id, .skipped("\(app.name) didn't quit, so Runbar left it alone"))
            }
        }

        // 2. Everything that needs the password, behind one prompt.
        var adminFailed: [String: String] = [:]
        let adminItems = items.filter { $0.needsPassword && run?.outcomes[$0.id] == nil }
        if !adminItems.isEmpty {
            run?.phase = .password
            var commands: [String] = []
            var owner: [Int: String] = [:]
            for item in adminItems {
                guard case .mac(let f) = item else { continue }
                for step in f.steps {
                    if case .admin(let command, _) = step {
                        owner[commands.count] = item.id
                        commands.append(command)
                    }
                }
            }
            let names = MacScanner.list(adminItems.map(\.name))
            let prompt = "Runbar is clearing \(adminItems.count == 1 ? "an item" : "\(adminItems.count) items") from your basket that need your password: \(names)."
            Self.log("asking for the password once, for \(commands.count) \(commands.count == 1 ? "step" : "steps")")
            let script = commands
            let result = await Self.background { MacCleaner.runAdmin(script, prompt: prompt) }
            for (index, code) in result.codes.enumerated() {
                guard let id = owner[index] else { continue }
                let line = result.output[index]?.last ?? ""
                Self.log("root: \(commands[index]) → \(code.map { "exit \($0)" } ?? "didn't run")\(line.isEmpty ? "" : " · \(line)")")
                if result.cancelled {
                    adminFailed[id] = "you closed the password prompt"
                } else if code != 0, adminFailed[id] == nil {
                    adminFailed[id] = code == nil ? "it didn't run" : (line.isEmpty ? "exit code \(code!)" : line)
                }
            }
            for item in adminItems where adminFailed[item.id] != nil {
                outcome(item.id, result.cancelled ? .skipped(adminFailed[item.id]!) : .failed(adminFailed[item.id]!))
            }
        }

        // 3. One item after the other.
        run?.phase = .clearing
        for item in items {
            guard run?.outcomes[item.id] == nil else { continue }
            if run?.stopping == true {
                outcome(item.id, .skipped("you stopped the basket before it"))
                continue
            }
            run?.current = item.id
            switch item {
            case .project(let disk):
                Self.log("\(item.name): through the Projects view")
                let result = await DiskModel.shared.runFromBasket(disk)
                Self.log("\(item.name): \(result.title) · \(result.detail)")
                outcome(item.id, result.ok ? .cleared : .failed(result.title))
            case .mac(let f):
                let failure = await Self.background { () -> String? in
                    for step in f.steps {
                        if let error = Self.carryOut(step, probe: probe, shell: shell) {
                            Self.log("\(f.name): \(step.describe) → \(error)")
                            return error
                        }
                        if !step.needsPassword { Self.log("\(f.name): \(step.describe) → done") }
                    }
                    return nil
                }
                outcome(item.id, failure.map(BasketOutcome.failed) ?? (f.movesToTrash ? .trashed : .cleared))
            }
            run?.current = nil
        }

        // 4. Open again what was quit.
        run?.phase = .reopening
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        for url in reopen {
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
        }

        // 5. APFS frees space a moment after a delete.
        run?.phase = .measuring
        try? await Task.sleep(for: .seconds(2))
        let after = VolumeSpace.read()?.free
        let finished = run ?? started
        let report = BasketReport(date: Date(), freeBefore: finished.freeBefore, freeAfter: after, items: items,
                                  outcomes: finished.outcomes, reopened: reopen.map { $0.deletingPathExtension().lastPathComponent })
        Self.log("done: \(report.cleared.count) cleared, \(report.trashed.count) to the Trash, \(report.missed.count) left · free \(after.map(Format.memory) ?? "?")")
        self.report = report
        let done = Set(items.filter { finished.outcomes[$0.id]?.ok == true }.map(\.id))
        basket.removeAll { done.contains($0.id) }
        lastOut = nil
        run = nil
        screen = .report
        refreshSpace()
        DiskModel.shared.refreshFreeSpace()
        let sections = Set(items.compactMap { item -> MacSection? in if case .mac(let f) = item { return f.section } else { return nil } })
        if !sections.isEmpty { scan(only: sections) }
    }

    /// Puts what didn't clear back in the basket, to try again.
    func retryMissed() {
        guard let report else { return }
        for item in report.missed where !contains(item.id) { basket.append(item) }
        screen = .basket
    }

    func emptyTrash() {
        let probe = self.probe
        Task { @MainActor in
            let failed = await Self.background { () -> Bool in
                if (try? MacCleaner.emptyTrash(probe: probe)) != nil { return false }
                return Command.run(["/usr/bin/osascript", "-e", MacCleaner.emptyTrashScript], timeout: 600).status != 0
            }
            Self.log(failed ? "emptying the Trash didn't work" : "emptied the Trash")
            refreshSpace()
            DiskModel.shared.refreshFreeSpace()
            if !failed { report?.trashEmptied = true }
            scan(only: [.trash])
        }
    }

    /// One step; nil when it worked, or what went wrong.
    nonisolated static func carryOut(_ step: CleanStep, probe: ToolProbe, shell: String) -> String? {
        do {
            switch step {
            case .delete(let path): try MacCleaner.delete(path, probe: probe)
            case .deleteOld(let path, let days, let keep): try MacCleaner.deleteOld(path, days: days, keep: keep, probe: probe)
            case .trash(let path): try MacCleaner.trash(path, probe: probe)
            case .trashArchive(let path): try MacCleaner.trashArchive(path, probe: probe)
            case .ollamaModel(let manifest, let models): try MacCleaner.removeOllamaModel(manifest: manifest, models: models, probe: probe)
            case .removeWorktree(let path, let repo):
                guard let git = probe.tools["git"] else { return "git isn't on your PATH" }
                if let kept = try WorktreeCleaner.remove(path, repo: repo, git: git) {
                    log("  its ignored files that don't rebuild are in \(Paths.abbreviate(kept))")
                }
            case .emptyTrash:
                if (try? MacCleaner.emptyTrash(probe: probe)) == nil,
                   Command.run(["/usr/bin/osascript", "-e", MacCleaner.emptyTrashScript], timeout: 600).status != 0 {
                    return "Finder didn't empty the Trash"
                }
            case .run(let command):
                let result = Command.shell(shell, command, timeout: 1800, mergeErrors: true)
                let lines = TerminalText.lines(from: result.output)
                for line in lines.suffix(20) { log("  \(line)") }
                if result.timedOut { return "\(command) took over 30 minutes and was stopped" }
                if result.status != 0 { return "\(command) failed · exit code \(result.status)" + (lines.last.map { ": \($0)" } ?? "") }
            case .admin: break
            }
            return nil
        } catch {
            return "\(error)"
        }
    }

    nonisolated static func background<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: work()) }
        }
    }

    nonisolated static func log(_ line: String) {
        let url = logURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    /// The report as text, for the clipboard.
    func reportText() -> String {
        guard let r = report else { return "" }
        var lines = ["Runbar · basket cleared \(Format.stamp(r.date))"]
        if let before = r.freeBefore, let after = r.freeAfter {
            lines.append("Free space: \(Format.memory(before)) → \(Format.memory(after))")
        }
        if !r.cleared.isEmpty {
            lines.append("")
            lines.append("Cleared · \(Format.memory(r.freedNow))")
            lines += r.cleared.map { "- \($0.name): \(Format.memory($0.bytes))" }
        }
        if !r.trashed.isEmpty {
            lines.append("")
            lines.append("In the Trash · \(Format.memory(r.inTrash))")
            lines += r.trashed.map { "- \($0.name): \(Format.memory($0.bytes))" }
        }
        if !r.missed.isEmpty {
            lines.append("")
            lines.append("Not cleared")
            lines += r.missed.map { "- \($0.name): \(r.outcomes[$0.id]?.reason ?? "skipped")" }
        }
        let back = r.cleared.compactMap { item in item.comesBack.map { "- \(item.name): \($0)" } }
        if !back.isEmpty {
            lines.append("")
            lines.append("Comes back")
            lines += back
        }
        if !r.reinstall.isEmpty {
            lines.append("")
            lines.append("Reinstall")
            lines += r.reinstall.map { "- \(DiskModel.place(of: $0)): \($0.install ?? "")" }
        }
        return lines.joined(separator: "\n")
    }
}

#if DEBUG
extension MacDiskModel {
    /// Landing page shots: a made-up Mac, its disk included, so nothing of this Mac shows. Nothing can be cleared from it.
    func loadDemo(_ list: [MacFinding], space: VolumeSpace, scannedAt: Date) {
        findings = Dictionary(grouping: list, by: \.section)
        scanning = []
        self.scannedAt = scannedAt
        fullDiskAccess = true
        self.space = space
        volumeName = "Macintosh HD"
        openApps = []
        basket = []
        lastOut = nil
        run = nil
        report = nil
        screen = nil
    }
}
#endif

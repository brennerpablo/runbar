import AppKit
import RunbarCore
import SwiftUI

// MARK: - Model

/// The Worktrees tab: the git worktrees coding agents left, which ones can go, and removing those picked.
@MainActor @Observable
final class WorktreesModel {
    static let shared = WorktreesModel()

    /// Worktrees first, then folders no repository knows, then what the recovery folder keeps.
    private(set) var findings: [MacFinding] = []
    /// The agents behind the worktrees found, in a fixed order.
    private(set) var agents: [WorktreeAgent] = []
    private(set) var scanning = false
    private(set) var scannedAt: Date?
    private(set) var gitMissing = false
    /// Finding ids to remove. Leftovers start picked.
    var picked: Set<String> = []
    /// Ids the last removal couldn't take, and why.
    private(set) var failures: [String: String] = [:]
    /// The removal under way: what's left to do and the one being removed.
    private(set) var queue: [String] = []
    private(set) var current: String?
    private(set) var result: Outcome?

    struct Outcome: Equatable {
        var removed: Int
        var freed: UInt64
        var failed: Int
        /// Some ignored files went to the recovery folder.
        var keptFiles: Bool
    }

    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var probe: ToolProbe?

    var hasScanned: Bool { scannedAt != nil }
    var isRemoving: Bool { current != nil || !queue.isEmpty }
    var worktrees: [MacFinding] { findings.filter { $0.id.hasPrefix("worktree:") } }
    var leftovers: [MacFinding] { findings.filter { $0.group == "Leftovers" } }
    var pickedFindings: [MacFinding] { findings.filter { picked.contains($0.id) && $0.addable } }
    var pickedBytes: UInt64 { pickedFindings.reduce(0) { $0 + $1.bytes } }
    var totalBytes: UInt64 { worktrees.reduce(0) { $0 + $1.bytes } }
    var canRemoveAny: Bool { findings.contains(where: \.addable) }

    func scanIfStale(maxAge: TimeInterval = 900) {
        guard !scanning, !isRemoving else { return }
        if let scannedAt, Date().timeIntervalSince(scannedAt) < maxAge { return }
        scan()
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        let shell = AppModel.shared.config.settings.shell
        let hints = MacDiskModel.repoHints
        let known = probe
        DispatchQueue.global(qos: .utility).async {
            let probe = known ?? ToolProbe.read(shell: shell)
            let found = probe.tools["git"].map { WorktreeScanner.scan(git: $0, hints: hints, env: probe.env) } ?? WorktreeScanner.Found()
            let findings = MacScanner.worktreeFindings(found)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.store(found, findings, probe: probe) }
            }
        }
    }

    /// Snapshot mode: scans before drawing.
    func scanNow() {
        let probe = ToolProbe.read(shell: AppModel.shared.config.settings.shell)
        let found = probe.tools["git"].map { WorktreeScanner.scan(git: $0, hints: MacDiskModel.repoHints, env: probe.env) } ?? WorktreeScanner.Found()
        store(found, MacScanner.worktreeFindings(found), probe: probe)
    }

    private func store(_ found: WorktreeScanner.Found, _ findings: [MacFinding], probe: ToolProbe) {
        self.probe = probe
        let used = Set(found.worktrees.map(\.agent) + found.orphans.map(\.agent))
        agents = WorktreeAgent.allCases.filter { $0 != .other && used.contains($0) }
        gitMissing = probe.tools["git"] == nil
        show(findings)
    }

    #if DEBUG
    /// README screenshots: made-up worktrees. Nothing can be removed from them.
    func loadDemo(_ findings: [MacFinding], agents: [WorktreeAgent]) {
        self.agents = agents
        show(findings)
    }
    #endif

    private func show(_ findings: [MacFinding]) {
        self.findings = findings
        // What was there before keeps the choice made; what's new starts as its group says.
        picked = Set(findings.filter { $0.addable && (seen.contains($0.id) ? picked.contains($0.id) : $0.picked) }.map(\.id))
        seen = Set(findings.map(\.id))
        failures = failures.filter { seen.contains($0.key) }
        scannedAt = Date()
        scanning = false
    }

    func toggle(_ id: String) {
        guard !isRemoving else { return }
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
    }

    func dismissResult() { result = nil }

    /// Removes the picked ones one after the other: git for worktrees, the Trash for the rest.
    func removePicked() {
        let list = pickedFindings
        guard !list.isEmpty, !isRemoving, let probe else { return }
        let shell = AppModel.shared.config.settings.shell
        queue = list.map(\.id)
        failures = [:]
        result = nil
        MacDiskModel.log("── Runbar · \(Format.stamp(Date())) · removing \(list.count) from Worktrees, \(Format.memory(list.reduce(0) { $0 + $1.bytes }))")
        Task { @MainActor in
            var outcome = Outcome(removed: 0, freed: 0, failed: 0, keptFiles: false)
            let recoveryBefore = DiskSize.children(WorktreeCleaner.recoveryRoot).count
            for finding in list {
                queue.removeAll { $0 == finding.id }
                current = finding.id
                let error = await MacDiskModel.background { () -> String? in
                    for step in finding.steps {
                        if let error = MacDiskModel.carryOut(step, probe: probe, shell: shell) {
                            MacDiskModel.log("\(finding.name): \(step.describe) → \(error)")
                            return error
                        }
                        MacDiskModel.log("\(finding.name): \(step.describe) → done")
                    }
                    return nil
                }
                if let error {
                    failures[finding.id] = error
                    outcome.failed += 1
                } else {
                    picked.remove(finding.id)
                    outcome.removed += 1
                    outcome.freed += finding.bytes
                }
            }
            current = nil
            outcome.keptFiles = DiskSize.children(WorktreeCleaner.recoveryRoot).count > recoveryBefore
            result = outcome
            MacDiskModel.shared.refreshSpace()
            DiskModel.shared.refreshFreeSpace()
            // A removed worktree takes its node_modules and build output out of the Projects view too.
            if outcome.removed > 0, DiskModel.shared.hasMeasured { DiskModel.shared.scan() }
            scan()
        }
    }

    /// The folder a finding stands for.
    static func folder(of finding: MacFinding) -> String? {
        for step in finding.steps {
            switch step {
            case .removeWorktree(let path, _), .trash(let path): return path
            default: continue
            }
        }
        return nil
    }
}

/// How each group reads, in the order the tab lists them.
enum WorktreeGroups {
    static let order = ["Leftovers", "Still in a session", "Not from an agent", "In use", "Has your work", "No repository", "Recovery folder"]

    static func note(_ group: String) -> String {
        switch group {
        case "Leftovers": return "no session uses them"
        case "Still in a session": return "used in the last \(Int(WorktreeScanner.recentDays)) days"
        case "Not from an agent": return "never picked for you"
        case "In use": return "something works in them"
        case "Has your work": return "Runbar won't remove these"
        case "No repository": return "they go to the Trash"
        case "Recovery folder": return "kept from removed worktrees"
        default: return ""
        }
    }

    /// How Runbar finds them and what keeps one, for the tooltip under the list.
    static let about = "Runbar looks in your projects' repositories, the folders Claude Code, Codex and your editors worked in, and where Codex, Cursor and Conductor keep their worktrees. Changes not committed, commits on no branch, a lock, a rebase or merge under way, or a process working inside keep a worktree where it is. Removing one runs git worktree remove, so its branch stays; ignored files Runbar doesn't know to rebuild themselves (.env, a local database) move to the recovery folder first."

    enum Mark { case warn, live, ring, warnRing, muted }

    static func mark(_ group: String) -> Mark {
        switch group {
        case "Leftovers": return .warn
        case "In use": return .live
        case "No repository": return .warnRing
        case "Recovery folder": return .muted
        default: return .ring
        }
    }
}

// MARK: - Tab

/// Under the tabs: how many worktrees, how much they take, whose they are, and scan again.
struct WorktreesHeader: View {
    var body: some View {
        let wt = WorktreesModel.shared
        let count = wt.worktrees.count
        HStack(alignment: .center, spacing: 6) {
            Text(wt.hasScanned ? "\(count) \(count == 1 ? "worktree" : "worktrees")" : "Worktrees")
                .font(.system(size: 12.5, weight: .semibold))
                .fixedSize()
            if wt.hasScanned && count > 0 {
                Text(([WorktreeSize.text(wt.totalBytes)] + [wt.agents.map(\.name).joined(separator: ", ")].filter { !$0.isEmpty }).joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.rbText3)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(wt.agents.map(\.name).joined(separator: ", "))
            }
            Spacer(minLength: 8)
            if wt.scanning {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14)
                    Text("looking…").font(.system(size: 11.5)).foregroundStyle(Color.rbText3)
                }
                .fixedSize()
            } else {
                Button { wt.scan() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10.5, weight: .bold))
                        Text("Scan again")
                    }
                }
                .buttonStyle(TextButtonStyle(accent: true, size: 11.5))
                .padding(.trailing, -6)
                .disabled(wt.isRemoving)
                .help(wt.scannedAt.map { "Looked \(DiskText.scanned($0))" } ?? "Look for agent worktrees")
            }
        }
        .padding(.leading, 2)
        .frame(height: 26)
    }
}

/// The tab's list: a card per group, a row per worktree.
struct WorktreesList: View {
    var query = ""
    @Environment(\.theme) private var theme

    var body: some View {
        let wt = WorktreesModel.shared
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = wt.findings.filter { q.isEmpty || "\($0.name) \($0.detail) \($0.group ?? "")".lowercased().contains(q) }
        VStack(alignment: .leading, spacing: 8) {
            if let result = wt.result { ResultCard(result: result) }
            if wt.gitMissing {
                Banner(text: "git isn't on your PATH, so Runbar can't list worktrees.", tone: .info)
            } else if !wt.hasScanned {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                    Text("Looking for worktrees from Claude Code, Codex, Cursor and Conductor…")
                        .font(.system(size: 12)).foregroundStyle(Color.rbText2)
                }
                .padding(.horizontal, Layout.rowInset)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .rbCard(theme)
            } else if wt.findings.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 18, weight: .medium)).foregroundStyle(Color.rbText3)
                    Text("No agent worktrees").font(.system(size: 13, weight: .semibold))
                    Text("Claude Code, Codex, Cursor and Conductor haven't left any in your repositories.")
                        .font(.system(size: 12)).foregroundStyle(Color.rbText2).multilineTextAlignment(.center)
                        .frame(maxWidth: 280)
                }
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
                .rbCard(theme)
            } else {
                ForEach(WorktreeGroups.order, id: \.self) { group in
                    let rows = shown.filter { $0.group == group }
                    if !rows.isEmpty { GroupCard(group: group, rows: rows) }
                }
                if shown.isEmpty {
                    Text("No matching worktrees.")
                        .font(.system(size: 12.5)).foregroundStyle(Color.rbText2)
                        .frame(maxWidth: .infinity).padding(.vertical, 28)
                }
            }
        }
    }
}

private struct GroupCard: View {
    let group: String
    let rows: [MacFinding]
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                mark
                Text(group).font(.system(size: 12.5, weight: .semibold)).fixedSize()
                Text(WorktreeGroups.note(group)).font(.system(size: 11)).foregroundStyle(Color.rbText3).lineLimit(1)
                Spacer(minLength: 4)
                Text(WorktreeSize.text(rows.reduce(0) { $0 + $1.bytes }))
                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.rbText2)
            }
            .padding(.horizontal, Layout.rowInset)
            .frame(height: 34)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(rows) { finding in
                Hairline()
                WorktreeRow(finding: finding)
            }
        }
        .rbCard(theme)
    }

    @ViewBuilder
    private var mark: some View {
        switch WorktreeGroups.mark(group) {
        case .warn: Circle().fill(Color.rbWarnFill).frame(width: 8, height: 8)
        case .live: Circle().fill(Color.rbLiveFill).frame(width: 8, height: 8)
        case .warnRing: Circle().strokeBorder(Color.rbWarnFill, lineWidth: 1.5).frame(width: 8, height: 8)
        case .ring: Circle().strokeBorder(Color.rbRing, lineWidth: 1.5).frame(width: 8, height: 8)
        case .muted: Circle().fill(Color.rbDepsBar).frame(width: 8, height: 8)
        }
    }
}

/// "runbar › fix-panel", whose it is and where its commits are, why it stays, its size and a check box.
private struct WorktreeRow: View {
    let finding: MacFinding
    @ViewState private var hover = false

    var body: some View {
        let wt = WorktreesModel.shared
        let on = wt.picked.contains(finding.id)
        let parts = finding.name.components(separatedBy: " › ")
        let note = self.note(wt)
        HStack(alignment: .top, spacing: 10) {
            if finding.addable {
                if wt.current == finding.id {
                    ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14).padding(.top, 1)
                } else {
                    CheckBox(on: on).padding(.top, 1)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if parts.count == 2 {
                        Text("\(parts[0]) ›").font(.system(size: 12.5)).foregroundStyle(Color.rbText3).fixedSize()
                    }
                    Text(parts.last ?? finding.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(finding.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.rbText2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note.text)
                        .font(.system(size: 11))
                        .foregroundStyle(note.color)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 6) {
                Text(WorktreeSize.text(finding.bytes)).font(.system(size: 12, weight: .medium, design: .monospaced))
                if !finding.addable, let folder = WorktreesModel.folder(of: finding) {
                    Button("Open") { Self.open(folder) }
                        .buttonStyle(RBButtonStyle())
                        .controlSize(.mini)
                        .help(Self.editor.map { "Open in \($0.name)" } ?? "Show in Finder")
                }
            }
        }
        .padding(.leading, Layout.rowInset)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .background(finding.addable && on ? Color.rbLiveSoft.opacity(0.25) : (hover && finding.addable ? Color.rbControl.opacity(0.5) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if finding.addable { wt.toggle(finding.id) } }
        .contextMenu { menu }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(finding.name), \(WorktreeSize.text(finding.bytes)). \(finding.detail)\(note.map { ". \($0.text)" } ?? "")")
        .accessibilityAddTraits(finding.addable ? .isButton : [])
        .accessibilityValue(finding.addable ? (on ? "Picked to remove" : "Not picked") : "")
    }

    private func note(_ wt: WorktreesModel) -> (text: String, color: Color)? {
        if let failure = wt.failures[finding.id] { return ("Stayed: \(failure)", .rbWarn) }
        if let warning = finding.warning { return (warning, finding.group == "In use" ? .rbLive : .rbWarn) }
        if let keeps = finding.keeps { return ("Keeps \(keeps)", .rbText3) }
        return nil
    }

    @ViewBuilder
    private var menu: some View {
        if let folder = WorktreesModel.folder(of: finding) {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
            ForEach(Editors.installed, id: \.bundleID) { app in
                Button("Open in \(app.name)") { Editors.open(folder, with: app) }
            }
            Button("Copy path") { Pasteboard.copy(folder) }
        }
    }

    /// The first editor installed (terminals aside), else Finder.
    static var editor: Editors.App? {
        Editors.installed.first { ["VS Code", "Cursor", "Zed"].contains($0.name) }
    }

    static func open(_ folder: String) {
        if let editor { Editors.open(folder, with: editor) } else { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
    }
}

/// Sizes in this tab: a fresh worktree weighs next to nothing, and "0.0 MB" reads as empty.
enum WorktreeSize {
    static func text(_ bytes: UInt64) -> String {
        bytes < 1_000_000 ? "< 1 MB" : Format.memory(bytes)
    }
}

/// A check box in the app's colors.
struct CheckBox: View {
    let on: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        ZStack {
            if on {
                shape.fill(Color.rbPrimary)
                Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(Color.rbOnPrimary)
            } else {
                shape.strokeBorder(Color.rbRing, lineWidth: 1.25)
            }
        }
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}

/// After a removal: what went, and where the kept files are.
private struct ResultCard: View {
    let result: WorktreesModel.Outcome
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: result.failed > 0 && result.removed == 0 ? "exclamationmark.triangle" : "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(result.failed > 0 && result.removed == 0 ? Color.rbWarn : Color.rbLive)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(Color.rbText2).fixedSize(horizontal: false, vertical: true)
                if result.keptFiles {
                    Button("Open the recovery folder") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: WorktreeCleaner.recoveryRoot, isDirectory: true))
                    }
                    .buttonStyle(TextButtonStyle(accent: true, size: 11.5))
                    .padding(.leading, -8)
                }
            }
            Spacer(minLength: 4)
            Button { WorktreesModel.shared.dismissResult() } label: {
                Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Color.rbText2)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, Layout.rowInset)
        .padding(.trailing, 6)
        .padding(.vertical, 10)
        .rbCard(theme)
    }

    private var title: String {
        if result.removed == 0 { return result.failed == 1 ? "It stayed" : "They stayed" }
        return "Removed \(result.removed) · \(WorktreeSize.text(result.freed))"
    }

    private var detail: String {
        var parts: [String] = []
        if result.removed > 0 { parts.append("Their branches stay in the repository.") }
        if result.failed > 0 { parts.append("\(result.failed) stayed; each says why.") }
        return parts.joined(separator: " ")
    }
}

/// Under the list: the one button, and what removing does.
struct WorktreesBar: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let wt = WorktreesModel.shared
        let picked = wt.pickedFindings
        VStack(spacing: 6) {
            if wt.isRemoving {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                    Text(progress(wt)).font(.system(size: 12)).foregroundStyle(Color.rbText2).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, minHeight: 32)
            } else {
                Button { wt.removePicked() } label: {
                    Text(label(picked)).frame(maxWidth: .infinity)
                }
                .rbButton(theme, prominent: !picked.isEmpty)
                .disabled(picked.isEmpty)
            }
            Text("Branches stay. Ignored files that don't rebuild (.env, a local database) move to the recovery folder first.")
                .font(.system(size: 11))
                .foregroundStyle(Color.rbText3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .help(WorktreeGroups.about)
        }
    }

    private func label(_ picked: [MacFinding]) -> String {
        guard !picked.isEmpty else { return "Nothing picked" }
        let size = WorktreeSize.text(picked.reduce(0) { $0 + $1.bytes })
        let leftovers = picked.allSatisfy { $0.group == "Leftovers" }
        let noun = leftovers ? (picked.count == 1 ? "leftover" : "leftovers") : (picked.count == 1 ? "item" : "items")
        return "Remove \(picked.count) \(noun) · \(size)"
    }

    private func progress(_ wt: WorktreesModel) -> String {
        let name = wt.current.flatMap { id in wt.findings.first { $0.id == id }?.name } ?? ""
        let left = wt.queue.count
        return left > 0 ? "Removing \(name) · \(left) more" : "Removing \(name)"
    }
}

import AppKit
import RunbarCore
import SwiftUI

// MARK: - Scope

/// Projects / This Mac, each with what it holds to clear.
struct DiskScopePicker: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        let disk = DiskModel.shared
        let outer = RoundedRectangle(cornerRadius: theme.controlRadius + 1, style: .continuous)
        let inner = RoundedRectangle(cornerRadius: theme.controlRadius - 2, style: .continuous)
        HStack(spacing: 3) {
            option(.projects, "Projects", disk.hasMeasured ? Format.memory(disk.total) : nil, inner)
            option(.mac, "This Mac", mac.hasMeasured ? Format.memory(mac.total) : nil, inner)
        }
        .padding(3)
        .background(Color.rbCardFill, in: outer)
        .overlay(outer.strokeBorder(Color.rbCardBorder))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Disk scope")
    }

    private func option(_ scope: DiskScope, _ label: String, _ size: String?, _ shape: RoundedRectangle) -> some View {
        let mac = MacDiskModel.shared
        let on = mac.scope == scope
        return Button {
            guard mac.scope != scope else { return }
            withAnimation(.snappy(duration: 0.2)) { mac.scope = scope }
            if scope == .mac { mac.scanIfStale() } else { DiskModel.shared.scanIfStale() }
        } label: {
            HStack(spacing: 6) {
                Text(label).font(.system(size: 12, weight: on ? .semibold : .regular))
                if let size {
                    Text(size).font(.system(size: 11, design: .monospaced)).foregroundStyle(on ? Color.rbText2 : Color.rbText3)
                }
            }
            .foregroundStyle(on ? Color.primary : Color.rbText2)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background { if on { shape.fill(Color.rbSegmentOn).shadow(color: .black.opacity(0.14), radius: 0.5, y: 0.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Overview

/// This Mac: the disk's space, then what can be cleared, grouped by what happens after.
struct MacOverview: View {
    var query = ""
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        VStack(alignment: .leading, spacing: 8) {
            if !q.isEmpty {
                matches(mac, q)
            } else {
                content(mac)
            }
        }
    }

    /// Search: every finding whose name, place or group matches, under its screen's name.
    @ViewBuilder
    private func matches(_ mac: MacDiskModel, _ q: String) -> some View {
        let found = mac.findings.values.flatMap { $0 }.filter { f in
            "\(f.name) \(f.detail) \(f.group ?? "") \(f.section.title)".lowercased().contains(q)
        }
        let screens: [MacScreen] = [.caches, .vms, .xcode, .models, .largeFiles, .leftovers, .system]
        ForEach(screens, id: \.self) { screen in
            let list = found.filter { MacScreen.of($0.section) == screen }.sorted { $0.bytes > $1.bytes }
            if !list.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Button { mac.screen = screen } label: {
                        HStack {
                            Text(ScreenText.title(screen)).font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.rbText3)
                        }
                        .padding(.horizontal, Layout.rowInset).frame(height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    ForEach(list) { finding in
                        Hairline()
                        FindingRow(finding: finding)
                    }
                }
                .rbCard(theme)
            }
        }
        if found.isEmpty {
            Text(mac.hasMeasured ? "Nothing on this Mac matches." : "This Mac isn't measured yet.")
                .font(.system(size: 12.5)).foregroundStyle(Color.rbText2)
                .frame(maxWidth: .infinity).padding(.vertical, 28)
        }
    }

    @ViewBuilder
    private func content(_ mac: MacDiskModel) -> some View {
        if !mac.hasMeasured {
            measuring(mac)
        } else {
            ForEach(Afterwards.allCases, id: \.self) { after in
                OverviewGroup(after: after)
            }
        }
        if !mac.fullDiskAccess { AccessNote() }
    }

    private func measuring(_ mac: MacDiskModel) -> some View {
        let sections: [MacSection] = [.devCaches, .appCaches, .logs, .vms, .xcode, .models, .largeFiles, .leftovers, .system]
        return VStack(spacing: 0) {
            ForEach(Array(sections.enumerated()), id: \.element) { index, section in
                if index > 0 { Hairline() }
                HStack(spacing: 8) {
                    if mac.scanning.contains(section) {
                        ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                    } else if mac.findings[section] != nil {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.rbLive).frame(width: 14)
                    } else {
                        Circle().strokeBorder(Color.rbRing, lineWidth: 1.5).frame(width: 9, height: 9).frame(width: 14)
                    }
                    Text(section.title).font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    if let found = mac.findings[section] {
                        Text(Format.memory(found.reduce(0) { $0 + $1.bytes }))
                            .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.rbText2)
                    } else {
                        Text(mac.scanning.contains(section) ? "measuring…" : "waiting")
                            .font(.system(size: 11.5)).foregroundStyle(Color.rbText3)
                    }
                }
                .padding(.horizontal, Layout.rowInset)
                .frame(height: 36)
            }
            if !mac.isScanning {
                Hairline()
                Button("Measure this Mac") { mac.scan() }
                    .rbButton(theme, prominent: true)
                    .padding(Layout.rowInset)
            }
        }
        .rbCard(theme)
    }
}

/// Full Disk Access isn't on: a line under the overview, by the places it hides (Trash, Photos).
private struct AccessNote: View {
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "eye.slash").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.rbText2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Some places stay hidden").font(.system(size: 12.5, weight: .medium))
                Text("Trash, Photos, Mail, Messages and app containers need Full Disk Access.")
                    .font(.system(size: 11)).foregroundStyle(Color.rbText3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("Allow…") { MacDiskModel.shared.screen = .system }
                .buttonStyle(TextButtonStyle(accent: true, size: 11.5))
                .padding(.trailing, -4)
        }
        .padding(.leading, Layout.rowInset)
        .padding(.trailing, 8)
        .padding(.vertical, 9)
        .rbCard(theme)
    }
}

/// The disk at the top of the Disk tab: free space, what Runbar found to clear, the rest, what macOS can
/// purge, when it was measured, and the one big action.
struct DiskVolumeCard: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var model

    var body: some View {
        let mac = MacDiskModel.shared
        let disk = DiskModel.shared
        let onMac = mac.scope == .mac
        let space = mac.space
        let clearable = mac.total + disk.total
        let used = space?.used ?? 0
        let rest = used > clearable ? used - clearable : 0
        let rebuild = mac.addable.filter { $0.after == .rebuilds && $0.picked }
        let missing = rebuild.filter { !mac.contains($0.id) }
        let scanning = onMac ? mac.isScanning : disk.isScanning
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                Text(mac.volumeName).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
                if let space {
                    Text("\(DiskText.roundedSize(space.free)) free")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(disk.lowOnSpace ? Color.rbWarn : Color.rbText2)
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer(minLength: 4)
                Text(status(mac, disk, onMac: onMac))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.rbText3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if scanning {
                    ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 18, height: 18)
                } else {
                    Button { if onMac { mac.scan() } else { disk.scan() } } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10.5, weight: .bold))
                    }
                    .buttonStyle(TextButtonStyle(accent: true, size: 11.5))
                    .padding(.horizontal, -5)
                    .help(onMac ? "Measure this Mac again" : "Measure the projects again")
                    .accessibilityLabel("Measure again")
                }
            }
            .frame(height: 18)
            if let space, space.capacity > 0 {
                VolumeBar(capacity: space.capacity, parts: [(clearable, .rbLiveFill), (rest, .rbBar), (space.purgeable, .rbDepsBar)])
                // One line when it fits; purgeable goes under the other two when it doesn't.
                let purgeable = space.purgeable > 1_000_000_000
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        legend(.rbLiveFill, "Can go", clearable, exact: true)
                        legend(.rbBar, "Everything else", rest)
                        if purgeable { legend(.rbDepsBar, "Purgeable", space.purgeable) }
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 14) {
                            legend(.rbLiveFill, "Can go", clearable, exact: true)
                            legend(.rbBar, "Everything else", rest)
                            Spacer(minLength: 0)
                        }
                        if purgeable { legend(.rbDepsBar, "Purgeable", space.purgeable) }
                    }
                }
                .help("Can go: what Runbar found\(mac.hasMeasured ? "" : " in your projects (This Mac isn't measured yet)"). Everything else: apps, your files, macOS.\(space.purgeable > 0 ? " Purgeable: macOS frees it when it needs to." : "")")
            }
            if !rebuild.isEmpty {
                let bytes = rebuild.reduce(UInt64(0)) { $0 + $1.bytes }
                if missing.isEmpty {
                    Button { mac.screen = .basket } label: {
                        Label("In the basket · \(Format.memory(bytes))", systemImage: "checkmark").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(InBasketButtonStyle())
                } else {
                    Button { mac.add(missing) } label: {
                        Text("Add all that rebuilds itself · \(Format.memory(missing.reduce(0) { $0 + $1.bytes }))").frame(maxWidth: .infinity)
                    }
                    .rbButton(theme, prominent: true)
                    .help("Caches and logs every app and tool fills again: \(MacScanner.list(missing.map(\.name)))")
                }
            }
        }
        .padding(12)
        .rbCard(theme)
        .onAppear { if mac.space == nil { mac.refreshSpace() } }
    }

    private func status(_ mac: MacDiskModel, _ disk: DiskModel, onMac: Bool) -> String {
        if onMac { return mac.isScanning ? "measuring this Mac…" : DiskText.scanned(mac.scannedAt) }
        let current = disk.scanning.compactMap { id in model.config.projects.first { $0.id == id }?.name }.sorted().first
        return disk.isScanning ? "measuring\(current.map { " \($0)" } ?? "")…" : DiskText.scanned(disk.scannedAt)
    }

    /// `exact`: the size as the Disk tab says it, so both read the same.
    private func legend(_ color: Color, _ name: String, _ bytes: UInt64, exact: Bool = false) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
            Text(name).font(.system(size: 11.5)).foregroundStyle(Color.rbText2).fixedSize()
            Text(exact ? Format.memory(bytes) : DiskText.roundedSize(bytes)).font(.system(size: 11.5, weight: .medium, design: .monospaced)).fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Parts of the disk against its capacity; the empty rest of the track is free space.
struct VolumeBar: View {
    let capacity: UInt64
    let parts: [(UInt64, Color)]

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    if part.0 > 0 {
                        part.1.frame(width: max(2, geo.size.width * CGFloat(part.0) / CGFloat(max(capacity, 1))))
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 8)
        .background(Color.rbControl)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

/// The dot that says what happens after: green, grey, orange, or a ring for the password.
struct AfterDot: View {
    let after: Afterwards
    var size: CGFloat = 8

    var body: some View {
        switch after {
        case .rebuilds: Circle().fill(Color.rbLiveFill).frame(width: size, height: size)
        case .comesBack: Circle().fill(Color.rbDepsBar).frame(width: size, height: size)
        case .yourCall: Circle().fill(Color.rbWarnFill).frame(width: size, height: size)
        case .password: Circle().strokeBorder(Color.rbText2, lineWidth: 2).frame(width: size, height: size)
        }
    }
}

/// One kind of "after": a row per place, each opening its screen.
private struct OverviewGroup: View {
    let after: Afterwards
    @Environment(\.theme) private var theme

    private struct Row: Identifiable {
        var id: String
        var icon: String
        var title: String
        var subtitle: String
        var bytes: UInt64?
        var badge: String?
        var open: () -> Void
        var link: String?
    }

    var body: some View {
        let rows = self.rows
        if !rows.isEmpty {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    AfterDot(after: after)
                    Text(after.title).font(.system(size: 12.5, weight: .semibold))
                    Text(after.note).font(.system(size: 11.5)).foregroundStyle(Color.rbText3).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Format.memory(rows.reduce(0) { $0 + ($1.bytes ?? 0) }))
                        .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.rbText2)
                }
                .padding(.horizontal, Layout.rowInset)
                .frame(height: 34)
                ForEach(rows) { row in
                    Hairline()
                    Button(action: row.open) {
                        HStack(spacing: 10) {
                            Image(systemName: row.icon)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.rbText2)
                                .frame(width: 26, height: 26)
                                .background(Color.rbControl, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                Text(row.subtitle).font(.system(size: 11)).foregroundStyle(Color.rbText3).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if let badge = row.badge {
                                Text(badge)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Color.rbWarn)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.rbWarnSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            if let bytes = row.bytes {
                                Text(Format.memory(bytes)).font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            }
                            if let link = row.link {
                                Text(link).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.rbLive)
                            } else {
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.rbText3)
                            }
                        }
                        .padding(.horizontal, Layout.rowInset)
                        .padding(.vertical, 7)
                        .frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .rbCard(theme)
        }
    }

    private var rows: [Row] {
        let mac = MacDiskModel.shared
        func names(_ list: [MacFinding], limit: Int = 4) -> String {
            let n = list.sorted { $0.bytes > $1.bytes }.map(\.name)
            return n.count <= limit ? n.joined(separator: ", ") : n.prefix(limit).joined(separator: ", ") + " +\(n.count - limit)"
        }
        func row(_ section: MacSection, _ icon: String, subtitle: String? = nil, badge: String? = nil) -> Row? {
            let list = mac.items(section)
            guard !list.isEmpty else { return nil }
            let hidden = list.allSatisfy { !$0.sizeKnown && !$0.addable }
            return Row(id: section.rawValue, icon: icon, title: section.title,
                       subtitle: subtitle ?? (hidden ? list[0].detail : names(list)),
                       bytes: hidden ? nil : list.reduce(0) { $0 + $1.bytes }, badge: badge,
                       open: { mac.screen = MacScreen.of(section) })
        }
        switch after {
        case .rebuilds:
            return [row(.devCaches, "hammer"), row(.appCaches, "square.stack.3d.up"), row(.logs, "doc.text", subtitle: mac.items(.logs).first?.detail)]
                .compactMap { $0 }
        case .comesBack:
            let disk = DiskModel.shared
            var out: [Row] = []
            if disk.hasMeasured, disk.total > 0 {
                let projects = disk.projects.filter { $0.total > 0 }.count
                let byName = Dictionary(grouping: disk.projects.flatMap(\.items).filter { $0.category != .tools }, by: \.name)
                    .mapValues { $0.reduce(UInt64(0)) { $0 + $1.bytes } }
                let kinds = byName.keys.sorted { byName[$0]! > byName[$1]! }.prefix(3).joined(separator: ", ")
                out.append(Row(id: "projects", icon: "folder", title: "Project folders",
                               subtitle: "\(projects) \(projects == 1 ? "project" : "projects") · \(kinds)", bytes: disk.total,
                               open: { withAnimation(.snappy(duration: 0.2)) { mac.scope = .projects } }, link: "Projects"))
            }
            let modelGroups = Set(mac.items(.models).compactMap(\.group))
            return out + [row(.vms, "shippingbox"), row(.xcode, "iphone"),
                          row(.models, "cpu", subtitle: ["Ollama", "LM Studio", "Hugging Face cache", "Chrome", "Other"].filter(modelGroups.contains)
                              .map { $0 == "Hugging Face cache" ? "Hugging Face" : $0 }.joined(separator: ", "))].compactMap { $0 }
        case .yourCall:
            let removed = mac.items(.leftovers).filter { $0.group == "Removed apps" }
            let background = removed.filter { $0.warning != nil }.count
            return [row(.largeFiles, "doc.zipper", subtitle: largeSubtitle(mac.items(.largeFiles))),
                    row(.leftovers, "app.dashed", subtitle: removed.isEmpty ? nil : names(removed, limit: 3),
                        badge: background > 0 ? "\(background) running" : nil),
                    row(.trash, "trash"), row(.photos, "photo.on.rectangle")].compactMap { $0 }
        case .password:
            return [row(.system, "lock")].compactMap { $0 }
        }
    }

    private func largeSubtitle(_ list: [MacFinding]) -> String {
        let files = list.filter { $0.group != "Backups" }.count
        let backups = list.count - files
        var parts = ["\(files) over 300 MB"]
        let year = list.filter { ($0.lastUsed.map { Date().timeIntervalSince($0) } ?? 0) > 365 * 86400 }.count
        if year > 0 { parts.append("\(year) not opened in a year") }
        if backups > 0 { parts.append(backups == 1 ? "1 device backup" : "\(backups) device backups") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Basket bar

/// Under the list while the basket holds something: what it frees, and the way to review it.
struct BasketBar: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        Button { mac.screen = mac.run != nil ? .running : .basket } label: {
            HStack(spacing: 10) {
                Image(systemName: "basket.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.rbLive)
                    .frame(width: 30, height: 30)
                    .background(Color.rbLiveSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(mac.run != nil ? "Clearing the basket…" : "Basket · \(BasketText.count(mac.basket.count))")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(BasketText.frees(now: mac.freesNow, trash: mac.toTrash))
                        .font(.system(size: 11)).foregroundStyle(Color.rbText2).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(mac.run != nil ? "Show" : "Review")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.rbOnPrimary)
                    .padding(.horizontal, 13)
                    .frame(height: 28)
                    .background(Color.rbPrimary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .padding(.leading, 10)
            .padding(.trailing, 9)
            .padding(.vertical, 8)
            .background(Color.rbLiveSoft.opacity(0.8), in: shape)
            .overlay(shape.strokeBorder(Color.rbLiveFill.opacity(0.3)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Basket, \(BasketText.count(mac.basket.count)). Review")
    }
}

enum BasketText {
    static func count(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }

    static func frees(now: UInt64, trash: UInt64) -> String {
        if now == 0 && trash > 0 { return "\(Format.memory(trash)) to the Trash" }
        return trash > 0 ? "frees \(Format.memory(now)), and \(Format.memory(trash)) from the Trash" : "frees \(Format.memory(now))"
    }
}

// MARK: - Buttons

/// "✓ In the basket": the green outline, for something already added.
struct InBasketButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Color.rbLive)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(Color.rbLiveSoft.opacity(configuration.isPressed ? 1.4 : 0.8), in: shape)
            .overlay(shape.strokeBorder(Color.rbLiveFill.opacity(0.35)))
            .contentShape(shape)
    }
}

/// A row's Add / Added toggle.
struct BasketChip: View {
    let added: Bool
    var label = "Add"
    var lock = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if added {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                } else if lock {
                    Image(systemName: "lock.fill").font(.system(size: 8.5, weight: .bold))
                }
                Text(added ? "Added" : label)
            }
            .frame(minWidth: 46)
        }
        .buttonStyle(ChipStyle(on: added))
        .controlSize(.small)
        .accessibilityLabel(added ? "In the basket, click to take it out" : "Add to the basket")
    }
}

private struct ChipStyle: ButtonStyle {
    let on: Bool

    func makeBody(configuration: Configuration) -> some View {
        ChipBody(configuration: configuration, on: on)
    }
}

private struct ChipBody: View {
    let configuration: ButtonStyleConfiguration
    let on: Bool
    @ViewState private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .font(.system(size: 11.5, weight: on ? .semibold : .medium))
            .foregroundStyle(on ? Color.rbLive : Color.primary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(on ? Color.rbLiveSoft : (hover || configuration.isPressed ? Color.rbControlHover : Color.rbControl), in: shape)
            .contentShape(shape)
            .onHover { hover = $0 }
    }
}

// MARK: - Screens

/// A screen over the panel's list: back to This Mac, its content, and the basket at the bottom.
struct MacScreenView: View {
    let screen: MacScreen
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                if screen != .running {
                    Button { back() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                            Text("This Mac")
                        }
                    }
                    .buttonStyle(TextButtonStyle(size: 13))
                    .keyboardShortcut(.cancelAction)
                } else {
                    Text("Clearing the basket").font(.system(size: 13, weight: .semibold)).padding(.leading, 8)
                }
                Spacer(minLength: 8)
                trailing(mac)
            }
            .padding(.leading, 6)
            .padding(.trailing, theme.gutter - 4)
            .padding(.top, 12)
            .frame(height: 44)

            AdaptiveScroll(maxHeight: maxHeight(mac)) {
                VStack(alignment: .leading, spacing: 10) {
                    switch screen {
                    case .basket: BasketScreen()
                    case .running: BasketRunScreen()
                    case .report: BasketReportScreen()
                    default: MacSectionScreen(screen: screen)
                    }
                }
                .padding(.horizontal, theme.gutter)
                .padding(.top, 6)
                .padding(.bottom, theme.gutter)
            }
            footer(mac)
        }
    }

    private func maxHeight(_ mac: MacDiskModel) -> CGFloat {
        switch screen {
        case .basket, .running, .report: return 640
        default: return mac.basket.isEmpty ? 660 : 600
        }
    }

    private func back() {
        let mac = MacDiskModel.shared
        withAnimation(.snappy(duration: 0.18)) { mac.screen = nil }
    }

    @ViewBuilder
    private func trailing(_ mac: MacDiskModel) -> some View {
        switch screen {
        case .basket:
            if !mac.basket.isEmpty {
                Button("Empty basket") { withAnimation(.snappy(duration: 0.2)) { mac.emptyBasket() } }
                    .buttonStyle(TextButtonStyle(size: 12))
            }
        case .running:
            EmptyView()
        case .report:
            Button {
                Pasteboard.copy(mac.reportText())
            } label: {
                Label("Copy report", systemImage: "doc.on.doc")
            }
            .buttonStyle(TextButtonStyle(accent: true, size: 12))
        default:
            let busy = screen.sections.contains { mac.scanning.contains($0) }
            if busy {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 26, height: 26)
            } else {
                Button { mac.scan(only: Set(screen.sections)) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 10.5, weight: .bold))
                        Text("Measure again")
                    }
                }
                .buttonStyle(TextButtonStyle(accent: true, size: 11.5))
            }
        }
    }

    @ViewBuilder
    private func footer(_ mac: MacDiskModel) -> some View {
        switch screen {
        case .basket:
            if !mac.basket.isEmpty {
                VStack(spacing: 6) {
                    Button { mac.clearBasket() } label: {
                        Text("Clear \(BasketText.count(mac.basket.count)) · \(Format.memory(mac.basketBytes))").frame(maxWidth: .infinity)
                    }
                    .rbButton(theme, prominent: true)
                    Text("You can keep working while it runs. Every step goes to \(Paths.abbreviate(MacDiskModel.logURL.path)).")
                        .font(.system(size: 10.5)).foregroundStyle(Color.rbText3).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, theme.gutter)
                .padding(.top, 2)
                .padding(.bottom, theme.gutter)
            }
        case .running:
            if let run = mac.run {
                Button(run.stopping ? "Stopping after this one…" : "Stop after this one") { mac.stopAfterCurrent() }
                    .rbButton(theme)
                    .disabled(run.stopping)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, theme.gutter)
                    .padding(.bottom, theme.gutter)
            }
        case .report:
            EmptyView()
        default:
            if !mac.basket.isEmpty {
                BasketBar().padding(.horizontal, theme.gutter).padding(.bottom, theme.gutter)
            }
        }
    }
}

/// The screen of one kind of finding: what's usually added, a group per heading, a row per finding.
private struct MacSectionScreen: View {
    let screen: MacScreen
    @Environment(\.theme) private var theme
    @ViewState private var kind = "All"

    var body: some View {
        let mac = MacDiskModel.shared
        let all = mac.items(on: screen)
        let shown = screen == .largeFiles && kind != "All" ? all.filter { $0.group == kind } : all
        let picked = all.filter { $0.picked && $0.addable }
        let missing = picked.filter { !mac.contains($0.id) }
        let open = Set(picked.flatMap(\.apps).filter(mac.isOpen).map(\.name)).sorted()
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(ScreenText.title(screen)).font(.system(size: 19, weight: .semibold)).tracking(-0.2)
                Text(ScreenText.subtitle(screen, all)).font(.system(size: 12)).foregroundStyle(Color.rbText2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if screen == .system { SystemAccessCard() }
            if !picked.isEmpty {
                VStack(spacing: 6) {
                    if missing.isEmpty {
                        HStack(spacing: 8) {
                            Button { mac.screen = .basket } label: {
                                Label("In the basket · \(Format.memory(picked.reduce(0) { $0 + $1.bytes }))", systemImage: "checkmark")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(InBasketButtonStyle())
                            Button("Take out") { withAnimation(.snappy(duration: 0.2)) { mac.remove(picked) } }.rbButton(theme)
                        }
                    } else {
                        Button { withAnimation(.snappy(duration: 0.2)) { mac.add(missing) } } label: {
                            Text("Add \(missing.count) to the basket · \(Format.memory(missing.reduce(0) { $0 + $1.bytes }))").frame(maxWidth: .infinity)
                        }
                        .rbButton(theme, prominent: true)
                    }
                    if !open.isEmpty {
                        Text("\(MacScanner.list(open)) \(open.count == 1 ? "quits" : "quit") only when you clear the basket, and \(open.count == 1 ? "opens" : "open") again after")
                            .font(.system(size: 11)).foregroundStyle(Color.rbText3).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            if screen == .largeFiles && !all.isEmpty { KindFilter(all: all, kind: $kind) }
            ForEach(groups(shown), id: \.name) { group in
                FindingGroup(name: group.name, findings: group.items, screen: screen)
            }
            if all.isEmpty && !screen.sections.contains(where: mac.scanning.contains) {
                Text(ScreenText.empty(screen))
                    .font(.system(size: 12.5)).foregroundStyle(Color.rbText2)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            }
            if screen == .system { LeftAloneCard() }
            if let note = ScreenText.footnote(screen) {
                Text(note).font(.system(size: 11)).foregroundStyle(Color.rbText3).lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2).padding(.top, 2)
            }
        }
    }

    private func groups(_ list: [MacFinding]) -> [(name: String, items: [MacFinding])] {
        let order = ScreenText.groupOrder(screen)
        let grouped = Dictionary(grouping: list) { $0.group ?? "" }
        return grouped.map { (name: $0.key, items: $0.value.sorted { $0.bytes > $1.bytes }) }.sorted { a, b in
            let ia = order.firstIndex(of: a.name) ?? order.count
            let ib = order.firstIndex(of: b.name) ?? order.count
            if ia != ib { return ia < ib }
            return a.items.reduce(0) { $0 + $1.bytes } > b.items.reduce(0) { $0 + $1.bytes }
        }
    }
}

private struct KindFilter: View {
    let all: [MacFinding]
    @Binding var kind: String

    var body: some View {
        let counts = Dictionary(grouping: all) { $0.group ?? "Other" }.mapValues(\.count)
        let kinds = ["All"] + ["Disk images", "Archives", "Videos", "Installers", "Models", "Data", "Backups", "Other"].filter { counts[$0] != nil }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(kinds, id: \.self) { k in
                    let on = kind == k
                    Button { kind = k } label: {
                        HStack(spacing: 4) {
                            Text(k)
                            Text("\(k == "All" ? all.count : counts[k] ?? 0)").foregroundStyle(Color.rbText3)
                        }
                        .font(.system(size: 11.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.primary : Color.rbText2)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(on ? Color.rbSegmentOn : Color.clear, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.rbCardBorder))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// A heading and its findings. Many small ones fold into one line.
private struct FindingGroup: View {
    let name: String
    let findings: [MacFinding]
    let screen: MacScreen
    @Environment(\.theme) private var theme
    @ViewState private var showSmall = false

    var body: some View {
        let small = findings.filter { $0.bytes < 100_000_000 && $0.sizeKnown }
        let fold = small.count >= 3 && screen != .largeFiles
        let shown = fold && !showSmall ? findings.filter { !($0.bytes < 100_000_000 && $0.sizeKnown) } : findings
        let after = findings.first?.after ?? .rebuilds
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if Set(findings.map(\.after)).count == 1 { AfterDot(after: after, size: 7) }
                Text(name.isEmpty ? "Found" : name).font(.system(size: 12.5, weight: .semibold))
                if let note = ScreenText.groupNote(name, screen) {
                    Text(note).font(.system(size: 11)).foregroundStyle(Color.rbText3).lineLimit(1)
                }
                Spacer(minLength: 4)
                if findings.contains(where: \.sizeKnown) {
                    Text(Format.memory(findings.reduce(0) { $0 + $1.bytes }))
                        .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.rbText2)
                }
            }
            .padding(.horizontal, Layout.rowInset)
            .frame(height: 34)
            ForEach(shown) { finding in
                Hairline()
                FindingRow(finding: finding)
            }
            if fold {
                Hairline()
                Button { withAnimation(.snappy(duration: 0.2)) { showSmall.toggle() } } label: {
                    HStack(spacing: 8) {
                        DisclosureChevron(open: showSmall)
                        Text(showSmall ? "Fewer" : "\(small.count) more under 100 MB")
                            .font(.system(size: 12)).foregroundStyle(Color.rbText2)
                        if !showSmall {
                            Text(small.map(\.name).prefix(4).joined(separator: ", "))
                                .font(.system(size: 11)).foregroundStyle(Color.rbText3).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if !showSmall {
                            Text(Format.memory(small.reduce(0) { $0 + $1.bytes }))
                                .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.rbText2)
                        }
                    }
                    .padding(.horizontal, Layout.rowInset)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .rbCard(theme)
    }
}

/// One finding: name, where it is, what it costs or keeps, its size and Add.
struct FindingRow: View {
    let finding: MacFinding
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        let open = finding.apps.filter(mac.isOpen)
        let added = mac.contains(finding.id)
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(finding.name)
                        .font(finding.section == .largeFiles || finding.section == .models
                              ? .system(size: 12.5, weight: .medium, design: .monospaced) : .system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !open.isEmpty {
                        Text("open").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.rbWarn)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.rbWarnSoft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .help("\(MacScanner.list(open.map(\.name))) is open. Runbar asks it to quit when you clear the basket.")
                    }
                }
                Text(finding.detail)
                    .font(.system(size: 11)).foregroundStyle(Color.rbText3)
                    .lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                if let warning = finding.warning {
                    Text(warning).font(.system(size: 11)).foregroundStyle(Color.rbWarn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let keeps = finding.keeps {
                    (Text("Keeps ").foregroundStyle(Color.rbText3) + Text(keeps).foregroundStyle(Color.rbText2))
                        .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                }
                if let then = finding.then {
                    Text(then.hasPrefix("installer") ? then : "then \(then)")
                        .font(.system(size: 11, design: then.hasPrefix("installer") ? .default : .monospaced))
                        .foregroundStyle(Color.rbText3)
                }
            }
            Spacer(minLength: 4)
            Text(finding.sizeKnown ? Format.memory(finding.bytes) : "—")
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(finding.sizeKnown ? Color.primary : Color.rbText3)
                .help(finding.sizeKnown ? "" : "macOS doesn't say how much this takes")
                .padding(.top, 5)
            if finding.section == .largeFiles || finding.group == "Check these yourself" {
                Button { reveal() } label: { Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(IconButtonStyle())
                    .help("Show in Finder")
                    .accessibilityLabel("Show \(finding.name) in Finder")
            }
            if finding.addable {
                BasketChip(added: added, lock: finding.needsPassword) {
                    withAnimation(.snappy(duration: 0.15)) { mac.toggle(finding) }
                }
                .padding(.top, 1)
            }
        }
        .padding(.leading, Layout.rowInset)
        .padding(.trailing, 9)
        .padding(.vertical, 8)
        .background(added ? Color.rbLiveSoft.opacity(0.35) : Color.clear)
    }

    private func reveal() {
        let paths = finding.steps.compactMap { step -> String? in
            switch step {
            case .trash(let p), .delete(let p), .trashArchive(let p): return p
            default: return nil
            }
        }
        let urls = paths.map { URL(fileURLWithPath: $0) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}

/// System › how to turn on Full Disk Access, while it's off.
private struct SystemAccessCard: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        if !mac.fullDiskAccess {
            let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
            VStack(alignment: .leading, spacing: 9) {
                Text("What Runbar can't see yet").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.rbWarn)
                Text("macOS hides the Trash, Photos, Mail, Messages and every app's container until Runbar has Full Disk Access. Without it, those stay out of every number here.")
                    .font(.system(size: 11.5)).foregroundStyle(Color.rbText2).lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 5) {
                    step(1, "Open Privacy & Security › Full Disk Access")
                    step(2, "Turn on Runbar")
                    step(3, "Reopen Runbar. Your services keep running.")
                }
                HStack(spacing: 8) {
                    Button("Open Settings") {
                        if let url = URL(string: DiskAccess.settingsURL) { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(RBButtonStyle(prominent: true, warn: true))
                    Button("Reopen Runbar") { Self.relaunch() }.rbButton(theme)
                }
                .controlSize(.small)
            }
            .padding(12)
            .background(Color.rbWarnSoft, in: shape)
            .overlay(shape.strokeBorder(Color.rbWarnBorder))
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("\(n)").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Color.rbOnWarn)
                .frame(width: 16, height: 16).background(Color.rbWarnFill, in: Circle())
            Text(text).font(.system(size: 11.5))
        }
    }

    /// macOS gives a running app Full Disk Access only once it starts again.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        guard path.hasSuffix(".app") else { return }
        _ = try? Spawner.detached(["/bin/sh", "-c", "sleep 1; /usr/bin/open \(MacScanner.shellQuote(path))"])
        AppModel.shared.quit(stopServices: false)
    }
}

/// System › what macOS manages, measured with the password so the numbers add up. Never offered.
private struct LeftAloneCard: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        let sizes = mac.systemSizes
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Left alone").font(.system(size: 12.5, weight: .semibold))
                Text("macOS manages these").font(.system(size: 11)).foregroundStyle(Color.rbText3)
                Spacer(minLength: 4)
                if let sizes {
                    Text(Format.memory(sizes.values.reduce(0, +))).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.rbText2)
                }
            }
            .padding(.horizontal, Layout.rowInset)
            .frame(height: 34)
            ForEach(MacScanner.systemAreas, id: \.path) { area in
                Hairline()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(area.name).font(.system(size: 12.5, weight: .medium))
                        Text(area.note).font(.system(size: 11)).foregroundStyle(Color.rbText3).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(sizes?[area.path].map(Format.memory) ?? "—")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(sizes == nil ? Color.rbText3 : Color.rbText2)
                }
                .padding(.horizontal, Layout.rowInset)
                .padding(.vertical, 7)
            }
            if sizes == nil {
                Hairline()
                HStack(spacing: 8) {
                    Text("Only root can read their sizes.").font(.system(size: 11.5)).foregroundStyle(Color.rbText3)
                    Spacer(minLength: 4)
                    if mac.measuringSystem {
                        ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 20, height: 20)
                    } else {
                        Button { mac.measureSystem() } label: { Label("Measure", systemImage: "lock.fill") }
                            .rbButton(theme).controlSize(.small)
                    }
                }
                .padding(.horizontal, Layout.rowInset)
                .padding(.vertical, 8)
            }
        }
        .rbCard(theme)
    }
}

// MARK: - Basket

private struct BasketScreen: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "basket.fill")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.rbLive)
                    .frame(width: 36, height: 36)
                    .background(Color.rbLiveSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Basket").font(.system(size: 19, weight: .semibold)).tracking(-0.2)
                    Text(mac.basket.isEmpty ? "Nothing in it yet" : "\(BasketText.count(mac.basket.count)) · \(Format.memory(mac.basketBytes))")
                        .font(.system(size: 12)).foregroundStyle(Color.rbText2)
                }
            }
            if let last = mac.lastOut {
                HStack(spacing: 8) {
                    Text("Took out \(last.item.name)").font(.system(size: 12)).foregroundStyle(Color.rbText2).lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Put back") { withAnimation(.snappy(duration: 0.2)) { mac.putBack() } }
                        .buttonStyle(TextButtonStyle(accent: true, size: 12))
                }
                .padding(.leading, 12).padding(.trailing, 4)
                .frame(height: 34)
                .rbCard(theme, radius: 10)
            }
            if mac.basket.isEmpty {
                VStack(spacing: 6) {
                    Text("The basket is empty").font(.system(size: 13, weight: .semibold))
                    Text("Add things from any list on This Mac, or folders from Projects. Nothing is deleted until you clear the basket.")
                        .font(.system(size: 12)).foregroundStyle(Color.rbText2).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 26).padding(.horizontal, 12)
                .rbCard(theme)
            } else {
                BasketSummary()
                BasketChecklist()
                StepsSwitch()
                ForEach(Afterwards.allCases, id: \.self) { after in
                    let rows = mac.basket.filter { $0.after == after }
                    if !rows.isEmpty { BasketGroup(after: after, items: rows) }
                }
            }
        }
    }
}

private struct BasketSummary: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        let free = mac.space?.free ?? 0
        VStack(spacing: 7) {
            line("Frees now", Format.memory(mac.freesNow), strong: true)
            if mac.toTrash > 0 { line("and when you empty the Trash", "+ \(Format.memory(mac.toTrash))") }
            if free > 0 {
                Hairline().padding(.vertical, 2)
                HStack {
                    Text("Free space after").font(.system(size: 12)).foregroundStyle(Color.rbText2)
                    Spacer()
                    (Text(DiskText.roundedSize(free)).foregroundStyle(Color.rbText2) + Text("  →  ").foregroundStyle(Color.rbText3)
                        + Text(DiskText.roundedSize(free + mac.freesNow)).foregroundStyle(Color.rbLive).fontWeight(.semibold))
                        .font(.system(size: 12.5, design: .monospaced))
                }
            }
        }
        .padding(12)
        .rbCard(theme)
    }

    private func line(_ label: String, _ value: String, strong: Bool = false) -> some View {
        HStack {
            Text(label).font(.system(size: 12, weight: strong ? .semibold : .regular)).foregroundStyle(strong ? Color.primary : Color.rbText2)
            Spacer()
            Text(value).font(.system(size: strong ? 15 : 12.5, weight: strong ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(strong ? Color.rbLive : Color.rbText2)
        }
    }
}

/// What clearing will do before it deletes anything: apps that quit, services that stop, the password, the Trash.
private struct BasketChecklist: View {
    @Environment(\.theme) private var theme

    private struct Line: Identifiable {
        var id: String
        var icon: String
        var title: String
        var note: String
        var warn = false
    }

    var body: some View {
        let lines = self.lines
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Before it starts").font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, Layout.rowInset).frame(height: 32)
                ForEach(lines) { line in
                    Hairline()
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: line.icon)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(line.warn ? Color.rbWarn : Color.rbText2)
                            .frame(width: 18).padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.title).font(.system(size: 12, weight: .medium))
                            Text(line.note).font(.system(size: 11)).foregroundStyle(Color.rbText3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, Layout.rowInset)
                    .padding(.vertical, 8)
                }
            }
            .rbCard(theme)
        }
    }

    private var lines: [Line] {
        let mac = MacDiskModel.shared
        let basket = mac.basket
        var out: [Line] = []
        let quit = mac.appsToQuit.map(\.name)
        if !quit.isEmpty {
            out.append(Line(id: "quit", icon: "xmark.app", title: "Asks \(MacScanner.list(quit)) to quit",
                            note: "\(quit.count == 1 ? "it's" : "they're") open, and \(quit.count == 1 ? "its" : "their") files are in the basket · Runbar opens \(quit.count == 1 ? "it" : "them") again after"))
        }
        let colima = basket.contains { item in
            if case .mac(let f) = item { return f.steps.contains { if case .run(let c) = $0 { return c.hasPrefix("colima delete") } else { return false } } }
            return false
        }
        if colima {
            out.append(Line(id: "colima", icon: "stop.circle", title: "Deletes Colima's VM",
                            note: (mac.probe.values["colimaRunning"] != nil ? "it's running: containers stop with it · " : "") + "its volumes go too", warn: true))
        }
        let services = Set(basket.compactMap { item -> [String]? in
            if case .project(let d) = item { return DiskModel.shared.servicesUsing(d).map(\.id) } else { return nil }
        }.flatMap { $0 }).sorted()
        if !services.isEmpty {
            out.append(Line(id: "services", icon: "stop.circle", title: "Stops \(DiskModel.list(services))",
                            note: "they run from folders in the basket · those that keep their dependencies start again after"))
        }
        let admin = basket.filter(\.needsPassword).count
        if admin > 0 {
            out.append(Line(id: "admin", icon: "lock", title: "Asks for your password once",
                            note: admin == 1 ? "for 1 item" : "for \(admin) items, not one by one"))
        }
        let trash = basket.reduce(0) { $0 + $1.trashCount }
        if trash > 0 {
            out.append(Line(id: "trash", icon: "trash", title: "Moves \(trash == 1 ? "1 item" : "\(trash) items") to the Trash",
                            note: "\(Format.memory(mac.toTrash)) stays used until you empty it, so you can still put things back"))
        }
        let empties = basket.contains { if case .mac(let f) = $0 { return f.steps.contains(.emptyTrash) } else { return false } }
        if empties {
            out.append(Line(id: "empty", icon: "exclamationmark.triangle", title: "Empties the Trash", note: "for good: what's in it can't be put back", warn: true))
        }
        let reinstall = basket.filter(\.reinstalls).count
        if reinstall > 0 {
            out.append(Line(id: "reinstall", icon: "arrow.down.circle",
                            title: reinstall == 1 ? "1 project needs an install after" : "\(reinstall) projects need an install after",
                            note: "Runbar offers to run the installs when it's done"))
        }
        if basket.contains(where: { !$0.sizeKnown }) {
            out.append(Line(id: "unknown", icon: "questionmark.circle", title: "Some sizes aren't known",
                            note: "macOS doesn't say how much snapshots hold, so they're not in the totals"))
        }
        return out
    }
}

private struct StepsSwitch: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        @Bindable var bindable = mac
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Show each step").font(.system(size: 12.5, weight: .medium))
                Text("a dry run: what Runbar will run, and nothing changes").font(.system(size: 11)).foregroundStyle(Color.rbText3)
            }
            Spacer(minLength: 4)
            Toggle("Show each step", isOn: $bindable.showSteps).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .padding(.horizontal, Layout.rowInset)
        .padding(.vertical, 9)
        .rbCard(theme)
    }
}

private struct BasketGroup: View {
    let after: Afterwards
    let items: [BasketItem]
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                AfterDot(after: after, size: 7)
                Text(after.title).font(.system(size: 12.5, weight: .semibold))
                Text(after == .password ? "asked once" : (after == .yourCall ? "goes to the Trash" : after.note))
                    .font(.system(size: 11)).foregroundStyle(Color.rbText3)
                Spacer(minLength: 4)
                Text(Format.memory(items.reduce(0) { $0 + $1.bytes })).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.rbText2)
            }
            .padding(.horizontal, Layout.rowInset)
            .frame(height: 34)
            ForEach(items) { item in
                Hairline()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                            Text(item.detail).font(.system(size: 11)).foregroundStyle(Color.rbText3).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 4)
                        Text(item.sizeKnown ? Format.memory(item.bytes) : "—")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced)).padding(.top, 1)
                        Button { withAnimation(.snappy(duration: 0.18)) { mac.remove(item.id) } } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        }
                        .buttonStyle(IconButtonStyle())
                        .frame(width: 22, height: 22)
                        .help("Take it out of the basket")
                        .accessibilityLabel("Take \(item.name) out of the basket")
                    }
                    if mac.showSteps {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(item.plan.enumerated()), id: \.offset) { _, line in
                                Text(line).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color(white: 0.7))
                                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.rbLogBackground.opacity(0.7), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(.leading, Layout.rowInset)
                .padding(.trailing, 6)
                .padding(.vertical, 8)
            }
        }
        .rbCard(theme)
    }
}

// MARK: - Clearing

private struct BasketRunScreen: View {
    @Environment(\.theme) private var theme

    var body: some View {
        let mac = MacDiskModel.shared
        if let run = mac.run {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).scaleEffect(0.75).frame(width: 16, height: 16)
                    Text(phase(run)).font(.system(size: 12.5)).foregroundStyle(Color.rbText2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 2)
                VStack(spacing: 0) {
                    ForEach(Array(run.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Hairline() }
                        HStack(spacing: 10) {
                            state(run, item).frame(width: 16, height: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.system(size: 12.5, weight: run.current == item.id ? .semibold : .medium)).lineLimit(1)
                                if let reason = run.outcomes[item.id]?.reason {
                                    Text(reason).font(.system(size: 11)).foregroundStyle(Color.rbWarn).lineLimit(2)
                                }
                            }
                            Spacer(minLength: 4)
                            Text(item.sizeKnown ? Format.memory(item.bytes) : "—")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(run.outcomes[item.id]?.ok == true ? Color.rbLive : Color.rbText2)
                        }
                        .padding(.horizontal, Layout.rowInset)
                        .padding(.vertical, 8)
                    }
                }
                .rbCard(theme)
                Text("You can close the panel and keep working. Every step goes to \(Paths.abbreviate(MacDiskModel.logURL.path)).")
                    .font(.system(size: 11)).foregroundStyle(Color.rbText3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func phase(_ run: BasketRun) -> String {
        switch run.phase {
        case .quitting: return run.quitApps.isEmpty ? "Getting ready…" : "Waiting for \(MacScanner.list(run.quitApps)) to quit…"
        case .password: return "Waiting for your password, asked once for everything that needs it…"
        case .clearing:
            let done = run.outcomes.count
            return "Clearing \(done + 1 > run.items.count ? run.items.count : done + 1) of \(run.items.count)…"
        case .reopening: return "Opening again what quit…"
        case .measuring: return "Measuring the free space…"
        }
    }

    @ViewBuilder
    private func state(_ run: BasketRun, _ item: BasketItem) -> some View {
        if let outcome = run.outcomes[item.id] {
            switch outcome {
            case .cleared, .trashed: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.rbLive)
            case .skipped: Image(systemName: "minus").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.rbText3)
            case .failed: Image(systemName: "exclamationmark.triangle").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Color.rbWarn)
            }
        } else if run.current == item.id {
            ProgressView().controlSize(.small).scaleEffect(0.6)
        } else {
            Circle().strokeBorder(Color.rbRing, lineWidth: 1.5).frame(width: 9, height: 9)
        }
    }
}

// MARK: - Report

private struct BasketReportScreen: View {
    @Environment(\.theme) private var theme
    @ViewState private var confirmEmpty = false

    var body: some View {
        let mac = MacDiskModel.shared
        if let r = mac.report {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Basket cleared \(Calendar.current.isDateInToday(r.date) ? "today, " : "")\(Format.clock(r.date))")
                        .font(.system(size: 12)).foregroundStyle(Color.rbText2)
                    (Text(Format.memory(r.freedNow)).font(.system(size: 26, weight: .semibold)).foregroundStyle(Color.rbLive)
                        + Text("  back").font(.system(size: 15)).foregroundStyle(Color.rbText2))
                }
                if let before = r.freeBefore, let after = r.freeAfter {
                    HStack(spacing: 8) {
                        freeTile("Before", before, live: false)
                        Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.rbText3)
                        freeTile("Now", after, live: true)
                    }
                }
                leftForYou(r, mac)
                if !r.missed.isEmpty { missed(r, mac) }
                if !r.cleared.isEmpty || !r.trashed.isEmpty { cleared(r) }
                let back = r.cleared.compactMap { item in item.comesBack.map { (item.name, $0) } }
                if !back.isEmpty { comesBack(back) }
                if !r.reinstall.isEmpty { reinstall(r) }
            }
        }
    }

    private func freeTile(_ label: String, _ bytes: UInt64, live: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 11)).foregroundStyle(Color.rbText3)
            Text("\(DiskText.roundedSize(bytes)) free").font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(live ? Color.rbLive : Color.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .rbCard(theme, radius: 12)
    }

    private func leftForYou(_ r: BasketReport, _ mac: MacDiskModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Left for you").font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, Layout.rowInset).frame(height: 32)
            if r.inTrash > 0 && r.trashEmptied {
                Hairline()
                HStack(spacing: 8) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.rbLive)
                    Text("Trash emptied").font(.system(size: 12.5, weight: .medium))
                    Spacer()
                }
                .padding(.horizontal, Layout.rowInset).padding(.vertical, 9)
            } else if r.inTrash > 0 {
                Hairline()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Empty the Trash").font(.system(size: 12.5, weight: .medium))
                            Text(MacScanner.list(r.trashed.map(\.name))).font(.system(size: 11)).foregroundStyle(Color.rbText3).lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        if !confirmEmpty {
                            Button("Empty · \(Format.memory(r.inTrash))") { confirmEmpty = true }.rbButton(theme).controlSize(.small)
                        }
                    }
                    if confirmEmpty {
                        Text("Everything in the Trash goes for good, not only what the basket put there.")
                            .font(.system(size: 11.5)).foregroundStyle(Color.rbWarn).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("Empty the Trash") { confirmEmpty = false; mac.emptyTrash() }
                                .buttonStyle(RBButtonStyle(prominent: true, warn: true))
                            Button("Cancel") { confirmEmpty = false }.rbButton(theme)
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, Layout.rowInset).padding(.vertical, 8)
            }
            Hairline()
            VStack(alignment: .leading, spacing: 2) {
                Text("Restart when it suits you").font(.system(size: 12.5, weight: .medium))
                Text("frees swap and temporary files that macOS holds until then").font(.system(size: 11)).foregroundStyle(Color.rbText3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Layout.rowInset).padding(.vertical, 8)
        }
        .rbCard(theme)
    }

    private func missed(_ r: BasketReport, _ mac: MacDiskModel) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Not cleared").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.rbWarn)
                Spacer()
                Button("Back in the basket") { mac.retryMissed() }.buttonStyle(TextButtonStyle(accent: true, size: 11.5))
            }
            .padding(.leading, Layout.rowInset).padding(.trailing, 4).frame(height: 34)
            ForEach(r.missed) { item in
                Rectangle().fill(Color.rbWarnBorder).frame(height: 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.system(size: 12.5, weight: .medium))
                    Text(r.outcomes[item.id]?.reason ?? "skipped").font(.system(size: 11)).foregroundStyle(Color.rbWarn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Layout.rowInset).padding(.vertical, 8)
            }
            Rectangle().fill(Color.rbWarnBorder).frame(height: 1)
            Button("Open the log") { NSWorkspace.shared.open(MacDiskModel.logURL) }
                .buttonStyle(TextButtonStyle(size: 11.5)).padding(.horizontal, 4).padding(.vertical, 4)
        }
        .background(Color.rbWarnSoft, in: shape)
        .overlay(shape.strokeBorder(Color.rbWarnBorder))
    }

    private func cleared(_ r: BasketReport) -> some View {
        let all = r.cleared + r.trashed
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Cleared").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text(Format.memory(all.reduce(0) { $0 + $1.bytes })).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.rbText2)
            }
            .padding(.horizontal, Layout.rowInset).frame(height: 32)
            ForEach(all) { item in
                Hairline()
                HStack(spacing: 10) {
                    AfterDot(after: item.after, size: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                        Text(r.outcomes[item.id] == .trashed ? "in the Trash" : item.detail)
                            .font(.system(size: 11)).foregroundStyle(Color.rbText3).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(item.sizeKnown ? Format.memory(item.bytes) : "—").font(.system(size: 11.5, weight: .medium, design: .monospaced))
                }
                .padding(.horizontal, Layout.rowInset).padding(.vertical, 7)
            }
        }
        .rbCard(theme)
    }

    private func comesBack(_ list: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Comes back").font(.system(size: 12.5, weight: .semibold))
                Text("what downloads or builds again, and when").font(.system(size: 11)).foregroundStyle(Color.rbText3)
            }
            .padding(.horizontal, Layout.rowInset).frame(height: 32)
            ForEach(Array(list.enumerated()), id: \.offset) { _, entry in
                Hairline()
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.0).font(.system(size: 12.5, weight: .medium))
                    Text(entry.1).font(.system(size: 11)).foregroundStyle(Color.rbText3).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Layout.rowInset).padding(.vertical, 7)
            }
        }
        .rbCard(theme)
    }

    private func reinstall(_ r: BasketReport) -> some View {
        let disk = DiskModel.shared
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Reinstall dependencies").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if r.reinstall.count > 1 {
                    Button("Reinstall all \(r.reinstall.count)") {
                        for item in r.reinstall { disk.perform(.reinstall, on: item) }
                    }
                    .rbButton(theme).controlSize(.small)
                }
            }
            .padding(.leading, Layout.rowInset).padding(.trailing, 9).frame(height: 38)
            ForEach(r.reinstall) { item in
                Hairline()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        (Text(DiskModel.place(of: item)).fontWeight(.medium) + Text(" · \(item.name)").foregroundStyle(Color.rbText3))
                            .font(.system(size: 12.5))
                        Text("\(item.install ?? "") · \(item.installSource ?? "")")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.rbText3).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if disk.jobs[item.id] != nil {
                        ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 20, height: 20)
                    } else {
                        Button("Reinstall") { disk.perform(.reinstall, on: item) }.rbButton(theme).controlSize(.small)
                    }
                }
                .padding(.leading, Layout.rowInset).padding(.trailing, 9).padding(.vertical, 7)
            }
        }
        .rbCard(theme)
    }
}

// MARK: - Text

enum ScreenText {
    static func title(_ screen: MacScreen) -> String {
        switch screen {
        case .caches: return "Caches"
        case .vms: return "Docker and VMs"
        case .xcode: return "Xcode and simulators"
        case .models: return "AI models"
        case .largeFiles: return "Large files"
        case .leftovers: return "Leftovers"
        case .system: return "System"
        case .basket: return "Basket"
        case .running: return "Clearing"
        case .report: return "Report"
        }
    }

    static func subtitle(_ screen: MacScreen, _ all: [MacFinding]) -> String {
        let total = Format.memory(all.filter(\.addable).reduce(0) { $0 + $1.bytes })
        switch screen {
        case .caches: return "\(total) · each app or tool fills them again"
        case .vms: return "\(total) · they download or rebuild on next use"
        case .xcode: return "\(total) · Xcode downloads or rebuilds what it needs again"
        case .models:
            let stale = all.filter(\.picked).reduce(UInt64(0)) { $0 + $1.bytes }
            return "\(Format.memory(stale)) not used this month · \(total) in all"
        case .largeFiles: return "\(total) in files over 300 MB in your home folder · they go to the Trash"
        case .leftovers:
            let apps = all.filter { $0.group == "Removed apps" }.count
            return "\(total) from \(apps) \(apps == 1 ? "app" : "apps") that \(apps == 1 ? "is" : "are") no longer installed"
        case .system: return "What macOS keeps, and what Runbar can't see yet"
        default: return ""
        }
    }

    static func empty(_ screen: MacScreen) -> String {
        switch screen {
        case .caches: return "No caches worth clearing."
        case .vms: return "No Docker or VM disks found."
        case .xcode: return "No Xcode leftovers here."
        case .models: return "No downloaded models found."
        case .largeFiles: return "No files over 300 MB in your home folder."
        case .leftovers: return "Nothing left behind by removed apps."
        default: return "Nothing here."
        }
    }

    static func groupOrder(_ screen: MacScreen) -> [String] {
        switch screen {
        case .caches: return ["Dev tools", "Apps", "Logs"]
        case .xcode: return ["Simulators", "Rebuilds itself", "Your call"]
        case .models: return ["Ollama", "LM Studio", "Hugging Face cache", "Chrome", "Other"]
        case .leftovers: return ["Removed apps", "Check these yourself"]
        case .system: return ["Can go", "Your library"]
        case .vms: return ["Docker", "VMs"]
        default: return []
        }
    }

    static func groupNote(_ group: String, _ screen: MacScreen) -> String? {
        switch (screen, group) {
        case (.xcode, "Simulators"): return "removed with xcrun simctl"
        case (.xcode, "Your call"): return "goes to the Trash"
        case (.models, "Ollama"): return "layers other models share stay"
        case (.models, "Hugging Face cache"): return "your token stays"
        case (.leftovers, "Check these yourself"): return "no app to tie them to"
        case (.system, "Can go"): return "with your password"
        default: return nil
        }
    }

    static func footnote(_ screen: MacScreen) -> String? {
        switch screen {
        case .caches:
            return "Caches hold nothing of yours. Runbar uses a tool's own command when it has one (brew cleanup, pnpm store prune, uv cache clean) and asks an open app to quit before clearing its cache."
        case .xcode:
            return "Runtimes and simulators go with xcrun simctl, the way Xcode removes them. Deleting their folders by hand leaves Xcode listing simulators that no longer exist."
        case .models:
            return "Runbar looks where each tool keeps its models ($OLLAMA_MODELS, $HF_HOME, LM Studio's folder) and never picks one read in the last 30 days."
        case .leftovers:
            return "Runbar matches the folders in Caches, Application Support, Preferences, Logs and LaunchAgents to the apps installed, by bundle ID. Folders of an installed app's maker count as matched. Apple's own are never listed."
        case .largeFiles:
            return "Your files are never picked for you. They go to the Trash, so you can put them back until you empty it."
        case .system:
            return "Deleting asks for your password once, for the whole basket. Measuring what macOS manages asks too, and only reads sizes."
        case .vms:
            return "Runbar uses each tool's own command (colima delete, docker system prune), so nothing is left half-removed."
        default: return nil
        }
    }
}

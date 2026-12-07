import AppKit
import RunbarCore
import SwiftUI

enum StatusFilter: Hashable { case all, running }

/// What the panel lists below the tabs: services, the worktrees agents left, or what can go on disk.
enum PanelTab: Hashable { case services, worktrees, disk }

/// The project order's names, in the menus.
enum ProjectOrderText {
    static func title(_ order: ProjectOrder) -> String {
        switch order {
        case .running: return "Running first"
        case .name: return "Name, A to Z"
        case .custom: return "Custom (drag to reorder)"
        }
    }

    static func short(_ order: ProjectOrder) -> String {
        switch order {
        case .running: return "Running"
        case .name: return "A–Z"
        case .custom: return "Custom"
        }
    }
}

struct PopoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @ViewState private var selected: String?
    var initialSelection: String?
    var initialTab: PanelTab?
    var initialQuery: String?
    /// Screenshots: the "ports in use outside Runbar" card open, or a port being moved into Runbar.
    var initialShowOthers = false
    var initialImport: Listener?
    /// Screenshots: the card of services found in the project folders open, the projects closed.
    var initialShowFound = false
    /// Screenshots: the panel at this height whatever it shows, so shots side by side are the same window.
    /// What doesn't fit is cut off at the bottom, like a list scrolled to the top.
    var fixedHeight: CGFloat?
    @ViewState private var tab: PanelTab = .services
    @ViewState private var query = ""
    /// Search is closed until ⌘K, the magnifier or typing opens it in place of the header.
    @ViewState private var searching = false
    @ViewState private var filter: StatusFilter = .all
    @ViewState private var expanded: Set<String> = []
    @ViewState private var expandedReady = false
    @ViewState private var showOthers = false
    @ViewState private var showFound = false
    /// The Disk tab's open projects, kept here for its Collapse all.
    @ViewState private var diskExpanded: Set<String> = []
    @ViewState private var diskOpened = false
    /// Project order, set each time the panel opens: a project that starts or stops doesn't move under the pointer.
    @ViewState private var order: [String] = []
    /// The project being dragged by its grip, and the card it's over.
    @ViewState private var dragging: String?
    @ViewState private var dropTarget: String?
    /// The port held outside Runbar being moved into it (its listener).
    @ViewState private var importing: Listener?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let theme = model.theme
        VStack(spacing: 0) {
            if let id = selected, let rt = model.runtimes[id] {
                ServiceDetailView(runtime: rt, open: { selected = $0 }) { selected = nil }
            } else if tab == .disk, let screen = MacDiskModel.shared.screen {
                MacScreenView(screen: screen)
            } else if let listener = importing, let job = model.launchdJobs[listener.pid] {
                LaunchdImportView(listener: listener, job: job) { opened in
                    importing = nil
                    if let opened { selected = opened }
                }
            } else {
                list(theme)
            }
        }
        .frame(width: Layout.width, height: fixedHeight, alignment: .top)
        .rbPanel(theme)
        .environment(\.theme, theme)
        .onAppear {
            prepareExpanded()
            settleOrder()
            listenToPanel()
            if selected == nil, let initialSelection { selected = initialSelection }
            if let initialTab { tab = initialTab }
            if let initialQuery {
                query = initialQuery
                searching = true
            }
            if initialShowOthers { showOthers = true }
            if initialShowFound {
                // Projects closed, so the card is in view.
                showFound = true
                expanded = []
            }
            if let initialImport { importing = initialImport }
        }
        .onChange(of: model.config.settings.projectOrder) { settleOrder() }
    }

    // MARK: - List

    private func list(_ t: Theme) -> some View {
        let alerts = model.alertingServices
        let awake = KeepAwake.shared
        return VStack(spacing: 0) {
            header(t)
                .padding(.horizontal, t.gutter)
                .padding(.top, 12)
            if awake.isOn {
                coffeeStrip(awake, t)
                    .padding(.horizontal, t.gutter)
                    .padding(.top, 10)
            }
            tabBar(t)
                .padding(.horizontal, t.gutter)
                .padding(.top, 10)
            // While searching, the matches matter more; the rows still show who has an alert.
            if tab == .services && !alerts.isEmpty && trimmedQuery.isEmpty {
                needsYou(alerts, t)
                    .padding(.horizontal, t.gutter)
                    .padding(.top, 12)
            }
            if let issue = model.configError {
                Banner(
                    text: "config.json has an error\(issue.line > 0 ? " at line \(issue.line), column \(issue.column)" : ""): \(issue.message). Runbar keeps using the last valid version.",
                    actionLabel: "Open in editor", action: { model.openConfigFile() },
                    secondaryLabel: "Copy error for your agent",
                    secondary: { Pasteboard.copy(AgentPrompt.fixError(issue)) }
                )
                .padding(.horizontal, t.gutter)
                .padding(.top, 10)
            }
            if tab == .services, let problem = model.hostsProblem {
                Banner(
                    text: "The .localhost addresses aren't answering: \(problem). Open uses localhost and the port meanwhile, and Runbar tries again every few seconds.",
                    actionLabel: "Try again", action: { model.syncHostProxy(retry: true) }
                )
                .padding(.horizontal, t.gutter)
                .padding(.top, 10)
            }
            if tab == .services && model.groups.isEmpty {
                emptyState(t)
                    .padding(.horizontal, t.gutter)
                    .padding(.top, 12)
                    .padding(.bottom, t.gutter)
            } else {
                // Disk's volume card and scope switch scroll with its list.
                if tab != .disk {
                    Group {
                        if tab == .services { listHeader(t) } else { WorktreesHeader() }
                    }
                    .padding(.horizontal, t.gutter)
                    .padding(.top, 12)
                    .padding(.bottom, 8)
                }
                AdaptiveScroll(maxHeight: listMaxHeight(alerts: tab == .services && trimmedQuery.isEmpty ? alerts.count : 0), holdHeight: isFiltering) {
                    VStack(alignment: .leading, spacing: tab == .services ? 6 : 8) {
                        switch tab {
                        case .services:
                            groupsList(t)
                            if !isFiltering && !model.suggestions.isEmpty { foundSection(model.suggestions, t) }
                            if !model.otherListeners.isEmpty { othersSection(t) }
                        case .worktrees:
                            WorktreesList(query: query)
                        case .disk:
                            diskTop(t)
                            if MacDiskModel.shared.scope == .mac {
                                MacOverview(query: query)
                            } else {
                                DiskPanel(query: query, expanded: $diskExpanded, opened: $diskOpened)
                            }
                        }
                    }
                    .padding(.horizontal, t.gutter)
                    .padding(.top, tab == .disk ? 10 : 0)
                    .padding(.bottom, showsBasketBar || showsWorktreesBar ? 10 : t.gutter)
                }
                if showsBasketBar {
                    BasketBar()
                        .padding(.horizontal, t.gutter)
                        .padding(.bottom, t.gutter)
                } else if showsWorktreesBar {
                    WorktreesBar()
                        .padding(.horizontal, t.gutter)
                        .padding(.bottom, t.gutter)
                }
            }
        }
    }

    /// The panel stays within a laptop's height: what sits above the list takes space from it.
    private func listMaxHeight(alerts: Int) -> CGFloat {
        if let fixedHeight { return fixedHeight }
        var height: CGFloat = 500
        if KeepAwake.shared.isOn { height -= 42 }
        if showsBasketBar { height -= 58 }
        if showsWorktreesBar { height -= 76 }
        if alerts > 0 { height -= 40 + 51 * CGFloat(alerts) }
        if model.configError != nil { height -= 106 }
        if model.hostsProblem != nil { height -= 96 }
        return max(height, 160)
    }

    private var showsBasketBar: Bool {
        let mac = MacDiskModel.shared
        return tab == .disk && (!mac.basket.isEmpty || mac.run != nil)
    }

    private var showsWorktreesBar: Bool {
        tab == .worktrees && WorktreesModel.shared.canRemoveAny && trimmedQuery.isEmpty
    }

    // MARK: - Header

    private func header(_ t: Theme) -> some View {
        Group {
            if searching { searchField(t) } else { titleBar(t) }
        }
        .frame(height: 32)
        .background {
            // Shortcuts without visible buttons.
            Group {
                Button("Search") { openSearch() }
                    .keyboardShortcut("k", modifiers: .command)
                Button("Refresh") { model.refresh() }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Services") { show(.services) }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Worktrees") { show(.worktrees) }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Disk") { show(.disk) }
                    .keyboardShortcut("3", modifiers: .command)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private func titleBar(_ t: Theme) -> some View {
        let awake = KeepAwake.shared
        return HStack(alignment: .center, spacing: 10) {
            AppLogo()
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                // While it's on, the strip below the header is the state and the off switch.
                if !awake.isOn { coffeeButton(awake) }
                Button { openSearch() } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(IconButtonStyle())
                    .help("Search (⌘K, or just start typing)")
                    .accessibilityLabel("Search")
                Menu {
                    Button("Ask an agent…") { openAgentWindow() }
                    Button("Edit config.json") { model.openConfigFile() }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.button)
                .buttonStyle(IconButtonStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add service")
                .accessibilityLabel("Add service")
                moreMenu
            }
            .padding(.trailing, -4)
        }
    }

    /// Search in place of the header. Return opens the first match, Esc gives the header back.
    private func searchField(_ t: Theme) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let matches = tab == .services && !trimmedQuery.isEmpty ? matchCount : nil
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.rbText2)
            TextField(searchPrompt, text: $query, prompt: Text(searchPrompt).foregroundStyle(Color.rbText3))
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .focused($searchFocused)
                .onSubmit(openFirstMatch)
                .onExitCommand(perform: closeSearch)
                .onAppear(perform: focusSearch)
            if let matches {
                Text(matches == 1 ? "1 match" : "\(matches) matches")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(Color.rbText3)
                    .lineLimit(1)
                    .fixedSize()
            }
            Button(action: closeSearch) {
                Text("esc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.rbText2)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(Color.rbControl, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close search (Esc)")
            .accessibilityLabel("Close search")
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 32)
        .background(Color.rbSearchField, in: shape)
        .overlay(shape.strokeBorder(searchFocused ? Color.rbLiveFill.opacity(0.55) : Color.rbCardBorder, lineWidth: 1))
    }

    private var searchPrompt: String {
        switch tab {
        case .services: return "Search services, proxies or ports"
        case .worktrees: return "Filter by repository, branch or agent"
        case .disk: return MacDiskModel.shared.scope == .mac ? "Find caches, apps, models or files" : "Filter projects or folders"
        }
    }

    private func openSearch() {
        if !searching { searching = true }
        focusSearch()
    }

    /// Focusing a field selects its text; the cursor goes to the end so typing carries on.
    private func focusSearch() {
        DispatchQueue.main.async {
            searchFocused = true
            DispatchQueue.main.async {
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
            }
        }
    }

    private func closeSearch() {
        query = ""
        searching = false
        searchFocused = false
    }

    private func openFirstMatch() {
        guard tab == .services, !trimmedQuery.isEmpty,
              let first = orderedGroups().flatMap(\.runtimes).first(where: visible) else { return }
        selected = first.id
    }

    /// Esc, typing and opening reach the view through the panel.
    private func listenToPanel() {
        let events = PanelEvents.shared
        events.escape = {
            guard searching, selected == nil, importing == nil else { return false }
            closeSearch()
            return true
        }
        events.typed = { text in
            guard selected == nil, importing == nil, tab != .disk || MacDiskModel.shared.screen == nil else { return false }
            query += text
            openSearch()
            return true
        }
        events.opened = {
            if searching { closeSearch() }
            settleOrder()
            dragging = nil
            dropTarget = nil
            model.findServices(maxAge: 30)
            WorktreesModel.shared.scanIfStale()
            if tab == .disk {
                MacDiskModel.shared.refreshSpace()
                if MacDiskModel.shared.scope == .mac { MacDiskModel.shared.checkAccess() }
            }
        }
        events.openAgent = { openAgentWindow() }
    }

    // MARK: - Menus and coffee mode

    private func stopAllHelp(running: Int, proxies: Int) -> String {
        var parts: [String] = []
        if running > 0 { parts.append(running == 1 ? "the running service" : "the \(running) running services") }
        if proxies > 0 { parts.append(proxies == 1 ? "close the open proxy" : "close the \(proxies) open proxies") }
        return "Stop " + parts.joined(separator: " and ")
    }

    /// Coffee mode keeps the Mac from sleeping while you're away and agents keep working (see `KeepAwake`).
    private func coffeeButton(_ awake: KeepAwake) -> some View {
        Button { awake.toggle() } label: { Image(systemName: "cup.and.saucer") }
            .buttonStyle(IconButtonStyle())
            .help(coffeeHelp(awake))
            .accessibilityLabel("Coffee mode")
            .accessibilityValue("Off")
            .accessibilityAddTraits(.isToggle)
    }

    /// While coffee mode is on: what it covers and the way to turn it off.
    private func coffeeStrip(_ awake: KeepAwake, _ t: Theme) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        // The lid's state only when there is a lid.
        let lid: String
        switch awake.lid {
        case .none: lid = ""
        case .asking: lid = LidSleep.grantInstalled ? " · covering the lid…" : " · waiting for password"
        case .covered: lid = " · lid closed too"
        case .uncovered: lid = " · closing the lid still sleeps"
        }
        // The screen toggle drops its label when the lid's state needs the room (a warning shouldn't be cut).
        return ViewThatFits(in: .horizontal) {
            coffeeRow(awake, lid: lid, labeled: true)
            coffeeRow(awake, lid: lid, labeled: false)
        }
        .foregroundStyle(Color.rbLive)
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .frame(height: 32)
        .background(Color.rbLiveSoft, in: shape)
        .help(coffeeHelp(awake))
        .accessibilityElement(children: .contain)
    }

    private func coffeeRow(_ awake: KeepAwake, lid: String, labeled: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "cup.and.heat.waves.fill")
                .font(.system(size: 11.5, weight: .semibold))
            Text("\(Text("Coffee mode").fontWeight(.semibold))\(lid)")
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                Button { awake.toggleScreen() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.open.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                        if labeled { Text("No lock") }
                    }
                }
                .buttonStyle(StripToggleStyle(on: awake.screenOn))
                .help(awake.screenOn
                    ? "No lock: the screen stays on and unlocked, like while a video plays. Click to let it turn off and lock."
                    : "No lock is off: the screen turns off and locks as usual. Click to keep it on and unlocked, like while a video plays.")
                .accessibilityLabel("Keep the screen on and unlocked")
                .accessibilityValue(awake.screenOn ? "On" : "Off")
                .accessibilityAddTraits(.isToggle)
                Button("Turn off") { awake.toggle() }
                    .buttonStyle(TextButtonStyle(accent: true, size: 11.5))
                    .accessibilityLabel("Turn coffee mode off")
            }
        }
    }

    private func coffeeHelp(_ awake: KeepAwake) -> String {
        guard let since = awake.since else {
            let screen = awake.screenOn ? "The screen stays on and unlocked too." : "The display still turns off and locks."
            let what = LidSleep.hasLid
                ? "Coffee mode: keep the Mac awake while you're away, lid closed too. \(screen)"
                : "Coffee mode: keep the Mac awake while you're away. \(screen)"
            return awake.stopReason.map { "Turned itself off: \($0). \(what)" } ?? what
        }
        let base = "Keeping the Mac awake since \(Format.clock(since))"
        let state: String
        switch awake.lid {
        case .none:
            state = "\(base)."
        case .asking:
            state = LidSleep.grantInstalled ? "\(base). Turning lid-close sleep off…" : "\(base). Waiting for your password to cover closing the lid too."
        case .covered:
            state = "\(base), lid closed too. On battery it stops at \(KeepAwake.batteryFloor)%."
        case .uncovered:
            state = "\(base), but closing the lid will still put it to sleep. Turn it off and on to try again."
        }
        return awake.screenOn ? "\(state) The screen stays on and unlocked." : state
    }

    /// Everything that used to live in the footer: refresh, config, look, folders and quit. A right click on
    /// the menu bar icon shows the same options (`StatusBarController.optionsMenu`).
    private var moreMenu: some View {
        Menu {
            Button("Refresh") { model.refresh() }
                .keyboardShortcut("r", modifiers: .command)
            if model.runningCount + model.openProxyCount > 0 {
                Button(stopAllHelp(running: model.runningCount, proxies: model.openProxyCount)) { model.stopAllServices() }
            }
            Divider()
            Button("Open config.json") { model.openConfigFile() }
            Button("Set up with an agent…") { openAgentWindow() }
            Divider()
            Picker("Look", selection: Binding(get: { model.config.settings.look }, set: { model.setLook($0) })) {
                Text("Automatic").tag(LookSetting.auto)
                Text("Solid").tag(LookSetting.solid)
                Text("Liquid Glass").tag(LookSetting.glass)
            }
            .disabled(model.configError != nil)
            Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            Toggle("Show in Dock", isOn: Binding(get: { model.showInDock }, set: { model.setShowInDock($0) }))
            if model.ignoredSuggestionCount > 0 {
                let n = model.ignoredSuggestionCount
                Button(n == 1 ? "Suggest the ignored service again" : "Suggest the \(n) ignored services again") { model.unignoreFound() }
            }
            Divider()
            Button("Install the runbar command") { _ = model.installCLI() }
            Button("Show config folder") { model.revealConfigDir() }
            Button("Open logs folder") { model.openLogsDir() }
            Divider()
            Button("Quit and keep services running") { model.quit(stopServices: false) }
            Button("Quit and stop services") { model.quit(stopServices: true) }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(IconButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More options")
        .accessibilityLabel("More options")
    }

    // MARK: - Tabs

    /// Services, Worktrees and Disk, each with the number that matters there.
    private func tabBar(_ t: Theme) -> some View {
        let running = model.runningCount
        let proxies = model.openProxyCount
        let wt = WorktreesModel.shared
        let leftovers = wt.leftovers.count
        let disk = DiskModel.shared
        let mac = MacDiskModel.shared
        let measured = disk.hasMeasured || mac.hasMeasured
        let diskSize = Format.memory(disk.total + mac.total).split(separator: " ").map(String.init)
        let shape = RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
        let worktreeNote: String? = !wt.hasScanned ? (wt.scanning ? "looking…" : nil)
            : leftovers > 0 ? "\(leftovers) \(leftovers == 1 ? "leftover" : "leftovers")"
            : wt.worktrees.isEmpty ? nil : "no leftovers"
        return HStack(spacing: 3) {
            tabButton(.services, label: "Services", value: "\(running)", unit: "of \(model.serviceCount) running",
                      live: running > 0,
                      help: running + proxies > 0
                          ? "\(Format.memory(model.totalMemory)) · \(Int(model.totalCPU.rounded()))% CPU\(proxies > 0 ? " · \(proxies) \(proxies == 1 ? "proxy" : "proxies") open" : "")"
                          : "Nothing running")
            tabButton(.worktrees, label: "Worktrees", value: wt.hasScanned ? "\(wt.worktrees.count)" : "—", unit: worktreeNote,
                      unitColor: leftovers > 0 ? .rbWarn : .rbText3,
                      help: wt.hasScanned ? "Git worktrees from coding agents · \(Format.memory(wt.totalBytes))" : "Git worktrees from coding agents")
            let little = disk.total + mac.total < DiskText.worthShowing
            tabButton(.disk, label: "Disk", value: measured ? (little ? "0" : diskSize.first ?? "—") : "—",
                      unit: measured ? (little ? "to clear" : diskSize.dropFirst().first.map { "\($0) to clear" }) : nil,
                      unitColor: disk.lowOnSpace ? .rbWarn : .rbText3,
                      help: disk.freeBytes.map { "\(DiskText.roundedSize($0)) free on this Mac" } ?? "What can be cleared on disk")
        }
        .padding(3)
        .background(Color.rbCardFill, in: shape)
        .overlay(shape.strokeBorder(Color.rbCardBorder))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Views")
    }

    private func tabButton(_ which: PanelTab, label: String, value: String, unit: String?, unitColor: Color = .rbText3,
                           live: Bool = false, help: String) -> some View {
        let on = tab == which
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button { show(which) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(on ? Color.rbText2 : Color.rbText3)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    // Centered on the digits: half a cap height (15 pt) above the baseline.
                    if live { StatusDot(dot: .running, size: 7, halo: false).alignmentGuide(.firstTextBaseline) { $0.height / 2 + 5.3 } }
                    Text(value)
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(on ? Color.primary : Color.rbTextDim)
                        .lineLimit(1)
                        .fixedSize()
                    if let unit {
                        Text(unit)
                            .font(.system(size: 11.5))
                            .foregroundStyle(unitColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 7)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if on { shape.fill(Color.rbSegmentOn).shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }

    private func show(_ next: PanelTab) {
        guard tab != next else { return }
        closeSearch()
        tab = next
        switch next {
        case .services: break
        case .worktrees: WorktreesModel.shared.scanIfStale()
        case .disk:
            MacDiskModel.shared.refreshSpace()
            DiskModel.shared.scanIfStale()
            if MacDiskModel.shared.scope == .mac { MacDiskModel.shared.scanIfStale() }
        }
    }

    /// The disk's card, then Projects or This Mac (and, for projects, Collapse all).
    private func diskTop(_ t: Theme) -> some View {
        let disk = DiskModel.shared
        let onMac = MacDiskModel.shared.scope == .mac
        // A search opens every match, so there's nothing to fold then.
        let measured = disk.projects.filter { $0.total >= DiskText.worthShowing }.map(\.id)
        let anyOpen = measured.contains { diskExpanded.contains($0) }
        return VStack(spacing: 8) {
            if trimmedQuery.isEmpty { DiskVolumeCard() }
            HStack(spacing: 6) {
                DiskScopePicker()
                if !onMac && disk.hasMeasured && trimmedQuery.isEmpty && measured.count > 1 {
                    FoldAllButton(anyOpen: anyOpen) {
                        withAnimation(.snappy(duration: 0.2)) { diskExpanded = anyOpen ? [] : Set(measured) }
                    }
                    .padding(.trailing, -6)
                }
            }
        }
    }

    // MARK: - Needs you

    /// Services with an alert, each with what's wrong and the fix one click away.
    private func needsYou(_ alerts: [ServiceRuntime], _ t: Theme) -> some View {
        let shape = RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 11, weight: .semibold))
                Text("Needs you")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("\(alerts.count)")
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.rbText3)
            }
            .foregroundStyle(Color.rbWarn)
            .padding(.leading, 2)
            .frame(height: 22)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(alerts.enumerated()), id: \.element.id) { index, rt in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.rbWarnBorder)
                            .frame(height: 1)
                            .padding(.leading, 46)
                    }
                    NeedsYouRow(runtime: rt) { selected = rt.id }
                }
            }
            .background(Color.rbWarnSoft, in: shape)
            .overlay(shape.strokeBorder(Color.rbWarnBorder))
        }
    }

    // MARK: - Filter and list

    private func listHeader(_ t: Theme) -> some View {
        let live = model.runningCount + model.openProxyCount > 0
        return HStack(alignment: .center, spacing: 8) {
            SegmentedFilter(selection: $filter, counts: statusCounts()).fixedSize()
            if live {
                Text("\(Format.memory(model.totalMemory)) · \(Int(model.totalCPU.rounded()))%")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color.rbText3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .help("Memory and CPU of everything running")
            }
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                orderMenu
                // A search or filter opens every project with a match, so there's nothing to fold then.
                if !isFiltering && foldableCount > 1 {
                    FoldAllButton(anyOpen: anyCardOpen, toggle: toggleAllCards)
                }
            }
            .padding(.trailing, -6)
        }
    }

    /// Running first, by name, or custom: the order dragging a project sets.
    private var orderMenu: some View {
        let current = model.config.settings.projectOrder
        return Menu {
            Picker("Order projects", selection: Binding(get: { current }, set: { model.setProjectOrder($0) })) {
                ForEach(ProjectOrder.allCases, id: \.self) { order in
                    Text(ProjectOrderText.title(order)).tag(order)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 10, weight: .semibold))
                Text(ProjectOrderText.short(current))
            }
        }
        .menuStyle(.button)
        .buttonStyle(TextButtonStyle(size: 11.5))
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.configError != nil)
        .help("Order projects: \(ProjectOrderText.title(current).lowercased())")
        .accessibilityLabel("Order projects")
        .accessibilityValue(ProjectOrderText.title(current))
    }

    /// Cards the list opens and closes: the projects, services found in them and ports outside Runbar.
    private var foldableCount: Int {
        model.groups.count + (model.suggestions.isEmpty ? 0 : 1) + (model.otherListeners.isEmpty ? 0 : 1)
    }

    private var anyCardOpen: Bool {
        model.groups.contains { expanded.contains($0.id) }
            || (showFound && !model.suggestions.isEmpty)
            || (showOthers && !model.otherListeners.isEmpty)
    }

    /// With any card open, close them all; with none open, open them all.
    private func toggleAllCards() {
        let open = !anyCardOpen
        withAnimation(.snappy(duration: 0.2)) {
            expanded = open ? Set(model.groups.map(\.id)) : []
            showFound = open && !model.suggestions.isEmpty
            showOthers = open && !model.otherListeners.isEmpty
        }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces).lowercased() }

    private var isFiltering: Bool { filter != .all || !trimmedQuery.isEmpty }

    private func matchesQuery(_ rt: ServiceRuntime) -> Bool {
        let q = trimmedQuery
        guard !q.isEmpty else { return true }
        let ports = ([rt.config.port].compactMap { $0 } + rt.listening + (rt.external?.ports ?? [])).map(String.init).joined(separator: " ")
        let tool = rt.config.isProxy ? rt.config.proxyTool.label : ""
        let kind = ServiceKind.of(rt.config).label
        let hay = "\(rt.id) \(rt.config.command) \(rt.config.type.label) \(kind) \(tool) \(rt.config.projectName) \(ports) \(rt.config.host ?? "")".lowercased()
        return hay.contains(q)
    }

    private func matchesFilter(_ rt: ServiceRuntime) -> Bool {
        switch filter {
        case .all: return true
        case .running: return rt.isRunningAnywhere
        }
    }

    private func visible(_ rt: ServiceRuntime) -> Bool { matchesQuery(rt) && matchesFilter(rt) }

    /// How many rows each filter would show, within the search.
    private func statusCounts() -> [StatusFilter: Int] {
        let rows = model.groups.flatMap(\.runtimes).filter(matchesQuery)
        // Services, as the tab and the project headers count them: an open proxy shows under Running
        // without adding to it. All carries no number: the Services tab already says how many there are.
        let running = rows.filter { !$0.config.isProxy && $0.isRunningAnywhere }.count
        return [.running: running]
    }

    /// Services and ports outside Runbar that match the search.
    private var matchCount: Int {
        let q = trimmedQuery
        let others = model.otherListeners.filter { "\($0.port) \($0.name)".lowercased().contains(q) }.count
        return model.groups.flatMap(\.runtimes).filter(matchesQuery).count + others
    }

    /// Projects in the order picked: running first (as it was when the panel opened, so a project that starts
    /// or stops doesn't move under the pointer), by name, or config.json's. Projects added since the panel
    /// opened go after, in config.json's order; services no longer in it stay last.
    private func orderedGroups() -> [ServiceGroup] {
        let groups = model.groups
        switch model.config.settings.projectOrder {
        case .custom:
            return groups
        case .name:
            let named = groups.filter { !$0.isOrphanGroup }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return named + groups.filter(\.isOrphanGroup)
        case .running:
            guard !order.isEmpty else { return groups }
            let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            return groups.enumerated()
                .sorted { a, b in
                    let ra = rank[a.element.id] ?? Int.max, rb = rank[b.element.id] ?? Int.max
                    return ra != rb ? ra < rb : a.offset < b.offset
                }
                .map(\.element)
        }
    }

    private func settleOrder() {
        let groups = model.groups.filter { !$0.isOrphanGroup }
        let active = groups.filter { $0.runtimes.contains(where: \.isRunningAnywhere) }
        let rest = groups.filter { !$0.runtimes.contains(where: \.isRunningAnywhere) }
        // Services no longer in config.json stay last.
        order = (active + rest).map(\.id) + [AppModel.orphanGroupID]
    }

    /// Projects can be moved while the whole list shows and config.json can be written.
    private var canReorder: Bool { !isFiltering && model.configError == nil }

    /// Puts `id` where `target` is, as shown now, and keeps that order in config.json.
    private func move(_ id: String, to target: String) {
        var ids = orderedGroups().filter { !$0.isOrphanGroup }.map(\.id)
        guard id != target, let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) else { return }
        ids.remove(at: from)
        ids.insert(id, at: to)
        withAnimation(.snappy(duration: 0.2)) { model.moveProjects(to: ids) }
    }

    /// One step up or down, from the card's menu or VoiceOver.
    private func move(_ id: String, by step: Int) {
        let ids = orderedGroups().filter { !$0.isOrphanGroup }.map(\.id)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + step) else { return }
        move(id, to: ids[index + step])
    }

    @ViewBuilder
    private func groupsList(_ t: Theme) -> some View {
        let groups = orderedGroups()
        let movable = groups.filter { !$0.isOrphanGroup }.map(\.id)
        ForEach(groups) { group in
            let rows = group.runtimes.filter(visible)
            if !(isFiltering && rows.isEmpty) {
                let index = movable.firstIndex(of: group.id)
                let mark: DropMark? = dropTarget == group.id && dragging != nil && dragging != group.id
                    ? ((movable.firstIndex(of: dragging!) ?? 0) < (index ?? 0) ? .below : .above) : nil
                GroupSection(
                    group: group,
                    rows: rows,
                    isExpanded: isFiltering || expanded.contains(group.id),
                    movable: canReorder && index != nil,
                    canMoveUp: (index ?? 0) > 0,
                    canMoveDown: index.map { $0 < movable.count - 1 } ?? false,
                    drop: mark,
                    toggle: {
                        withAnimation(.snappy(duration: 0.2)) {
                            if expanded.contains(group.id) { expanded.remove(group.id) } else { expanded.insert(group.id) }
                        }
                    },
                    open: { selected = $0 },
                    startDrag: { dragging = group.id },
                    moveBy: { move(group.id, by: $0) }
                )
                .onDrop(of: [.text], delegate: ProjectDrop(target: group.id, enabled: canReorder && index != nil,
                                                           dragging: $dragging, over: $dropTarget) { move($0, to: group.id) })
            }
        }
        if isFiltering && !groups.contains(where: { $0.runtimes.contains(where: visible) }) {
            Text("No matching services.")
                .font(.system(size: 12.5))
                .foregroundStyle(Color.rbText2)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
        }
    }

    private func emptyState(_ t: Theme) -> some View {
        VStack(spacing: 8) {
            AppMark(size: 36)
                .padding(.bottom, 4)
            Text("No services configured")
                .font(.system(size: 13.5, weight: .semibold))
            Text("Ask an agent to set up config.json, or edit the file yourself.")
                .font(.system(size: 12))
                .lineSpacing(2)
                .foregroundStyle(Color.rbText2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
            HStack(spacing: 8) {
                Button("Set up with an agent…") { openAgentWindow() }.rbButton(t, prominent: true)
                Button("Open config.json") { model.openConfigFile() }.rbButton(t)
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity)
        .rbCard(t)
    }

    /// Development servers in the project folders that config.json doesn't run yet, each a click from being added.
    private func foundSection(_ items: [FoundService], _ t: Theme) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { showFound.toggle() }
            } label: {
                HStack(spacing: 8) {
                    DisclosureChevron(open: showFound)
                    Text(items.count == 1 ? "1 service found in your projects" : "\(items.count) services found in your projects")
                        .font(.system(size: 12))
                    Spacer()
                }
                .padding(.horizontal, Layout.rowInset)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Development servers in your project folders that config.json doesn't run yet")
            .accessibilityHint(showFound ? "Collapse" : "Expand")

            if showFound {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        FoundRow(item: item) {
                            withAnimation(.snappy(duration: 0.2)) { _ = expanded.insert(item.projectID) }
                        }
                    }
                }
                .padding(.leading, Layout.rowInset)
                .padding(.trailing, 7)
                .padding(.bottom, 6)
            }
        }
        .rbCard(t)
    }

    /// Ports held by processes that aren't Runbar services: the last card in the list.
    private func othersSection(_ t: Theme) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { showOthers.toggle() }
            } label: {
                HStack(spacing: 8) {
                    DisclosureChevron(open: showOthers)
                    let n = model.otherListeners.count
                    Text(n == 1 ? "1 port in use outside Runbar" : "\(n) ports in use outside Runbar")
                        .font(.system(size: 12))
                    Spacer()
                }
                .padding(.horizontal, Layout.rowInset)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(showOthers ? "Collapse" : "Expand")

            if showOthers {
                VStack(spacing: 0) {
                    ForEach(model.otherListeners) { l in
                        if let job = model.launchdJobs[l.pid] {
                            launchdRow(l, job, t)
                        } else {
                            HStack(spacing: 10) {
                                Pill(text: ":\(l.port)")
                                Text(l.name).font(.system(size: 12)).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(verbatim: "PID \(l.pid)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color.rbText2)
                                Button("Kill") { model.killOther(pid: l.pid) }
                                    .rbButton(t)
                                    .controlSize(.small)
                            }
                            .frame(height: 34)
                        }
                    }
                }
                .padding(.leading, Layout.rowInset)
                .padding(.trailing, 7)
                .padding(.bottom, 6)
            }
        }
        .rbCard(t)
    }

    /// A port held by a launchd job: Kill would only make launchd start it again, so the row says so and
    /// offers what does work.
    private func launchdRow(_ l: Listener, _ job: LaunchdJob, _ t: Theme) -> some View {
        HStack(spacing: 10) {
            Pill(text: ":\(l.port)")
            VStack(alignment: .leading, spacing: 2) {
                Text(l.name).font(.system(size: 12)).lineLimit(1)
                HStack(spacing: 4) {
                    Image(systemName: job.keepAlive ? "arrow.clockwise" : "gearshape")
                        .font(.system(size: 9, weight: .semibold))
                    Text(job.keepAlive ? "kept alive by launchd · \(job.label)" : "launchd job · \(job.label)")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.system(size: 11))
                .foregroundStyle(job.keepAlive ? Color.rbWarn : Color.rbText2)
            }
            .help("\(job.label)\(job.plistPath.map { "\n\(Paths.abbreviate($0))" } ?? "")")
            Spacer(minLength: 4)
            Menu {
                Button("Move into Runbar…") { importing = l }
                Button("Turn off (won't start at login)") { model.turnOff(job) }
                if let plist = job.plistPath {
                    Button("Show plist in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: plist)]) }
                }
                Divider()
                Button(job.keepAlive ? "Kill once (launchd starts it again)" : "Kill") { model.killOther(pid: l.pid) }
            } label: {
                HStack(spacing: 4) {
                    Text("Manage")
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold))
                }
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .rbButton(t)
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel("Manage \(l.name) on port \(l.port)")
        }
        .frame(minHeight: 44)
    }

    // MARK: - Helpers

    private func openAgentWindow() {
        openWindow(id: "agent")
        NSApp.activate()
    }

    private func prepareExpanded() {
        guard !expandedReady else { return }
        expandedReady = true
        let groups = model.groups
        if groups.count <= 3 {
            expanded = Set(groups.map(\.id))
        } else {
            expanded = Set(groups.filter { $0.runtimes.contains(where: \.isRunningAnywhere) || $0.isOrphanGroup }.map(\.id))
            if expanded.isEmpty, let first = groups.first { expanded.insert(first.id) }
        }
    }
}

// MARK: - Needs you

/// One alert: what runs, what's wrong in a line, the fix, and dismiss. The row opens the service.
private struct NeedsYouRow: View {
    @Environment(AppModel.self) private var model
    let runtime: ServiceRuntime
    let open: () -> Void

    var body: some View {
        let d = model.display(runtime)
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    ServiceIcon(config: runtime.config, dot: d.dot, size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(runtime.id)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Text(runtime.config.projectName)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.rbText3)
                                .lineLimit(1)
                        }
                        Text(d.alertLine)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color.rbTextDim)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(d.banner ?? d.alertLine)
            .accessibilityLabel("\(runtime.id), \(d.statusLabel): \(d.alertLine)")
            .accessibilityHint("Open details")

            if let fix = primary(d) {
                Button(fix.label, action: fix.action)
                    .buttonStyle(RBButtonStyle(prominent: true, warn: true))
                    .controlSize(.small)
                    .fixedSize()
                    .help(fix.help)
            }
            Button {
                withAnimation(.snappy(duration: 0.2)) { model.dismissAlert(runtime.id) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.rbText2)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(DismissText.help(runtime))
            .accessibilityLabel("Dismiss the alert for \(runtime.id)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(minHeight: 50)
    }

    /// The fix in a word or two; the tooltip says it in full.
    private func primary(_ d: ServiceDisplay) -> (label: String, help: String, action: () -> Void)? {
        if let fix = d.fix, let full = d.fixLabel {
            let label: String
            switch fix {
            case .stopService, .killProcess, .turnOffLaunchd:
                label = (runtime.expectedPort ?? runtime.config.port).map { "Free :\($0)" } ?? "Fix"
            case .signIn: label = "Sign in"
            case .takeOverExternal: label = "Take over"
            case .openNeeds: label = "Open needs"
            case .repair(let fix): label = fix.short
            }
            return (label, full, { model.perform(fix, for: runtime) })
        }
        if d.action == .retry {
            let help = d.isProxy ? "Try opening \(runtime.id) again" : "Try starting \(runtime.id) again"
            return ("Try again", help, { model.toggle(runtime.id) })
        }
        return ("Details", "Open \(runtime.id)", open)
    }
}

// MARK: - Project

/// Where a dragged project would land: a line over or under the card it's on.
enum DropMark { case above, below }

/// Drops a project dragged by its grip on another one: it takes that one's place.
private struct ProjectDrop: DropDelegate {
    let target: String
    let enabled: Bool
    @Binding var dragging: String?
    @Binding var over: String?
    let move: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool { enabled && dragging != nil }

    func dropEntered(info: DropInfo) { over = target }

    func dropExited(info: DropInfo) { if over == target { over = nil } }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    /// Moves the project the payload names (a stale `dragging` from a cancelled drag can't move anything).
    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        over = nil
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        let move = self.move
        let target = self.target
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let id = object as? String, id != target else { return }
            DispatchQueue.main.async { move(id) }
        }
        return true
    }
}

/// One card per project: a grip to drag it, its name and state, the button for all of it, and, open, the rows.
private struct GroupSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let group: ServiceGroup
    let rows: [ServiceRuntime]
    let isExpanded: Bool
    let movable: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let drop: DropMark?
    let toggle: () -> Void
    let open: (String) -> Void
    let startDrag: () -> Void
    let moveBy: (Int) -> Void
    @ViewState private var hover = false

    var body: some View {
        // Proxies open and close on their own: the header's count and Start all are about services.
        let counted = group.services.isEmpty ? group.runtimes : group.services
        let alive = counted.filter(\.isRunningAnywhere).count
        let trouble = counted.contains { [.warning, .error].contains(model.display($0).dot) }
        // Services first, then proxies; each proxy says so in its row.
        let ordered = rows.filter { !$0.config.isProxy } + rows.filter { $0.config.isProxy }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                grip
                Button(action: toggle) {
                    HStack(spacing: 7) {
                        DisclosureChevron(open: isExpanded)
                        Text(group.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(status(alive: alive, total: counted.count))
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(trouble ? Color.rbWarn : (alive > 0 ? Color.rbLive : Color.rbText3))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(group.name), \(alive) of \(counted.count) running")
                .accessibilityHint(isExpanded ? "Collapse" : "Expand")

                if !group.isOrphanGroup {
                    if alive > 0 {
                        Button("Stop all") { model.stopAll(group) }
                            .buttonStyle(RBButtonStyle())
                            .controlSize(.mini)
                            .help("Stop every service in \(group.name)")
                    } else {
                        Button { model.startAll(group) } label: { Image(systemName: "play.fill") }
                            .buttonStyle(QuietIconStyle())
                            .help("Start every service in \(group.name)")
                            .accessibilityLabel("Start all in \(group.name)")
                    }
                }
            }
            .padding(.leading, movable ? 2 : 10)
            .padding(.trailing, 6)
            .frame(height: 38)
            .contextMenu { menu(alive: alive, total: counted.count) }

            if isExpanded && !ordered.isEmpty {
                ForEach(ordered) { rt in
                    Hairline()
                    ServiceRow(runtime: rt) { open(rt.id) }
                }
            }
        }
        .rbCard(theme)
        .overlay(alignment: drop == .below ? .bottom : .top) {
            if drop != nil {
                Capsule().fill(Color.rbLiveFill).frame(height: 2).offset(y: drop == .below ? 4 : -4).padding(.horizontal, 6)
            }
        }
        .onHover { hover = $0 }
        .accessibilityActions {
            if movable && canMoveUp { Button("Move up") { moveBy(-1) } }
            if movable && canMoveDown { Button("Move down") { moveBy(1) } }
        }
    }

    /// Six dots to drag the card by. Dragging it sets a custom order.
    @ViewBuilder
    private var grip: some View {
        if movable {
            GripDots()
                .fill(Color.rbText3.opacity(hover ? 1 : 0.6))
                .frame(width: 6, height: 10)
                .frame(width: 14, height: 24)
                .contentShape(Rectangle())
                .onDrag {
                    startDrag()
                    return NSItemProvider(object: group.id as NSString)
                } preview: {
                    Text(group.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Color.rbPanelSolid, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.rbCardBorder))
                }
                .help("Drag to reorder")
                .accessibilityHidden(true)
        }
    }

    private func status(alive: Int, total: Int) -> String {
        if alive > 0 { return "\(alive) of \(total) running" }
        return total == 1 ? "stopped" : "\(total) stopped"
    }

    @ViewBuilder
    private func menu(alive: Int, total: Int) -> some View {
        if !group.isOrphanGroup {
            if alive < total { Button("Start all") { model.startAll(group) } }
            if alive > 0 { Button("Stop all") { model.stopAll(group) } }
        }
        if movable {
            Divider()
            Button("Move up") { moveBy(-1) }.disabled(!canMoveUp)
            Button("Move down") { moveBy(1) }.disabled(!canMoveDown)
        }
    }
}

/// Six dots in two columns: a handle to drag by.
private struct GripDots: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(rect.width / 4, rect.height / 6) * 0.55 * 2
        var path = Path()
        for column in 0..<2 {
            for row in 0..<3 {
                let x = rect.minX + (column == 0 ? rect.width * 0.2 : rect.width * 0.8)
                let y = rect.minY + rect.height * (0.1 + 0.4 * CGFloat(row))
                path.addEllipse(in: CGRect(x: x - r / 2, y: y - r / 2, width: r, height: r))
            }
        }
        return path
    }
}

/// A small icon button that stays quiet until hovered (a project's Start all).
private struct QuietIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietIconBody(configuration: configuration)
    }
}

private struct QuietIconBody: View {
    let configuration: ButtonStyleConfiguration
    @ViewState private var hover = false

    var body: some View {
        configuration.label
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(hover ? Color.primary : Color.rbText3)
            .frame(width: 26, height: 26)
            .background(configuration.isPressed ? Color.rbControlHover : (hover ? Color.rbControl : Color.clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
    }
}

// MARK: - Service row

/// One line: the state, what it runs, the name, memory (or connections), the port and the action. A second
/// line only when there's something to say that "Needs you" doesn't (waiting, a port in use).
private struct ServiceRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let runtime: ServiceRuntime
    let open: () -> Void
    @ViewState private var hover = false

    var body: some View {
        let d = model.display(runtime)
        let stopped = d.dot == .stopped
        let note = secondLine(d)
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(alignment: .center, spacing: 9) {
                    StatusDot(dot: d.dot)
                    ServiceIcon(config: runtime.config, dot: d.dot, showsDot: false)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(runtime.id)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(stopped ? Color.rbTextDim : Color.primary)
                                .lineLimit(1)
                            if d.isProxy { RowTag(text: "proxy", symbol: "arrow.left.arrow.right") }
                            if d.isExternal { RowTag(text: "outside Runbar") }
                        }
                        if let note {
                            Text(note)
                                .font(.system(size: 11))
                                .foregroundStyle(d.warn ? Color.rbWarn : Color.rbText2)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(d.subtitle)
            .accessibilityLabel("\(runtime.id), \(ServiceKind.of(runtime.config).label)\(d.isProxy ? " proxy" : ""), \(d.statusLabel): \(d.subtitle)")
            .accessibilityHint("Open details")

            metric(d)
                .frame(width: 54, alignment: .trailing)

            port(d)
                .frame(minWidth: 44, alignment: .trailing)

            Button { model.toggle(runtime.id) } label: {
                if d.stopping {
                    SpinnerArc(color: .rbText2, lineWidth: 1.5).frame(width: 9, height: 9)
                } else {
                    Image(systemName: d.actionSymbol)
                }
            }
            .buttonStyle(RowActionButtonStyle(tone: d.action == .retry ? .warn : .neutral, size: Layout.rowAction))
            .disabled(d.stopping)
            .help(actionHelp(d))
            .accessibilityLabel(actionHelp(d))
        }
        .animation(.easeOut(duration: 0.18), value: d.dot)
        .animation(.easeOut(duration: 0.18), value: d.stopping)
        .padding(.leading, Layout.rowInset)
        .padding(.trailing, 7)
        .frame(height: note == nil ? 40 : Layout.rowHeight)
        .background(hover ? Color.rbControl.opacity(0.6) : Color.clear)
        .onHover { hover = $0 }
        .contextMenu {
            if d.alert {
                Button("Dismiss alert") { model.dismissAlert(runtime.id) }
                    .help(DismissText.help(runtime))
                Divider()
            }
            if d.isProxy, let url = runtime.config.url(port: runtime.expectedPort) {
                Button("Copy \(url.scheme ?? "connection") URL") { Pasteboard.copy(url.absoluteString) }
            }
            if let address = runtime.config.hostURL {
                Button("Copy \(runtime.config.host ?? "address")") { Pasteboard.copy(address) }
            }
            Button("Open full log") { NSWorkspace.shared.open(runtime.logURL) }
        }
    }

    /// The port as text: green while something answers on it (a click opens it), amber where it isn't
    /// the one expected, grey when nothing listens.
    @ViewBuilder
    private func port(_ d: ServiceDisplay) -> some View {
        if let label = d.portLabel {
            let open = runtime.isRunningAnywhere && runtime.phase != .stopping
            let color: Color = d.warn ? .rbWarn : (open ? .rbLive : .rbText3)
            if !d.isProxy, let url = d.url, runtime.phase == .running || d.isExternal {
                Button { NSWorkspace.shared.open(url) } label: { PortText(text: label, color: color, link: true) }
                    .buttonStyle(.plain)
                    .help("Open \(url.absoluteString)")
            } else {
                PortText(text: label, color: color, link: false)
                    .help(d.isProxy ? (d.url.map { "\($0.absoluteString) · right-click to copy" } ?? "Local port") : "Local port")
            }
        } else {
            Color.clear.frame(width: 1, height: 1)
        }
    }

    /// Alerts say theirs in "Needs you"; this is for what's left: waiting, a port in use, a dismissed alert.
    private func secondLine(_ d: ServiceDisplay) -> String? {
        if runtime.phase == .waiting { return d.subtitle }
        if d.warn && !d.alert { return d.subtitle }
        return nil
    }

    /// Memory, a proxy's connections, or what a service in motion is doing.
    @ViewBuilder
    private func metric(_ d: ServiceDisplay) -> some View {
        if let busy = d.busyText {
            Text(busy)
                .font(.system(size: 11))
                .foregroundStyle(Color.rbText3)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        } else if d.isProxy, let connections = d.connections {
            Text("\(connections) conn")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(connections > 0 ? Color.rbText2 : Color.rbText3)
                .lineLimit(1)
                .help(connections == 1 ? "1 connection open through this proxy" : "\(connections) connections open through this proxy")
        } else if let memory = d.memory {
            Text(Format.memory(memory))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color.rbText2)
                .lineLimit(1)
                .help("\(Format.memory(memory)) · \(Format.cpu(d.cpu ?? 0)) CPU, the process and its children")
        } else {
            Color.clear.frame(height: 1)
        }
    }

    private func actionHelp(_ d: ServiceDisplay) -> String {
        if runtime.phase == .waiting { return "Don't start \(runtime.id)" }
        if d.stopping { return d.isProxy ? "Closing \(runtime.id)…" : "Stopping \(runtime.id)…" }
        switch d.action {
        case .start: return d.isProxy ? "Open \(runtime.id)" : "Start \(runtime.id)"
        case .stop: return d.isProxy ? "Close \(runtime.id)" : "Stop \(runtime.id)"
        case .retry: return d.isProxy ? "Try opening \(runtime.id) again" : "Try starting \(runtime.id) again"
        }
    }
}

// MARK: - Found in the project folders

/// A service found in a project's folder: what it is and where, its port, Add and ignore. The tooltip has the
/// command it would run.
private struct FoundRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let item: FoundService
    /// After it's in config.json: shows it in its project.
    let added: () -> Void
    @ViewState private var error: String?

    var body: some View {
        let warn = error != nil || item.note != nil
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                ServiceIcon(config: item.asService, dot: .stopped)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(error ?? subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(warn ? Color.rbWarn : Color.rbText2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .help(help)
            .accessibilityElement(children: .combine)
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.cwd)]) }
                Button("Copy command") { Pasteboard.copy(item.command) }
            }

            if let port = item.port { Pill(text: ":\(port)") }
            Button("Add") {
                error = model.add(item)
                if error == nil { added() }
            }
            .buttonStyle(RBButtonStyle(prominent: true))
            .controlSize(.small)
            .fixedSize()
            .disabled(model.configError != nil)
            .help("Add \(item.name) to \(item.projectName) in config.json")
            .accessibilityLabel("Add \(item.name)")
            Button {
                withAnimation(.snappy(duration: 0.2)) { model.ignore(item) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.rbText2)
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Ignore: don't suggest \(item.name) again")
            .accessibilityLabel("Ignore \(item.name)")
        }
        .frame(minHeight: 44)
    }

    /// "FastAPI · fundsys-analytics-get-data", or what's missing before it runs.
    private var subtitle: String {
        if let note = item.note { return "\(item.framework) · \(note)" }
        return "\(item.framework) · \(item.folder.isEmpty ? item.projectName : item.folder)"
    }

    private var help: String {
        [item.command, "in \(Paths.abbreviate(item.cwd))", "Found from \(item.source), in \(item.projectName)"].joined(separator: "\n")
    }
}

/// A port in a row: plain text, underlined on hover when a click opens it.
private struct PortText: View {
    let text: String
    let color: Color
    let link: Bool
    @ViewState private var hover = false

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(color)
            .underline(link && hover)
            .lineLimit(1)
            .fixedSize()
            .frame(height: 24)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
    }
}

/// A small label beside a service's name: "proxy", "outside Runbar".
private struct RowTag: View {
    let text: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 7.5, weight: .bold))
            }
            Text(text).font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(Color.rbText2)
        .padding(.horizontal, 5)
        .frame(height: 16)
        .background(Color.rbControl, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// What dismissing an alert does, in the words of its tooltip.
enum DismissText {
    @MainActor
    static func help(_ rt: ServiceRuntime) -> String {
        switch rt.phase {
        case .crashed, .failed: return "Dismiss: mark \(rt.id) as stopped"
        default: return "Dismiss until this changes"
        }
    }
}

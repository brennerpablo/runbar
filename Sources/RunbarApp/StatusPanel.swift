import AppKit
import Observation
import RunbarCore
import SwiftUI

/// The menu bar icon and the panel it opens.
///
/// The panel is ours, not MenuBarExtra's: the system window brought its own glass and, after
/// closing and reopening, came back without rounded corners and detached from the menu bar. Here the
/// view draws the shape and background, and the position is recomputed from the icon on every open.
@MainActor
final class StatusBarController: NSObject {
    static let shared = StatusBarController()

    private var item: NSStatusItem?
    let panel = PanelController()

    func install() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        self.item = item
        panel.statusButton = item.button
        observe()
    }

    /// Left click: the panel. Right click or control-click: the options menu.
    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true {
            showOptions()
        } else {
            panel.toggle()
        }
    }

    /// The panel's ⋯ menu, from the icon, without opening the panel.
    private func showOptions() {
        guard let item, let button = item.button else { return }
        panel.close()
        panel.forgetIconClick()
        item.menu = optionsMenu()
        // With a menu set, the click opens it, placed and highlighted like any menu bar item.
        button.performClick(nil)
        item.menu = nil
    }

    /// Keep in step with `PopoverView.moreMenu`.
    private func optionsMenu() -> NSMenu {
        let model = AppModel.shared
        let configOK = model.configError == nil
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, key: String = "", on: Bool? = nil, enabled: Bool = true) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.target = self
            if let on { entry.state = on ? .on : .off }
            entry.isEnabled = enabled
            menu.addItem(entry)
        }
        add("Refresh", #selector(refresh), key: "r")
        menu.addItem(.separator())
        add("Open config.json", #selector(openConfig))
        add("Set up with an agent…", #selector(setUpWithAgent))
        menu.addItem(.separator())
        let look = NSMenuItem(title: "Look", action: nil, keyEquivalent: "")
        let looks = NSMenu()
        for (title, value) in [("Automatic", LookSetting.auto), ("Solid", .solid), ("Liquid Glass", .glass)] {
            let entry = NSMenuItem(title: title, action: #selector(setLook(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = value.rawValue
            entry.state = model.config.settings.look == value ? .on : .off
            looks.addItem(entry)
        }
        look.submenu = looks
        look.isEnabled = configOK
        menu.addItem(look)
        add("Open at login", #selector(toggleOpenAtLogin), on: model.launchAtLogin)
        add("Show in Dock", #selector(toggleShowInDock), on: model.showInDock)
        let order = NSMenuItem(title: "Order projects", action: nil, keyEquivalent: "")
        let orders = NSMenu()
        for value in ProjectOrder.allCases {
            let entry = NSMenuItem(title: ProjectOrderText.title(value), action: #selector(setProjectOrder(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = value.rawValue
            entry.state = model.config.settings.projectOrder == value ? .on : .off
            orders.addItem(entry)
        }
        order.submenu = orders
        order.isEnabled = configOK
        menu.addItem(order)
        menu.addItem(.separator())
        add("Install the runbar command", #selector(installCLI))
        add("Show config folder", #selector(showConfigFolder))
        add("Open logs folder", #selector(openLogs))
        menu.addItem(.separator())
        add("Quit and keep services running", #selector(quitKeeping))
        add("Quit and stop services", #selector(quitStopping))
        return menu
    }

    @objc private func refresh() { AppModel.shared.refresh() }
    @objc private func openConfig() { AppModel.shared.openConfigFile() }
    @objc private func installCLI() { _ = AppModel.shared.installCLI() }
    @objc private func showConfigFolder() { AppModel.shared.revealConfigDir() }
    @objc private func openLogs() { AppModel.shared.openLogsDir() }
    @objc private func quitKeeping() { AppModel.shared.quit(stopServices: false) }
    @objc private func quitStopping() { AppModel.shared.quit(stopServices: true) }

    @objc private func toggleOpenAtLogin() {
        let model = AppModel.shared
        model.setLaunchAtLogin(!model.launchAtLogin)
    }

    @objc private func toggleShowInDock() {
        let model = AppModel.shared
        model.setShowInDock(!model.showInDock)
    }

    @objc private func setProjectOrder(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let order = ProjectOrder(rawValue: raw) else { return }
        AppModel.shared.setProjectOrder(order)
    }

    @objc private func setLook(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let look = LookSetting(rawValue: raw) else { return }
        AppModel.shared.setLook(look)
    }

    /// The agent window opens through SwiftUI's `openWindow`, which the panel's view holds. Before the
    /// panel has ever opened that view doesn't exist yet, so it opens first.
    @objc private func setUpWithAgent() {
        if let open = PanelEvents.shared.openAgent { return panel.withContent(open) }
        panel.open()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { PanelEvents.shared.openAgent?() }
    }

    /// Redraws the icon and count whenever anything they show changes.
    private func observe() {
        withObservationTracking { render() } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.observe() } }
        }
    }

    /// What the icon shows. The model changes on every scan (memory, CPU, the time), and this rarely does.
    private struct IconState: Equatable {
        var badge: MenuBarIcon.Badge
        var count: Int
        var awake: Bool
    }
    private var shown: IconState?

    /// The button is touched only when what it shows changes: the menu bar is drawn by another process,
    /// and each change to the button is a new picture of it sent there.
    private func render() {
        let model = AppModel.shared
        let badge: MenuBarIcon.Badge = model.alertCount > 0 ? .alert : (model.isBusy ? .busy : .none)
        let count = model.runningCount
        let awake = KeepAwake.shared.isOn
        let state = IconState(badge: badge, count: count, awake: awake)
        guard let button = item?.button, state != shown else { return }
        shown = state
        button.image = MenuBarIcon.image(badge, awake: awake)
        button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        button.title = count > 0 ? "\(count)" : ""
        button.imagePosition = count > 0 ? .imageLeading : .imageOnly
        let label = count == 1 ? "Runbar, 1 service running" : "Runbar, \(count) services running"
        button.setAccessibilityLabel(awake ? "\(label), keeping the Mac awake" : label)
    }
}

/// What the panel's view handles from the window: Esc closes search before the panel, typing with
/// nothing focused opens search, and each open lets the list settle its project order.
@MainActor
final class PanelEvents {
    static let shared = PanelEvents()
    /// True when the view used the Esc.
    var escape: (() -> Bool)?
    /// Text typed while no field has focus; true when the view took it.
    var typed: ((String) -> Bool)?
    var opened: (() -> Void)?
    /// Opens the agent window (SwiftUI's `openWindow` lives in the view).
    var openAgent: (() -> Void)?
}

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    /// Gap between the menu bar and the top of the panel.
    static let gap: CGFloat = 6

    weak var statusButton: NSStatusBarButton?
    private(set) var panel: RunbarPanel?
    /// The panel's SwiftUI view. While the panel is hidden the view leaves the window: a hidden window
    /// still lays out and draws a view that changes, and this one changes on every scan (memory, CPU,
    /// times, a spinner's every frame). Kept here, it keeps its state (tab, open cards) for the next open.
    private var content: NSView?
    private var outsideClick: Any?

    var isOpen: Bool { panel?.isVisible == true }

    /// App that was frontmost when the panel opened, to give focus back when closing with Esc or the icon.
    private var previousApp: NSRunningApplication?
    private var resignActive: NSObjectProtocol?

    /// Uptime when a click on the icon closed the panel before the icon's action arrived (see `dismiss`).
    private var closedByIconClick: TimeInterval?

    /// A right click on the icon shows the options menu: the close that click caused mustn't swallow the
    /// next left click.
    func forgetIconClick() { closedByIconClick = nil }

    func toggle() {
        if isOpen { return close(restoreFocus: true) }
        // The panel already closed on this click: leave it closed.
        if let closed = closedByIconClick, ProcessInfo.processInfo.systemUptime - closed < 1 {
            closedByIconClick = nil
            return
        }
        open()
    }

    func open() {
        closedByIconClick = nil
        let panel = self.panel ?? makePanel()
        self.panel = panel
        attachContent()
        AppModel.shared.panelDidOpen()
        PanelEvents.shared.opened?()
        DiskModel.shared.refreshFreeSpace()
        place(panel)
        // With the app active, no other app takes focus from the panel while it is open.
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        if resignActive == nil {
            resignActive = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }
        // The button unhighlights itself on mouse up; highlight it again once the click is done.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                self.statusButton?.highlight(true)
                self.panel?.invalidateShadow()
            }
        }
        if outsideClick == nil {
            outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }
    }

    /// Closes because a click or focus went elsewhere. On recent macOS the menu bar is drawn by another
    /// process, so a click on the icon counts as elsewhere too and closes the panel before the icon's
    /// action arrives; that action must then leave the panel closed instead of opening it again.
    private func dismiss() {
        if isOpen, let icon = statusButton?.window?.frame, icon.contains(NSEvent.mouseLocation) {
            closedByIconClick = ProcessInfo.processInfo.systemUptime
        }
        close()
    }

    /// `restoreFocus`: closed with Esc or the icon, so focus goes back to the previous app. On a click
    /// in another app, that click decides where focus goes.
    func close(restoreFocus: Bool = false) {
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        if let resignActive { NotificationCenter.default.removeObserver(resignActive) }
        resignActive = nil
        statusButton?.highlight(false)
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        detachContent()
        AppModel.shared.panelDidClose()
        let previous = previousApp
        previousApp = nil
        // An open agent window keeps focus in Runbar.
        let ownWindowOpen = NSApp.windows.contains { $0.isVisible && $0.level == .normal && $0 !== panel }
        guard restoreFocus, NSApp.isActive, !ownWindowOpen else { return }
        if let previous, !previous.isTerminated {
            NSApp.yieldActivation(to: previous)
            previous.activate()
        } else {
            NSApp.hide(nil)
        }
    }

    /// With Runbar active, losing focus means the agent window opened or the app left the front: close.
    /// With Runbar inactive, another app took focus back without a user click; the panel stays open.
    func windowDidResignKey(_ notification: Notification) {
        if NSApp.isActive { dismiss() }
    }

    private func makePanel() -> RunbarPanel {
        let panel = RunbarPanel(
            contentRect: NSRect(x: 0, y: 0, width: Layout.width, height: 400),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        let root = PopoverView()
            .environment(AppModel.shared)
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                MainActor.assumeIsolated { self?.resize(to: size) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        let host = NSHostingView(rootView: root)
        // We apply the size ourselves (with the top pinned); the hosting view doesn't resize the window.
        host.sizingOptions = []
        panel.contentView = host
        content = host
        return panel
    }

    /// Puts the view back in the panel and lets it catch up with the model now, so the size `place` reads
    /// is the content's as it is, not as it was when the panel closed.
    private func attachContent() {
        guard let panel, let content, panel.contentView !== content else { return }
        panel.contentView = content
        content.layoutSubtreeIfNeeded()
    }

    private func detachContent() {
        guard let panel, let content, panel.contentView === content else { return }
        panel.contentView = NSView()
    }

    /// Runs something the view holds (SwiftUI's `openWindow`) with the view in its window, as it was when
    /// the view handed it over; with the panel closed, the view leaves again a moment later.
    func withContent(_ action: () -> Void) {
        attachContent()
        action()
        guard !isOpen else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isOpen else { return }
                self.detachContent()
            }
        }
    }

    /// Below the icon, aligned to its left edge, kept on screen.
    private func place(_ panel: RunbarPanel) {
        guard let anchor = iconAnchor() else { return }
        let visible = anchor.visible
        var frame = panel.frame
        // The height comes from the content on every open: a window cut short by a lower ceiling grows
        // back, since the content, unchanged, won't report its size again.
        if let contentSize { frame.size = contentSize }
        frame.origin.x = min(max(anchor.left, visible.minX + 8), visible.maxX - frame.width - 8)
        panel.pinnedTop = anchor.top - Self.gap
        panel.maxHeight = max(200, anchor.top - Self.gap - visible.minY - 8)
        panel.setFrame(frame, display: false)
    }

    /// The icon's bottom and left edge, and the visible area of its screen. Right after login the icon's
    /// window can stand outside the menu bar (low enough once to leave the panel 200 points tall); then
    /// the panel hangs under the menu bar of the screen with the pointer, which just clicked the icon.
    private func iconAnchor() -> (top: CGFloat, left: CGFloat, visible: NSRect)? {
        guard let itemWindow = statusButton?.window else { return nil }
        let item = itemWindow.frame
        if let screen = itemWindow.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(item) }),
           item.width > 0, item.minY < screen.frame.maxY, item.minY > screen.frame.maxY - 80 {
            return (item.minY, item.minX, screen.visibleFrame)
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return nil }
        NSLog("Runbar: the menu bar icon reported \(NSStringFromRect(item)), outside the menu bar; placing the panel by the pointer")
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - NSStatusBar.system.thickness)
        return (top, mouse.x - 12, screen.visibleFrame)
    }

    /// The content's size, as last reported, so each open can size the window from it.
    private var contentSize: CGSize?

    /// The content changed height: the window follows and the top stays put.
    func resize(to size: CGSize) {
        guard let panel, size.width > 0, size.height > 0 else { return }
        let target = CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        contentSize = target
        guard abs(panel.frame.width - target.width) > 0.5 || abs(panel.frame.height - target.height) > 0.5 else { return }
        panel.setFrame(NSRect(origin: panel.frame.origin, size: target), display: true)
        panel.invalidateShadow()
    }
}

/// Borderless panel: the background, corners and border come from the view (`rbPanel`).
final class RunbarPanel: NSPanel {
    /// Fixed top on screen; every size change grows or shrinks downward.
    var pinnedTop: CGFloat?
    var maxHeight: CGFloat = .greatestFiniteMagnitude

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var frame = frameRect
        frame.size.height = min(frame.height, maxHeight)
        if let pinnedTop { frame.origin.y = pinnedTop - frame.height }
        super.setFrame(frame, display: flag)
    }

    override func cancelOperation(_ sender: Any?) {
        if PanelEvents.shared.escape?() == true { return }
        (delegate as? PanelController)?.close(restoreFocus: true)
    }

    /// Typing a name or a port with nothing focused starts a search.
    override func keyDown(with event: NSEvent) {
        let typing = CharacterSet.alphanumerics.union(.punctuationCharacters).union(.symbols)
        if event.modifierFlags.intersection([.command, .control, .option, .function]).isEmpty,
           let text = event.characters, !text.isEmpty,
           text.unicodeScalars.allSatisfy({ typing.contains($0) }),
           PanelEvents.shared.typed?(text) == true {
            return
        }
        super.keyDown(with: event)
    }
}

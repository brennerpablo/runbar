import AppKit
import RunbarCore
import SwiftUI

/// `Runbar --snapshot <folder> [service-id]` draws the popover offscreen and saves PNGs.
/// Lets you review the UI without clicking the menu bar. Opens no socket and touches no services.
@MainActor
enum Snapshotter {
    static func run(into dir: URL, detail: String?) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        model.prepareForSnapshot()
        DiskModel.shared.scanNow()
        WorktreesModel.shared.scanNow()
        let detailID = detail ?? model.runtimes.values.first(where: \.isRunningAnywhere)?.id
        var written: [String] = []
        for look in [LookSetting.solid, .glass] {
            model.lookOverride = look
            for dark in [false, true] {
                let suffix = "\(look.rawValue)-\(dark ? "dark" : "light")"
                let glass = look == .glass
                written.append(render(backdrop(PopoverView().environment(model), glass: glass, dark: dark), name: "list-\(suffix)", dir: dir, dark: dark))
                written.append(render(backdrop(PopoverView(initialTab: .worktrees).environment(model), glass: glass, dark: dark), name: "worktrees-\(suffix)", dir: dir, dark: dark))
                written.append(render(backdrop(PopoverView(initialTab: .disk).environment(model), glass: glass, dark: dark), name: "disk-\(suffix)", dir: dir, dark: dark))
                if !model.suggestions.isEmpty {
                    written.append(render(backdrop(PopoverView(initialShowFound: true).environment(model), glass: glass, dark: dark), name: "found-\(suffix)", dir: dir, dark: dark))
                }
                if let detailID {
                    written.append(render(backdrop(PopoverView(initialSelection: detailID).environment(model), glass: glass, dark: dark), name: "detail-\(suffix)", dir: dir, dark: dark))
                }
            }
        }
        model.lookOverride = nil
        written.append(render(AgentView().environment(model).frame(width: 881), name: "agent-light", dir: dir, dark: false))
        print(written.joined(separator: "\n"))
        exit(0)
    }

    /// `Runbar --snapshot-mac <folder>`: measures this Mac for real (reads only) and draws This Mac, each
    /// screen, the basket with its usual set and a report made up from it. Nothing is cleared.
    static func runMac(into dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel.shared
        model.prepareForSnapshot()
        model.lookOverride = .solid
        SnapshotFlags.unbounded = true
        DiskModel.shared.scanNow()
        let mac = MacDiskModel.shared
        mac.scanNow()
        mac.scope = .mac
        var written: [String] = []
        func shot(_ name: String, _ screen: MacScreen?) {
            mac.screen = screen
            written.append(render(PopoverView(initialTab: .disk).environment(model), name: name, dir: dir, dark: true))
        }
        shot("mac-overview", nil)
        for (name, screen) in [("caches", MacScreen.caches), ("vms", .vms), ("xcode", .xcode), ("models", .models),
                               ("large", .largeFiles), ("leftovers", .leftovers), ("system", .system)] {
            shot("mac-\(name)", screen)
        }
        mac.add(mac.addable.filter(\.picked))
        if let file = mac.items(.largeFiles).first { mac.add(file) }
        if let item = DiskModel.shared.projects.flatMap(\.items).first(where: { $0.category == .dependencies && $0.install != nil }) {
            mac.add(project: item)
        }
        shot("mac-overview-basket", nil)
        shot("mac-basket", .basket)
        mac.showSteps = true
        shot("mac-basket-steps", .basket)
        mac.showSteps = false
        mac.loadSnapshotReport()
        shot("mac-report", .report)
        // The scope is remembered; the next run of the app shouldn't open on This Mac because of a snapshot.
        mac.scope = .projects
        print(written.joined(separator: "\n"))
        exit(0)
    }

    /// There is no blur offscreen: for glass, fake a wallpaper behind the panel's tint.
    @ViewBuilder
    private static func backdrop<V: View>(_ view: V, glass: Bool, dark: Bool) -> some View {
        if glass {
            view.background {
                ZStack {
                    Color(red: 0.55, green: 0.62, blue: 0.72)
                    Circle().fill(Color(red: 0.61, green: 0.76, blue: 0.93)).frame(width: 420).offset(x: -170, y: -120)
                    Circle().fill(Color(red: 0.96, green: 0.75, blue: 0.6)).frame(width: 460).offset(x: 190, y: 260)
                }
            }
        } else {
            view
        }
    }

    private static func render<V: View>(_ view: V, name: String, dir: URL, dark: Bool) -> String {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 400, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        // Two layout passes: AdaptiveScroll measures its content on the first.
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            window.setContentSize(NSSize(width: max(size.width, 100), height: max(size.height, 100)))
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        let bounds = host.bounds
        guard let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else { return "falhou: \(name)" }
        host.cacheDisplay(in: bounds, to: rep)
        let url = dir.appendingPathComponent("\(name).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        return url.path
    }
}

import AppKit
import DevToolsCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let shared = AppDelegate()
    private var item: NSStatusItem!, window: NSWindow?, tempTimer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        #if DEBUG
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--islandframes" { Task { await Snapshot.islandFrames(URL(filePath: CommandLine.arguments[2])) }; return }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--servertest", let n = Int(CommandLine.arguments[2]) { Task { await Snapshot.serverTest(n) }; return }
        if CommandLine.arguments.contains("--pickertest") { Task { RegionPicker.show { print("picked", $0) }; for _ in 0..<4 { try? await Task.sleep(for: .milliseconds(400)); print(RegionPicker.debugState()) }; RegionPicker.debugClose(); print("closed"); exit(0) }; return }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--pintest" { let u = URL(filePath: CommandLine.arguments[2]); Task { await Snapshot.pinTest(u) }; return }
        if CommandLine.arguments.contains("--devclean") { Task { await Snapshot.devClean() }; return }
        if CommandLine.arguments.contains("--deletetest") { Task { await Snapshot.deleteTest() }; return }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--storageinfo" { Task { await Snapshot.storageInfo(URL(filePath: CommandLine.arguments[2])) }; return }
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--selftest2" { Task { await Snapshot.selftest2(CommandLine.arguments[2], CommandLine.arguments[3]) }; return }
        if CommandLine.arguments.contains("--selftest") { Task { await Snapshot.selftest() }; return }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.indices.contains(i + 1) {
            Task { await Snapshot.run(URL(filePath: CommandLine.arguments[i + 1]), dark: !CommandLine.arguments.contains("--light")) }
            return
        }
        #endif
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.menuIcon()
        item.button?.imagePosition = .imageLeading
        item.button?.target = self; item.button?.action = #selector(iconClicked); item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        buildMenu(); Self.applyAppearance(); BatteryGuard.shared.recover()
        Features.shared.changed = { [weak self] in self?.apply($0) }
        Feature.allCases.filter { Features.shared[$0] }.forEach(apply)
        HotKeys.shared.update(); Sound.shared.start()
        if Features.shared.has(.keyboard) { KeyboardSettings.shared.restoreAtLaunch() }
        updateMenuTemp()
        if Features.shared.has(.fans) { FanController.shared.resume() }
        // The input tap can only be made once access is granted, so retry when macOS announces a change.
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.accessibility.api"), object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { InputTap.shared.update() } }
        }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--page"), args.indices.contains(i + 1), let p = Page(rawValue: args[i + 1]) { openWindow(p) }
        else if !UserDefaults.standard.bool(forKey: "launched.parts") { openWindow(.features) }
        #if DEBUG
        if args.contains("--panel") { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { for s in ["one", "two", "three"] { ClipboardStore.shared.debugAdd(s) } } } }
        #endif
        if args.contains("--panel") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { AppDelegate.shared.togglePanel() } } }
        UserDefaults.standard.set(true, forKey: "launched"); UserDefaults.standard.set(true, forKey: "launched.parts")
    }
    func applicationWillTerminate(_ n: Notification) { EnergyTracker.shared.save(); ClipboardStore.shared.clear(); BatteryGuard.shared.releaseAll(); Capture.shared.finish(); NowPlaying.shared.stop() }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate() } else { openWindow() }; return false }

    private func apply(_ f: Feature) {
        let on = Features.shared[f]
        switch f {
        case .island: on ? IslandController.shared.start() : IslandController.shared.stop()
        case .energy: EnergyTracker.shared.update()
        case .batteryGuard: EnergyTracker.shared.update(); on ? BatteryGuard.shared.start() : BatteryGuard.shared.stop()
        case .bluetooth: on ? Bluetooth.shared.start() : Bluetooth.shared.stop()
        case .clipboard: if !on { ClipboardStore.shared.clear() }; ClipboardStore.shared.update()
        case .cleanLinks: ClipboardStore.shared.update()
        case .invertScroll, .sideButtons, .debounce, .quitGuard, .snippets: InputTap.shared.update()
        case .switcher: Switcher.shared.track(on); InputTap.shared.update()
        case .windowKeys: HotKeys.shared.update()
        case .heatGuard: on ? HeatGuard.shared.start() : HeatGuard.shared.stop()
        }
    }

    func updateMenuTemp() {
        tempTimer?.invalidate(); tempTimer = nil; item.button?.title = ""
        guard UserDefaults.standard.bool(forKey: "menubar.temp") else { return }
        let read = { @MainActor [weak self] in Task { if let t = await Sampler.shared.reader.temperature(), self?.tempTimer != nil { let s = " \(Int(t))°"; if self?.item.button?.title != s { self?.item.button?.title = s } } } }
        let t = Timer(timeInterval: 10, repeats: true) { _ in MainActor.assumeIsolated { _ = read() } }
        t.tolerance = 3; RunLoop.main.add(t, forMode: .common); tempTimer = t
        _ = read()
    }

    /// A click opens the panel, a right-click (or Control-click) lists the modes.
    @objc private func iconClicked() {
        let e = NSApp.currentEvent
        guard Features.shared.has(.modes), e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true else { return togglePanel() }
        MenuPanel.close()
        item.menu = Modes.shared.menu(); item.button?.performClick(nil); item.menu = nil
    }
    @objc func togglePanel() { if let b = item.button { MenuPanel.toggle(from: b) } }
    var panelOpen: Bool { MenuPanel.isOpen }
    func windowDidChangeOcclusionState(_ n: Notification) {
        guard let w = window, (n.object as? NSWindow) === w else { return }
        Sampler.shared.hidden = !w.occlusionState.contains(.visible)
    }
    /// A template image: macOS draws it black or white to match the menu bar.
    private static func menuIcon() -> NSImage {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            guard let g = NSGraphicsContext.current?.cgContext else { return false }
            let m = ToolMark.outline(in: r.insetBy(dx: 0.5, dy: 0.5))
            g.addPath(m.path); g.setLineWidth(m.width); g.setLineJoin(.round); g.setLineCap(.round); g.strokePath()
            return true
        }
        i.isTemplate = true; i.accessibilityDescription = "DevTools"
        return i
    }
    static func applyAppearance() { let a = UserDefaults.standard.string(forKey: "appearance"); NSApp.appearance = a == "light" ? NSAppearance(named: .aqua) : a == "dark" ? NSAppearance(named: .darkAqua) : nil }
    func styleWindow() {
        let glass = UserDefaults.standard.object(forKey: "glass.window") as? Bool ?? true
        window?.isOpaque = !glass; window?.backgroundColor = glass ? .clear : .windowBackgroundColor
    }
    func openWindow(_ page: Page = .overview) {
        // Views are built when the window opens and thrown away when it closes.
        window?.close()
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.delegate = self; w.title = "DevTools"; w.toolbarStyle = .unified
        let host = NSHostingController(rootView: MainView(page: page))
        host.sizingOptions = []
        w.contentViewController = host; w.contentMinSize = NSSize(width: 880, height: 560)
        w.setContentSize(NSSize(width: 1000, height: 680)); w.center(); w.setFrameAutosaveName("main")
        window = w; styleWindow()
        NSApp.setActivationPolicy(.regular); w.makeKeyAndOrderFront(nil); NSApp.activate()
    }
    func windowWillClose(_ n: Notification) {
        guard (n.object as? NSWindow) === window else { return }
        window?.contentViewController = nil; window = nil; Passwords.shared.lock(); if !ConfigStore.shared.dirty { ConfigStore.shared.open(nil) }; Sampler.shared.hidden = false
        NSApp.setActivationPolicy(.accessory)
    }

    private func buildMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let m = NSMenu(title: title), i = NSMenuItem()
            for (t, s, k) in items { m.addItem(withTitle: t, action: s, keyEquivalent: k) }
            i.submenu = m; main.addItem(i)
        }
        add("DevTools", [("Hide DevTools", #selector(NSApplication.hide(_:)), "h"), ("Quit DevTools", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        NSApp.mainMenu = main
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = AppDelegate.shared
    app.run()
}

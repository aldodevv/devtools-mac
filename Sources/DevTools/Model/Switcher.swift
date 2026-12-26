import AppKit
import Carbon.HIToolbox
import DevToolsCore
import Observation
import ScreenCaptureKit

@_silgen_name("_AXUIElementGetWindow") private func AXWindowNumber(_ e: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Switches between windows with one held key. The list is built only when the keys are pressed.
@MainActor @Observable
final class Switcher {
    static let shared = Switcher()
    enum Layout: String, Codable, CaseIterable { case previews = "Window previews", icons = "Large icons", list = "Simple list" }
    enum Trigger: String, Codable, CaseIterable { case option = "⌥ Tab", command = "⌘ Tab"
        var carbon: Int { self == .option ? Combo.option : Combo.command }
    }
    enum Minimized: String, Codable, CaseIterable { case normal = "Normal order", end = "At the end", hide = "Hide" }
    enum Empty: String, Codable, CaseIterable { case none = "Do not show", finder = "Finder only", all = "All apps" }
    enum Place: String, Codable, CaseIterable { case pointer = "With the pointer", main = "With the menu bar" }
    struct Options: Codable, Equatable { var layout = Layout.icons, trigger = Trigger.option, minimized = Minimized.normal, empty = Empty.finder, place = Place.pointer, delay = 125.0, hover = true, hints = true, currentScreen = false }
    struct Window: Identifiable { let id: CGWindowID, title: String, minimized: Bool, frame: CGRect; let element: AXUIElement? }
    struct Entry: Identifiable { let id: String, app: NSRunningApplication; var windows: [Window]; var name: String { app.localizedName ?? "" } }

    var options: Options = UserDefaults.standard.json("switcher", Options.self) ?? Options() { didSet { UserDefaults.standard.setJSON(options, "switcher"); InputTap.shared.update() } }
    private(set) var entries: [Entry] = []
    private(set) var index = 0
    private(set) var window = 0
    private(set) var images: [CGWindowID: CGImage] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var steps = 0
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var released = false
    @ObservationIgnored private var onlyFront = false
    /// Most recently used first. Window order alone knows nothing about apps on other desktops.
    @ObservationIgnored private var recent: [pid_t] = []
    @ObservationIgnored private var token: NSObjectProtocol?
    var active: Bool { !entries.isEmpty }
    /// Shown from the settings, without keys.
    private(set) var demo = false

    func track(_ on: Bool) {
        let c = NSWorkspace.shared.notificationCenter
        if let token { c.removeObserver(token) }
        token = nil; recent = []
        guard on else { return }
        token = c.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            guard let p = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
            MainActor.assumeIsolated { let s = Switcher.shared; s.recent.removeAll { $0 == p }; s.recent.insert(p, at: 0); if s.recent.count > 60 { s.recent.removeLast() } }
        }
    }

    // Called for keys while the trigger is held.
    func begin(back: Bool, windows: Bool) {
        if demo { cancel(); InputTap.shared.switchingBegan() }
        generation += 1; let g = generation
        steps = back ? -1 : 1; ready = false; released = false; onlyFront = windows; images = [:]
        let o = options, start = Date(), used = recent
        Task {
            var list = await Self.collect(o, front: windows, recent: used)
            guard g == generation else { return }
            // Windows of the front app have to be separate entries to be stepped through.
            if o.layout != .icons || windows { list = list.flatMap { e in e.windows.isEmpty ? [e] : e.windows.map { Entry(id: "\(e.id)-\($0.id)", app: e.app, windows: [$0]) } } }
            entries = list; ready = true; window = 0
            guard !list.isEmpty else { return cancel() }
            index = ((steps % list.count) + list.count) % list.count
            if released { return commit() }
            let wait = o.delay / 1000 - Date.now.timeIntervalSince(start)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard g == generation, active else { return }
            SwitcherPanel.show(); capture()
        }
    }
    /// Opens the panel for a moment and walks through it, so a layout can be seen before it is used. Never switches by itself.
    func preview() {
        if active { cancel() }
        generation += 1; let g = generation, o = options, used = recent
        images = [:]; onlyFront = false
        Task {
            let list = Self.split(await Self.collect(o, front: false, recent: used), o)
            guard g == generation, !list.isEmpty else { return }
            entries = list; ready = true; demo = true; index = 0; window = 0
            SwitcherPanel.show(); capture()
            for _ in 0..<4 { try? await Task.sleep(for: .seconds(0.8)); guard g == generation, active else { return }; step(1) }
            try? await Task.sleep(for: .seconds(1)); if g == generation { cancel() }
        }
    }
    private static func split(_ l: [Entry], _ o: Options) -> [Entry] {
        o.layout == .icons ? l : l.flatMap { e in e.windows.isEmpty ? [e] : e.windows.map { Entry(id: "\(e.id)-\($0.id)", app: e.app, windows: [$0]) } }
    }
    func step(_ n: Int) {
        guard ready, !entries.isEmpty else { steps += n; return }
        index = (index + n + entries.count) % entries.count; window = 0; capture()
    }
    func stepWindow(_ n: Int) {
        guard entries.indices.contains(index) else { return }
        let c = entries[index].windows.count
        if options.layout == .icons, !onlyFront, c > 0 { window = (window + n + c) % c } else { step(n) }
    }
    func select(_ i: Int, _ w: Int = 0) { index = i; window = w; capture() }
    func release() { if ready { commit() } else { released = true } }
    func cancel() { generation += 1; demo = false; entries = []; images = [:]; ready = false; SwitcherPanel.close(); InputTap.shared.switchingEnded() }
    func commit() {
        guard entries.indices.contains(index) else { return cancel() }
        let e = entries[index], w = e.windows.indices.contains(window) ? e.windows[window] : nil
        cancel()
        if let w, let el = w.element {
            if w.minimized { AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            AXUIElementPerformAction(el, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(el, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        if e.app.isHidden { e.app.unhide() }
        e.app.activate()
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(e.app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    func closeWindow() {
        guard entries.indices.contains(index), entries[index].windows.indices.contains(window), let el = entries[index].windows[window].element else { return }
        var b: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXCloseButtonAttribute as CFString, &b) == .success, let b { AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) }
        entries[index].windows.remove(at: window); window = 0
        if entries[index].windows.isEmpty { drop() }
    }
    func quitApp() { guard entries.indices.contains(index) else { return }; let a = entries[index].app; a.terminate(); entries.removeAll { $0.app == a }; fix() }
    private func drop() { entries.remove(at: index); fix() }
    private func fix() { if entries.isEmpty { cancel() } else { index = min(index, entries.count - 1); window = 0 } }

    /// Previews of what is selected or visible, only with Screen Recording access.
    private func capture() {
        guard options.layout != .list, CGPreflightScreenCaptureAccess(), entries.indices.contains(index) else { return }
        let g = generation, wanted = (options.layout == .icons ? entries[index].windows : Array(entries.flatMap(\.windows).prefix(24))).filter { !$0.minimized && images[$0.id] == nil }
        guard !wanted.isEmpty else { return }
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
            // All at once, so the last preview does not wait for the ones before it.
            for w in wanted { Task {
                guard g == generation, let s = content.windows.first(where: { $0.windowID == w.id }) else { return }
                let c = SCStreamConfiguration(), k = min(1, 560 / max(1, max(s.frame.width, s.frame.height)))
                c.width = max(1, Int(s.frame.width * k)); c.height = max(1, Int(s.frame.height * k)); c.showsCursor = false; c.ignoreShadowsSingleWindow = true
                if let i = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: s), configuration: c), g == generation { images[w.id] = i }
            } }
        }
    }

    /// Front to back. Slow apps are asked in parallel and get a short limit, so one stuck app cannot hold up the list.
    private static func collect(_ o: Options, front: Bool, recent: [pid_t] = []) async -> [Entry] {
        let me = NSWorkspace.shared.frontmostApplication
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated && (!front || $0 == me) }
        let top = NSScreen.screens.first?.frame.maxY ?? 0, m = NSEvent.mouseLocation
        let screen = o.currentScreen ? NSScreen.screens.first { $0.frame.contains(m) }.map { CGRect(x: $0.frame.minX, y: top - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) } : nil
        return await withTaskGroup(of: (NSRunningApplication, [Window]).self) { group in
            for a in apps { group.addTask { (a, read(a.processIdentifier)) } }
            var order: [CGWindowID: Int] = [:], appOrder: [pid_t: Int] = [:]
            for (i, w) in ((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []).enumerated() where w[kCGWindowLayer as String] as? Int == 0 {
                if let n = w[kCGWindowNumber as String] as? CGWindowID { order[n] = i }
                if let p = w[kCGWindowOwnerPID as String] as? pid_t, appOrder[p] == nil { appOrder[p] = i }
            }
            // Accessibility only lists the current desktop. For apps elsewhere take their largest window from the window server.
            var away: [pid_t: Window] = [:]
            for w in (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? [] where w[kCGWindowLayer as String] as? Int == 0 && (w[kCGWindowAlpha as String] as? Double ?? 0) > 0 {
                guard let p = w[kCGWindowOwnerPID as String] as? pid_t, let n = w[kCGWindowNumber as String] as? CGWindowID, order[n] == nil, let d = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d),
                      r.width >= 300, r.height >= 200, r.width * r.height > (away[p].map { $0.frame.width * $0.frame.height } ?? 0) else { continue }
                away[p] = Window(id: n, title: w[kCGWindowName as String] as? String ?? "", minimized: false, frame: r, element: nil)
            }
            for (i, p) in recent.enumerated() { appOrder[p] = i - 1000 }
            if let me { appOrder[me.processIdentifier] = -2000 }
            var out: [(rank: Int, entry: Entry)] = []
            for await (a, found) in group {
                let all = found.isEmpty ? away[a.processIdentifier].map { [$0] } ?? [] : found
                var w = all.filter { screen == nil || $0.minimized || screen!.intersects($0.frame) }
                if o.minimized == .hide { w.removeAll(where: \.minimized) }
                w.sort { (o.minimized == .end && $0.minimized ? 1 : 0, order[$0.id] ?? 5000) < (o.minimized == .end && $1.minimized ? 1 : 0, order[$1.id] ?? 5000) }
                if w.isEmpty, !front { guard o.empty == .all || o.empty == .finder && a.bundleIdentifier == "com.apple.finder" else { continue } }
                if w.isEmpty, front { continue }
                let late = w.isEmpty || o.minimized == .end && w.allSatisfy(\.minimized)
                out.append(((appOrder[a.processIdentifier] ?? 6000) + (late && a != me ? 10000 : 0), Entry(id: "\(a.processIdentifier)", app: a, windows: w)))
            }
            return out.sorted { ($0.rank, $0.entry.name) < ($1.rank, $1.entry.name) }.map(\.entry)
        }
    }
    private nonisolated static func read(_ pid: pid_t) -> [Window] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success, let list = v as? [AXUIElement] else { return [] }
        return list.compactMap { w in
            func attr(_ k: String) -> CFTypeRef? { var r: CFTypeRef?; return AXUIElementCopyAttributeValue(w, k as CFString, &r) == .success ? r : nil }
            guard let sub = attr(kAXSubroleAttribute) as? String, sub == kAXStandardWindowSubrole || sub == kAXDialogSubrole else { return nil }
            var id: CGWindowID = 0, p = CGPoint.zero, s = CGSize.zero
            _ = AXWindowNumber(w, &id)
            if let x = attr(kAXPositionAttribute) { AXValueGetValue(x as! AXValue, .cgPoint, &p) }
            if let x = attr(kAXSizeAttribute) { AXValueGetValue(x as! AXValue, .cgSize, &s) }
            return Window(id: id, title: attr(kAXTitleAttribute) as? String ?? "", minimized: attr(kAXMinimizedAttribute) as? Bool ?? false, frame: CGRect(origin: p, size: s), element: w)
        }
    }
    #if DEBUG
    func debugFill() async { var o = Options(); o.empty = .all; entries = Array(await Self.collect(o, front: false).prefix(7)); index = 1; window = 0 }
    func debugList() async -> [String] { var o = Options(); o.empty = .all; return await Self.collect(o, front: false).map { "\($0.name)(\($0.windows.count))" } }
    #endif
}

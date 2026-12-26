import AppKit
import Carbon.HIToolbox
import DevToolsCore
import os

enum Keys {
    /// Marks our own events so the tap lets them through.
    static let tag: Int64 = 0x44544F4F
    static func press(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags; e.setIntegerValueField(.eventSourceUserData, value: tag)
            e.post(tap: .cghidEventTap)
        }
    }
    static func type(_ text: String) {
        // The event field holds about 20 UTF-16 units at a time.
        var chunk: [UniChar] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                e.flags = []
                e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                e.setIntegerValueField(.eventSourceUserData, value: tag)
                e.post(tap: .cghidEventTap)
            }
            chunk = []
        }
        for ch in text {
            if ch == "\n" { flush(); press(CGKeyCode(kVK_Return)); continue }
            let u = Array(String(ch).utf16)
            if chunk.count + u.count > 20 { flush() }
            chunk += u
        }
        flush()
    }
}

/// One event tap for every input feature. It listens only to the event types that the
/// enabled features need, and does not exist when none is on.
final class InputTap: @unchecked Sendable {
    static let shared = InputTap()
    private struct Config { var on: Set<Feature> = [], snippets: [String: String] = [:], debounce = 0.04, trigger = CGEventFlags.maskAlternate }
    private let config = OSAllocatedUnfairLock(initialState: Config())
    private var port: CFMachPort?, loop: CFRunLoop?, mask: CGEventMask = 0

    // Touched only on the tap's thread.
    private var matcher = SnippetMatcher(), lastUp: [Int64: UInt64] = [:], swallowed = Set<Int64>(), quitAt: UInt64 = 0

    private let switching = OSAllocatedUnfairLock(initialState: false)
    /// The switcher closed for another reason than letting go of the key.
    func switchingBegan() { switching.withLock { $0 = true } }
    func switchingEnded() { switching.withLock { $0 = false } }

    @MainActor func update() {
        let on = Set([Feature.invertScroll, .sideButtons, .debounce, .quitGuard, .snippets, .switcher].filter { Features.shared[$0] })
        let snippets = Snippets.shared.items.reduce(into: [String: String]()) { $0[$1.trigger] = $1.text }
        let ms = UserDefaults.standard.object(forKey: "debounce.ms") as? Double ?? 40
        let trigger: CGEventFlags = Switcher.shared.options.trigger == .option ? .maskAlternate : .maskCommand
        config.withLock { $0 = Config(on: on, snippets: snippets, debounce: ms / 1000, trigger: trigger) }
        var m: CGEventMask = 0
        func want(_ t: CGEventType) { m |= 1 << CGEventMask(t.rawValue) }
        if on.contains(.invertScroll) { want(.scrollWheel) }
        if on.contains(.sideButtons) { want(.otherMouseDown); want(.otherMouseUp) }
        if !on.isDisjoint(with: [.debounce, .quitGuard, .snippets, .switcher]) { want(.keyDown); want(.keyUp) }
        if on.contains(.switcher) { want(.flagsChanged) }
        if on.contains(.snippets) { want(.leftMouseDown) }
        guard m != mask || (m != 0 && port == nil) else { return }
        stop()
        if m != 0, Access.accessibility { start(m) }
    }

    private func start(_ m: CGEventMask) {
        guard let p = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: m,
                                        callback: { _, type, e, _ in InputTap.shared.handle(type, e) }, userInfo: nil) else { return }
        port = p; mask = m
        let ready = DispatchSemaphore(value: 0)
        // Its own thread: a busy interface must never delay typing or scrolling.
        let t = Thread { [self] in
            loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, p, 0), .commonModes)
            ready.signal()
            CFRunLoopRun()
        }
        t.name = "input"; t.qualityOfService = .userInteractive
        t.start(); ready.wait()
    }
    private func stop() {
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        if let loop { CFRunLoopStop(loop) }
        port = nil; loop = nil; mask = 0
    }

    private func handle(_ type: CGEventType, _ e: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(e)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return pass
        }
        if e.getIntegerValueField(.eventSourceUserData) == Keys.tag { return pass }
        let c = config.withLock { $0 }
        switch type {
        case .scrollWheel:
            guard c.on.contains(.invertScroll), e.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return pass }
            let line = e.getIntegerValueField(.scrollWheelEventDeltaAxis1), point = e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
            let fixed = e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            e.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -line) // resets the two below
            e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixed)
            e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -point)
        case .otherMouseDown, .otherMouseUp:
            let b = e.getIntegerValueField(.mouseEventButtonNumber)
            guard c.on.contains(.sideButtons), b == 3 || b == 4 else { return pass }
            if type == .otherMouseDown { Keys.press(CGKeyCode(b == 3 ? kVK_ANSI_LeftBracket : kVK_ANSI_RightBracket), .maskCommand) }
            return nil
        case .leftMouseDown: matcher.reset()
        case .flagsChanged:
            if !e.flags.contains(c.trigger), switching.withLock({ let was = $0; $0 = false; return was }) { DispatchQueue.main.async { MainActor.assumeIsolated { Switcher.shared.release() } } }
        case .keyUp:
            let k = e.getIntegerValueField(.keyboardEventKeycode)
            if swallowed.remove(k) != nil { return nil }
            lastUp[k] = e.timestamp
        case .keyDown: return keyDown(e, c) ? pass : nil
        default: break
        }
        return pass
    }

    /// nil when the switcher has nothing to do with this key.
    private func switchKey(_ k: Int64, _ mods: CGEventFlags, _ trigger: CGEventFlags) -> Bool? {
        let on = switching.withLock { $0 }, back = mods.contains(.maskShift)
        func main(_ f: @escaping @MainActor (Switcher) -> Void) { DispatchQueue.main.async { MainActor.assumeIsolated { f(Switcher.shared) } } }
        if !on {
            guard mods.subtracting(.maskShift) == trigger, k == Int64(kVK_Tab) || k == Int64(kVK_ANSI_Grave) else { return nil }
            switching.withLock { $0 = true }
            let windows = k == Int64(kVK_ANSI_Grave)
            main { $0.begin(back: back, windows: windows) }
            return true
        }
        switch Int(k) {
        case kVK_Tab: main { $0.step(back ? -1 : 1) }
        case kVK_RightArrow: main { $0.step(1) }
        case kVK_LeftArrow: main { $0.step(-1) }
        case kVK_ANSI_Grave, kVK_DownArrow: main { $0.stepWindow(back ? -1 : 1) }
        case kVK_UpArrow: main { $0.stepWindow(-1) }
        case kVK_ANSI_W: main { $0.closeWindow() }
        case kVK_ANSI_Q: main { $0.quitApp() }
        case kVK_Escape: switching.withLock { $0 = false }; main { $0.cancel() }
        case kVK_Return: switching.withLock { $0 = false }; main { $0.release() }
        default: break
        }
        return true
    }

    private func keyDown(_ e: CGEvent, _ c: Config) -> Bool {
        let k = e.getIntegerValueField(.keyboardEventKeycode), mods = e.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        let again = e.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if c.on.contains(.switcher), let used = switchKey(k, mods, c.trigger) { if used { swallowed.insert(k) }; return !used }
        if again, swallowed.contains(k) { return false }
        if c.on.contains(.debounce), !again, let up = lastUp[k], e.timestamp > up, Double(e.timestamp - up) / 1e9 < c.debounce {
            swallowed.insert(k); return false
        }
        if c.on.contains(.quitGuard), k == Int64(kVK_ANSI_Q), mods == .maskCommand {
            if again || quitAt == 0 || e.timestamp - quitAt > 1_500_000_000 {
                if !again { quitAt = e.timestamp; DispatchQueue.main.async { HUD.show("Press ⌘Q again to quit", "power") } }
                swallowed.insert(k); return false
            }
            quitAt = 0
        }
        guard c.on.contains(.snippets) else { return true }
        if !mods.subtracting([.maskShift, .maskAlternate]).isEmpty { matcher.reset(); return true }
        if k == Int64(kVK_Delete) { matcher.backspace(); return true }
        var n = 0, buf = [UniChar](repeating: 0, count: 8)
        e.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &n, unicodeString: &buf)
        let s = String(utf16CodeUnits: buf, count: n)
        guard let u = s.unicodeScalars.first, u.value >= 32, !(0xF700...0xF8FF).contains(u.value) else { matcher.reset(); return true }
        matcher.snippets = c.snippets
        guard let hit = matcher.type(s) else { return true }
        swallowed.insert(k)
        // The last character never reaches the app, so there is one less to delete.
        DispatchQueue.main.async {
            for _ in 0..<(hit.trigger.count - 1) { Keys.press(CGKeyCode(kVK_Delete)) }
            Keys.type(hit.text)
        }
        return false
    }
}

struct Snippet: Codable, Identifiable, Equatable { var id = UUID(); var trigger = "", text = "" }

@MainActor @Observable
final class Snippets {
    static let shared = Snippets()
    var items: [Snippet] = UserDefaults.standard.json("snippets", [Snippet].self) ?? [] {
        didSet { UserDefaults.standard.setJSON(items, "snippets"); InputTap.shared.update() }
    }
}

enum WindowSlot: String, CaseIterable, Identifiable {
    case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight, full, center
    var id: String { rawValue }
    var title: String {
        switch self {
        case .left: "Left half"; case .right: "Right half"; case .top: "Top half"; case .bottom: "Bottom half"
        case .topLeft: "Top left"; case .topRight: "Top right"; case .bottomLeft: "Bottom left"; case .bottomRight: "Bottom right"
        case .full: "Fill screen"; case .center: "Center"
        }
    }
    var key: Int {
        switch self {
        case .left: kVK_LeftArrow; case .right: kVK_RightArrow; case .top: kVK_UpArrow; case .bottom: kVK_DownArrow
        case .topLeft: kVK_ANSI_U; case .topRight: kVK_ANSI_I; case .bottomLeft: kVK_ANSI_J; case .bottomRight: kVK_ANSI_K
        case .full: kVK_Return; case .center: kVK_ANSI_C
        }
    }
    var symbol: String {
        switch self {
        case .left: "←"; case .right: "→"; case .top: "↑"; case .bottom: "↓"; case .topLeft: "U"; case .topRight: "I"
        case .bottomLeft: "J"; case .bottomRight: "K"; case .full: "↩"; case .center: "C"
        }
    }
    /// Position inside the visible screen, as fractions from the top left. nil keeps the size.
    var unit: CGRect? {
        switch self {
        case .left: CGRect(x: 0, y: 0, width: 0.5, height: 1); case .right: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .top: CGRect(x: 0, y: 0, width: 1, height: 0.5); case .bottom: CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeft: CGRect(x: 0, y: 0, width: 0.5, height: 0.5); case .topRight: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5); case .bottomRight: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .full: CGRect(x: 0, y: 0, width: 1, height: 1); case .center: nil
        }
    }
}

@MainActor
enum WindowLayout {
    static func apply(_ slot: WindowSlot) {
        guard Access.accessibility else { return Access.requestAccessibility() }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &ref) == .success, let ref else { return }
        let w = ref as! AXUIElement
        var p = CGPoint.zero, s = CGSize.zero, v: CFTypeRef?
        if AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &v) == .success, let v { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &v) == .success, let v { AXValueGetValue(v as! AXValue, .cgSize, &s) }
        // Accessibility measures from the top of the primary screen, AppKit from its bottom.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let mid = CGPoint(x: p.x + s.width / 2, y: top - p.y - s.height / 2)
        guard let vis = (NSScreen.screens.first { $0.frame.contains(mid) } ?? NSScreen.main)?.visibleFrame else { return }
        let area = CGRect(x: vis.minX, y: top - vis.maxY, width: vis.width, height: vis.height)
        var r = CGRect(x: area.midX - s.width / 2, y: area.midY - s.height / 2, width: s.width, height: s.height)
        if let u = slot.unit {
            r = CGRect(x: area.minX + u.minX * area.width, y: area.minY + u.minY * area.height, width: u.width * area.width, height: u.height * area.height)
        }
        func set(size: Bool) {
            if size, let v = AXValueCreate(.cgSize, &r.size) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
            if !size, let v = AXValueCreate(.cgPoint, &r.origin) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
        }
        // Size, move, size again: an app may clamp the first size to the old position.
        set(size: true); set(size: false); set(size: true)
    }
}

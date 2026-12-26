import AppKit
import Observation

/// A set of switches that change together. nil leaves something as it is.
struct Mode: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var icon: String
    var volume: Double? = nil
    var brightness: Double? = nil
    var mic: Bool? = nil
    var bluetooth: Bool? = nil
    var awake: Bool? = nil
    var dark: Bool? = nil
    var fan: String? = nil
    var apps: [String] = []
    static let icons = ["laptopcomputer", "person.2.wave.2", "battery.50percent", "moon.stars", "headphones", "gamecontroller", "book", "cup.and.saucer", "house", "airplane", "bolt", "paintbrush"]
    static let standard = [
        Mode(id: "work", name: "Work", icon: "laptopcomputer", awake: true, fan: FanController.Choice.cool.rawValue),
        Mode(id: "meeting", name: "Meeting", icon: "person.2.wave.2", volume: 0.6, mic: true, awake: true),
        Mode(id: "battery", name: "Battery saver", icon: "battery.50percent", brightness: 0.35, bluetooth: false, awake: false, dark: true, fan: FanController.Choice.auto.rawValue),
        Mode(id: "quiet", name: "Quiet", icon: "moon.stars", volume: 0, mic: false, dark: true, fan: FanController.Choice.auto.rawValue),
    ]
}

enum Brightness {
    // Loaded on first use. macOS has no public way to set the built-in display.
    private static let lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static var display: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), n: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &n); return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    static var value: Double? {
        get { guard let d = display, let f = dlsym(lib, "DisplayServicesGetBrightness") else { return nil }; var v: Float = 0; return unsafeBitCast(f, to: (@convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32).self)(d, &v) == 0 ? Double(v) : nil }
        set { if let newValue, let d = display, let f = dlsym(lib, "DisplayServicesSetBrightness") { _ = unsafeBitCast(f, to: (@convention(c) (UInt32, Float) -> Int32).self)(d, Float(min(1, max(0.05, newValue)))) } }
    }
}

@MainActor @Observable
final class Modes {
    static let shared = Modes()
    var list: [Mode] = UserDefaults.standard.json("modes", [Mode].self) ?? Mode.standard { didSet { UserDefaults.standard.setJSON(list, "modes"); updateMenu() } }
    private(set) var active: String? = UserDefaults.standard.string(forKey: "modes.active") { didSet { UserDefaults.standard.set(active, forKey: "modes.active"); updateMenu() } }
    var inMenuBar: Bool = UserDefaults.standard.object(forKey: "modes.menu") as? Bool ?? true { didSet { UserDefaults.standard.set(inMenuBar, forKey: "modes.menu"); updateMenu() } }
    var current: Mode? { list.first { $0.id == active } }
    /// How the Mac was before the first mode, to go back to it.
    @ObservationIgnored private var before: Mode? = UserDefaults.standard.json("modes.before", Mode.self) { didSet { UserDefaults.standard.setJSON(before, "modes.before") } }
    @ObservationIgnored private var item: NSStatusItem?
    @ObservationIgnored private let handler = Handler()

    private static func snapshot() -> Mode {
        Tools.shared.refresh()
        return Mode(name: "", icon: "", volume: Sound.systemVolume, brightness: Brightness.value, mic: !Mic.muted, bluetooth: Bluetooth.power, awake: Tools.shared.awake, dark: Tools.shared.dark, fan: FanController.shared.choice.rawValue)
    }
    func turnOn(_ m: Mode) {
        if active == nil { before = Self.snapshot() }
        // What only the previous mode changed goes back first.
        var t = m
        if let old = current, let b = before {
            if t.volume == nil, old.volume != nil { t.volume = b.volume }; if t.brightness == nil, old.brightness != nil { t.brightness = b.brightness }; if t.mic == nil, old.mic != nil { t.mic = b.mic }
            if t.bluetooth == nil, old.bluetooth != nil { t.bluetooth = b.bluetooth }; if t.awake == nil, old.awake != nil { t.awake = b.awake }; if t.dark == nil, old.dark != nil { t.dark = b.dark }; if t.fan == nil, old.fan != nil { t.fan = b.fan }
        }
        apply(t); active = m.id
        for a in m.apps { NSWorkspace.shared.openApplication(at: URL(filePath: a), configuration: { let c = NSWorkspace.OpenConfiguration(); c.activates = false; return c }()) }
        HUD.show("\(m.name) on", m.icon)
    }
    func turnOff() {
        if let m = current, let b = before {
            apply(Mode(name: "", icon: "", volume: m.volume == nil ? nil : b.volume, brightness: m.brightness == nil ? nil : b.brightness, mic: m.mic == nil ? nil : b.mic, bluetooth: m.bluetooth == nil ? nil : b.bluetooth,
                       awake: m.awake == nil ? nil : b.awake, dark: m.dark == nil ? nil : b.dark, fan: m.fan == nil ? nil : b.fan))
            HUD.show("\(m.name) off", m.icon)
        }
        before = nil; active = nil
    }
    func toggle(_ m: Mode) { active == m.id ? turnOff() : turnOn(m) }
    func delete(_ m: Mode) { if active == m.id { turnOff() }; list.removeAll { $0.id == m.id } }

    private func apply(_ m: Mode) {
        if let v = m.volume { Sound.systemVolume = v }
        if let v = m.brightness { Brightness.value = v }
        if let v = m.mic { _ = Mic.set(!v); Tools.shared.refresh() }
        if let v = m.bluetooth, v != Bluetooth.power, !v || Bluetooth.usable {
            // Without this the keyboard or mouse in use would stop working.
            if !v, Bluetooth.shared.inputConnected { HUD.show("Bluetooth stays on for your keyboard or mouse", "keyboard") } else { Bluetooth.shared.toggle() }
        }
        if let v = m.awake, v != Tools.shared.awake { v ? Tools.shared.keepAwake(minutes: nil) : Tools.shared.stopAwake() }
        if let v = m.dark, v != Tools.shared.dark { Tools.shared.toggleDark() }
        if let v = m.fan.flatMap(FanController.Choice.init) { FanController.shared.refresh(); if FanController.shared.helper == .ready { FanController.shared.choice = v } }
    }

    // MARK: Menu bar

    func updateMenu() {
        guard Features.shared.has(.modes), inMenuBar, NSApp.isRunning else { if let item { NSStatusBar.system.removeStatusItem(item) }; item = nil; return }
        let i = item ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength); item = i
        i.button?.image = NSImage(systemSymbolName: current?.icon ?? "slider.horizontal.3", accessibilityDescription: current.map { "Mode: \($0.name)" } ?? "Modes")
        i.button?.toolTip = current.map { "\($0.name) is on" } ?? "Modes"
        let menu = NSMenu()
        for m in list {
            let x = NSMenuItem(title: m.name, action: #selector(Handler.pick(_:)), keyEquivalent: ""); x.target = handler; x.representedObject = m.id
            x.image = NSImage(systemSymbolName: m.icon, accessibilityDescription: nil); x.state = m.id == active ? .on : .off; menu.addItem(x)
        }
        menu.addItem(.separator())
        if active != nil { let o = NSMenuItem(title: "Turn Off", action: #selector(Handler.off), keyEquivalent: ""); o.target = handler; menu.addItem(o) }
        let e = NSMenuItem(title: "Edit Modes…", action: #selector(Handler.edit), keyEquivalent: ""); e.target = handler; menu.addItem(e)
        i.menu = menu
    }
    @MainActor final class Handler: NSObject {
        @objc func pick(_ s: NSMenuItem) { if let m = Modes.shared.list.first(where: { $0.id == s.representedObject as? String }) { Modes.shared.toggle(m) } }
        @objc func off() { Modes.shared.turnOff() }
        @objc func edit() { AppDelegate.shared.openWindow(.modes) }
    }
}

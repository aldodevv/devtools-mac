import AppKit
import Observation

/// Turns Bluetooth off when it is not needed and back on afterwards. Works on system events only, nothing polls.
@MainActor @Observable
final class Bluetooth {
    static let shared = Bluetooth()
    struct Options: Codable, Equatable { var lock = true, sleep = true, battery = true, level = 15.0, keepForInput = true, restore = true }
    struct Device: Identifiable, Equatable { let id: String, name: String, connected: Bool, input: Bool }
    enum Reason { case lock, sleep, battery }

    var options: Options = UserDefaults.standard.json("bluetooth", Options.self) ?? Options() { didSet { UserDefaults.standard.setJSON(options, "bluetooth") } }
    private(set) var on = false
    private(set) var devices: [Device] = []
    @ObservationIgnored private var reasons: Set<Reason> = []
    @ObservationIgnored private var offByUs = false
    @ObservationIgnored private var wasLow = false
    @ObservationIgnored private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    // Loaded on first use, so the framework costs nothing when this part is not installed.
    private static let lib = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY)
    /// macOS ends an app that touches Bluetooth without a reason in its Info.plist.
    static let usable = Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil
    static var power: Bool {
        get { usable && dlsym(lib, "IOBluetoothPreferenceGetControllerPowerState").map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self)() == 1 } ?? false }
        set { if usable, let f = dlsym(lib, "IOBluetoothPreferenceSetControllerPowerState") { unsafeBitCast(f, to: (@convention(c) (Int32) -> Void).self)(newValue ? 1 : 0) } }
    }

    func start() {
        guard tokens.isEmpty else { return }
        func on(_ c: NotificationCenter, _ n: Notification.Name, _ run: @escaping @MainActor () -> Void) {
            tokens.append((c, c.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { run() } }))
        }
        let d = DistributedNotificationCenter.default(), w = NSWorkspace.shared.notificationCenter
        on(d, .init("com.apple.screenIsLocked")) { let b = Bluetooth.shared; if b.options.lock { b.off(.lock) } }
        on(d, .init("com.apple.screenIsUnlocked")) { Bluetooth.shared.clear([.lock, .sleep]) }
        on(w, NSWorkspace.willSleepNotification) { let b = Bluetooth.shared; if b.options.sleep { b.off(.sleep) } }
        on(w, NSWorkspace.didWakeNotification) { Bluetooth.shared.clear([.sleep]) }
        PowerEvents.shared.add("bluetooth") { b, _ in Bluetooth.shared.power(b) }
        wasLow = false
    }
    func stop() {
        tokens.forEach { $0.0.removeObserver($0.1) }; tokens = []
        PowerEvents.shared.remove("bluetooth"); clear([.lock, .sleep, .battery])
    }
    private func power(_ b: Battery) {
        let low = options.battery && !b.plugged && Double(b.percent) <= options.level
        // Acts once when the level is crossed, so turning Bluetooth on by hand afterwards sticks.
        if low, !wasLow { off(.battery) } else if !low, wasLow { clear([.battery]) }
        wasLow = low
    }
    private func off(_ r: Reason) {
        if !reasons.isEmpty { reasons.insert(r); return }
        guard Self.power, !(options.keepForInput && list().contains { $0.connected && $0.input }) else { return }
        reasons = [r]; offByUs = true; Self.power = false; on = false
        if r == .battery { HUD.show("Bluetooth off to save battery", "battery.25percent") }
    }
    private func clear(_ r: Set<Reason>) {
        reasons.subtract(r)
        guard reasons.isEmpty, offByUs else { return }
        offByUs = false
        if options.restore { Self.power = true; on = true }
    }

    var inputConnected: Bool { list().contains { $0.connected && $0.input } }
    func refresh() { on = Self.power; devices = on ? list() : [] }
    func toggle() {
        Self.power.toggle(); offByUs = false; reasons = []
        HUD.show(Self.power ? "Bluetooth on" : "Bluetooth off", "dot.radiowaves.left.and.right")
        Task { try? await Task.sleep(for: .seconds(1.5)); refresh() }
        on.toggle()
    }
    private func list() -> [Device] {
        guard Self.usable, Self.lib != nil, let c = NSClassFromString("IOBluetoothDevice") as? NSObject.Type,
              let l = c.perform(Selector(("pairedDevices")))?.takeUnretainedValue() as? [NSObject] else { return [] }
        return l.map { d in
            let kind = (d.value(forKey: "deviceClassMajor") as? NSNumber)?.intValue ?? 0
            return Device(id: d.value(forKey: "addressString") as? String ?? "", name: d.value(forKey: "name") as? String ?? "Unnamed device", connected: d.perform(Selector(("isConnected"))) != nil, input: kind == 5)
        }.sorted { ($0.connected ? 0 : 1, $0.name) < ($1.connected ? 0 : 1, $1.name) }
    }
    func connect(_ id: String, _ yes: Bool) {
        Task.detached {
            guard let c = NSClassFromString("IOBluetoothDevice") as? NSObject.Type, let d = c.perform(Selector(("deviceWithAddressString:")), with: id)?.takeUnretainedValue() as? NSObject else { return }
            _ = d.perform(Selector((yes ? "openConnection" : "closeConnection")))
            try? await Task.sleep(for: .seconds(1)); await Bluetooth.shared.refresh()
        }
    }
}

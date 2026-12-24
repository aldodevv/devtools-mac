import AppKit
import CShim
import DevToolsCore
import Observation

/// Warns when an app drains the battery, then pauses it until the charger is connected.
/// Pausing freezes the app where it is: it uses no processor time and no unsaved work is lost.
@MainActor @Observable
final class BatteryGuard {
    static let shared = BatteryGuard()
    struct Options: Codable, Equatable { var limit = 4.0, seconds = 60.0, quit = false, always: [String] = [] }
    struct Alert: Equatable { enum Kind { case draining, opened }; let app: String, kind: Kind, rate: Double, until: Date? }
    struct Held: Codable, Equatable { var app: String, pids: [Int32], quit: Bool }

    var options: Options = UserDefaults.standard.json("guard", Options.self) ?? Options() {
        didSet { UserDefaults.standard.setJSON(options, "guard"); policy.limit = options.limit; policy.always = Set(options.always) }
    }
    private(set) var held: [Held] = [] { didSet { UserDefaults.standard.setJSON(held, "guard.held") } }
    private(set) var alert: Alert?
    @ObservationIgnored private var policy = BatteryGuardPolicy()
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false

    func start() {
        guard !running else { return }
        running = true
        policy.limit = options.limit; policy.always = Set(options.always)
        PowerEvents.shared.add("guard") { b, change in if change, b.plugged { BatteryGuard.shared.charged() } }
        let c = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            tokens.append(c.addObserver(forName: name, object: nil, queue: .main) { n in
                let p = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleURL?.path
                MainActor.assumeIsolated { if let p { BatteryGuard.shared.opened(p) } }
            })
        }
    }
    func stop() {
        guard running else { return }
        running = false
        tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }; tokens = []
        PowerEvents.shared.remove("guard"); close(); releaseAll()
    }
    /// If DevTools itself was killed, nothing may stay frozen.
    func recover() {
        for h in UserDefaults.standard.json("guard.held", [Held].self) ?? [] where !h.quit { wake(h) }
        held = []
    }

    func record(_ joules: [String: Double], seconds: Double, onBattery: Bool, capacityJoules: Double) {
        guard running, onBattery, alert == nil else { return }
        let apps = joules.filter { Self.mayHold($0.key) && !isHeld($0.key) }
        if case .warn(let app, let rate) = policy.check(joules: apps, seconds: seconds, capacityJoules: capacityJoules) { warn(app, rate) }
    }
    nonisolated static func mayHold(_ app: String) -> Bool {
        app.hasSuffix(".app") && !EnergyScope.isSystem(app) && app != Bundle.main.bundlePath && !app.hasSuffix("/DevTools.app")
    }
    func isHeld(_ app: String) -> Bool { held.contains { $0.app == app } }

    private func warn(_ app: String, _ rate: Double) {
        let end = Date.now.addingTimeInterval(options.seconds)
        alert = Alert(app: app, kind: .draining, rate: rate, until: end)
        timer = .scheduledTimer(withTimeInterval: options.seconds, repeats: false) { _ in MainActor.assumeIsolated { BatteryGuard.shared.hold() } }
        GuardPanel.show()
    }
    private func opened(_ app: String) {
        guard isHeld(app), alert == nil, !HardwareReader.battery().plugged else { return }
        alert = Alert(app: app, kind: .opened, rate: 0, until: nil); GuardPanel.show()
    }
    /// The countdown ended, or the user agreed.
    func hold() {
        guard let a = alert else { return }
        close()
        if a.kind == .opened { if held.first(where: { $0.app == a.app })?.quit == true { quit(a.app) } else { hide(a.app) }; return }
        policy.forget(a.app)
        let pids = Self.pids(a.app)
        guard !pids.isEmpty else { return }
        held.append(Held(app: a.app, pids: options.quit ? [] : pids, quit: options.quit))
        if options.quit { quit(a.app) } else { hide(a.app); pids.forEach { kill($0, SIGSTOP) } }
        HUD.show("\(EnergyTracker.name(a.app)) \(options.quit ? "closed" : "paused") until you charge", "battery.25percent")
    }
    /// "I understand": this app may use the battery until the next charge.
    func accept(always: Bool = false) {
        guard let a = alert else { return }
        close(); policy.accept(a.app)
        if always, !options.always.contains(a.app) { options.always.append(a.app) }
        release(a.app)
    }
    func release(_ app: String) {
        for h in held where h.app == app { wake(h) }
        held.removeAll { $0.app == app }
    }
    func resume(_ app: String) { policy.accept(app); release(app) }
    func releaseAll() { held.forEach(wake); held = [] }
    private func charged() {
        let names = held.filter { !$0.quit }.map { EnergyTracker.name($0.app) }
        close(); releaseAll(); policy.charged()
        if !names.isEmpty { HUD.show("Resumed \(names.joined(separator: ", "))", "bolt.fill") }
    }
    private func close() { timer?.invalidate(); timer = nil; alert = nil; GuardPanel.close() }

    private func hide(_ app: String) { running(app).forEach { $0.hide() } }
    private func running(_ app: String) -> [NSRunningApplication] { NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == app } }
    private func quit(_ app: String) {
        running(app).forEach { $0.terminate() }
        // Time to answer "Save changes?" before it is forced.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { MainActor.assumeIsolated { if BatteryGuard.shared.isHeld(app) { BatteryGuard.shared.running(app).forEach { $0.forceTerminate() } } } }
    }
    private func wake(_ h: Held) {
        // A number may belong to another program by now. Continuing a running program does nothing, so this is safe.
        for p in h.pids + Self.pids(h.app) where Self.owner(p) == h.app { kill(p, SIGCONT) }
    }
    nonisolated static func owner(_ pid: Int32) -> String? { ProcReader.bundle(ProcReader.path(dt_responsible_pid(pid))) ?? ProcReader.bundle(ProcReader.path(pid)) }
    nonisolated static func pids(_ app: String) -> [Int32] {
        var b = [Int32](repeating: 0, count: 4096)
        let n = Int(proc_listallpids(&b, Int32(b.count * 4)))
        return b.prefix(max(0, n)).filter { $0 > 1 && $0 != getpid() && owner($0) == app }
    }
    #if DEBUG
    func debugAlert(_ app: String) { alert = Alert(app: app, kind: .draining, rate: 11.4, until: .now.addingTimeInterval(48)) }
    func debugHold(_ app: String) { alert = Alert(app: app, kind: .draining, rate: 9, until: nil); hold() }
    #endif
}

import DevToolsCore
import Foundation
import Observation
import ServiceManagement

@MainActor @Observable
final class FanController {
    static let shared = FanController()
    enum Choice: String, CaseIterable, Identifiable { case auto = "macOS", cool = "Auto cool", manual = "Manual", curve = "Curve"; var id: String { rawValue } }
    enum Helper { case off, waiting, ready }

    /// What the user picked is remembered. What an error changes is not.
    var choice: Choice = .auto { didSet { if choice != oldValue { if !falling { UserDefaults.standard.set(choice.rawValue, forKey: "fan.choice") }; send() } } }
    @ObservationIgnored private var falling = false
    private func fallBack(_ message: String?) { falling = true; choice = .auto; falling = false; if let message { error = message } }
    var percent: Double = UserDefaults.standard.object(forKey: "fan.percent") as? Double ?? 40
    /// "Auto cool" starts at this average CPU temperature, with at least this speed.
    var above: Double = UserDefaults.standard.object(forKey: "fan.above") as? Double ?? 75
    var power: Double = UserDefaults.standard.object(forKey: "fan.power") as? Double ?? 80
    var curve: [FanPoint] = UserDefaults.standard.json("fan.curve", [FanPoint].self) ?? FanPolicy.defaultCurve
    private(set) var helper = Helper.off
    private(set) var error: String?
    private(set) var working = false

    @ObservationIgnored private var connection: NSXPCConnection?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let service = SMAppService.daemon(plistName: "\(AppID.fanHelper).plist")

    func refresh() {
        helper = switch service.status { case .enabled: .ready; case .requiresApproval: .waiting; default: .off }
    }
    /// The last mode comes back after DevTools or the Mac restarts. Without one, "Auto cool" is on.
    func resume() {
        refresh()
        guard helper == .ready, choice == .auto else { return }
        choice = UserDefaults.standard.string(forKey: "fan.choice").flatMap(Choice.init) ?? .cool
    }
    /// Called while the CPU is hot. If the fan is not doing what was asked, asks again.
    func ensure(cpu: Double, fan: FanReading?) {
        guard !working else { return }
        if choice == .auto { return resume() }
        guard choice == .cool, cpu >= above, let fan, fan.rpm < fan.min + (fan.max - fan.min) * 0.3 else { return }
        send()
    }
    func enable() {
        error = nil
        do { try service.register() } catch { self.error = service.status == .requiresApproval ? nil : error.localizedDescription }
        refresh()
        if helper == .waiting { SMAppService.openSystemSettingsLoginItems() }
    }
    func disable() async {
        fallBack(nil)
        disconnect()
        try? await service.unregister()
        refresh()
    }
    /// Call when a slider is released, not for every step.
    func commit() {
        let d = UserDefaults.standard
        d.setJSON(curve, "fan.curve"); d.set(percent, forKey: "fan.percent"); d.set(above, forKey: "fan.above"); d.set(power, forKey: "fan.power")
        if choice != .auto { send() }
    }

    private func send() {
        refresh()
        guard helper == .ready else { if choice != .auto { fallBack(nil) }; return }
        error = nil
        generation += 1
        let mine = generation
        let mode: FanMode = switch choice { case .auto: .automatic; case .manual: .manual(percent: percent); case .curve: .curve(curve); case .cool: .cool(above: above, percent: power) }
        if mode == .automatic, connection == nil { return }
        let c = connection ?? connect()
        working = true
        let done: @Sendable (String?) -> Void = { message in
            Task { @MainActor in
                let me = FanController.shared
                guard mine == me.generation else { return }
                me.working = false
                if let message { me.fallBack(message) }
                // Dropping the connection makes the helper exit, so nothing root keeps running.
                if me.choice == .auto { me.disconnect() }
            }
        }
        let proxy = c.remoteObjectProxyWithErrorHandler { done($0.localizedDescription) } as? FanHelperProtocol
        proxy?.apply((try? JSONEncoder().encode(mode)) ?? Data(), reply: done)
    }
    private func connect() -> NSXPCConnection {
        let c = NSXPCConnection(machServiceName: AppID.fanHelper, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: FanHelperProtocol.self)
        c.interruptionHandler = {
            Task { @MainActor in
                let me = FanController.shared
                guard me.choice != .auto else { return }
                me.disconnect(); me.fallBack("The fan helper stopped. macOS controls the fan again.")
            }
        }
        c.resume(); connection = c
        return c
    }
    private func disconnect() { connection?.invalidate(); connection = nil }
}

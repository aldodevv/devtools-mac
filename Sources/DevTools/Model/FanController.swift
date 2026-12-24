import DevToolsCore
import Foundation
import Observation
import ServiceManagement

@MainActor @Observable
final class FanController {
    static let shared = FanController()
    enum Choice: String, CaseIterable, Identifiable { case auto = "Automatic", manual = "Manual", curve = "Curve"; var id: String { rawValue } }
    enum Helper { case off, waiting, ready }

    var choice: Choice = .auto { didSet { if choice != oldValue { send() } } }
    var percent = 40.0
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
    func enable() {
        error = nil
        do { try service.register() } catch { self.error = service.status == .requiresApproval ? nil : error.localizedDescription }
        refresh()
        if helper == .waiting { SMAppService.openSystemSettingsLoginItems() }
    }
    func disable() async {
        choice = .auto
        disconnect()
        try? await service.unregister()
        refresh()
    }
    /// Call when a slider is released, not for every step.
    func commit() {
        UserDefaults.standard.setJSON(curve, "fan.curve")
        if choice != .auto { send() }
    }

    private func send() {
        refresh()
        guard helper == .ready else { if choice != .auto { choice = .auto }; return }
        error = nil
        generation += 1
        let mine = generation
        let mode: FanMode = switch choice { case .auto: .automatic; case .manual: .manual(percent: percent); case .curve: .curve(curve) }
        if mode == .automatic, connection == nil { return }
        let c = connection ?? connect()
        working = true
        let done: @Sendable (String?) -> Void = { message in
            Task { @MainActor in
                let me = FanController.shared
                guard mine == me.generation else { return }
                me.working = false
                if let message { me.choice = .auto; me.error = message }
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
                me.disconnect(); me.choice = .auto; me.error = "The fan helper stopped. The fan is back on automatic."
            }
        }
        c.resume(); connection = c
        return c
    }
    private func disconnect() { connection?.invalidate(); connection = nil }
}

// Root helper. Its only ability is to set fan speed inside the hardware's own range.
// It hands control back to macOS whenever the app disconnects, quits or crashes.
import CShim
import DevToolsCore
import Foundation
import os
import Security

let log = Logger(subsystem: AppID.fanHelper, category: "fan")

func key(_ name: String) -> dt_smc_key? {
    var k = dt_smc_key()
    return dt_smc_lookup(name, &k) ? k : nil
}
func read(_ k: dt_smc_key) -> Double? {
    var k = k, v = 0.0
    return dt_smc_read(&k, &v) ? v : nil
}
func write(_ k: dt_smc_key, _ v: Double) -> Bool { var k = k; return dt_smc_write(&k, v) }

final class Fans {
    struct Fan { let mode, target: dt_smc_key; let min, max: Double }
    let queue = DispatchQueue(label: "fans")
    private let marker = "/var/run/\(AppID.fanHelper).active"
    private let fans: [Fan]
    private let sensors: [dt_smc_key]
    private let unlock = key("Ftst")
    private var mode = FanMode.automatic
    private var timer: DispatchSourceTimer?
    private var smooth: Double?
    private var gate = CoolGate()
    private var retryAt = 0.0

    init() {
        let count = key("FNum").flatMap(read).map(Int.init) ?? 0
        fans = (0..<count).compactMap { i in
            guard let m = key("F\(i)Md") ?? key("F\(i)md"), let t = key("F\(i)Tg"),
                  let lo = key("F\(i)Mn").flatMap(read), let hi = key("F\(i)Mx").flatMap(read), hi > lo, lo > 0 else { return nil }
            return Fan(mode: m, target: t, min: lo, max: hi)
        }
        var list = [dt_smc_key](repeating: dt_smc_key(), count: 1024)
        let n = Int(dt_smc_list(CChar(UInt8(ascii: "T")), &list, 1024))
        sensors = list.prefix(n).filter { k in
            let c = (UInt8(truncatingIfNeeded: k.code >> 16))
            return (c == UInt8(ascii: "p") || c == UInt8(ascii: "e")) && (read(k).map { $0 > 10 && $0 < 130 } ?? false)
        }
        // A marker left behind means the previous helper died while it held the fans.
        if FileManager.default.fileExists(atPath: marker) { restore() }
    }

    func set(_ new: FanMode) -> String? {
        guard !fans.isEmpty else { return "This Mac has no controllable fan." }
        if case .cool = new, case .cool = mode {} else { release(); gate = CoolGate() }
        mode = new
        if new == .automatic { restore(); return nil }
        guard !sensors.isEmpty else { mode = .automatic; return "No temperature sensor could be read." }
        guard tick() else { restore(); return "macOS did not release the fan. It stays on automatic." }
        if timer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 3, repeating: 3, leeway: .milliseconds(500))
            t.setEventHandler { [weak self] in self?.step() }
            t.resume(); timer = t
        }
        return nil
    }

    /// One failed reading or write, for example while the Mac wakes, must not end cooling for good:
    /// macOS gets the fan back for a moment, then this tries again.
    private func step() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= retryAt, !tick() else { return }
        log.error("could not control the fan, trying again in 15 seconds")
        release(); smooth = nil; retryAt = now + 15
    }

    private func tick() -> Bool {
        let t = sensors.compactMap(read).filter { $0 > 10 && $0 < 130 }
        guard !t.isEmpty else { return false }
        let avg = t.reduce(0, +) / Double(t.count)
        smooth = smooth.map { $0 * 0.7 + avg * 0.3 } ?? avg
        if case .cool(let above, _) = mode {
            let was = gate.on
            let on = gate.update(average: avg, smooth: smooth!, hottest: t.max()!, above: above, now: ProcessInfo.processInfo.systemUptime)
            if on != was { log.notice("cooling \(on ? "on" : "off", privacy: .public) at \(Int(avg)) degrees") }
            guard on else { if was { release() }; return true }
        }
        if !FileManager.default.fileExists(atPath: marker) { FileManager.default.createFile(atPath: marker, contents: nil) }
        for f in fans {
            guard let rpm = FanPolicy.targetRPM(mode: mode, average: smooth!, hottest: t.max()!, min: f.min, max: f.max),
                  takeOver(f), write(f.target, rpm) else { return false }
        }
        return true
    }

    /// Recent chips refuse manual mode until the diagnostic flag is set, and need a few seconds to let go.
    private func takeOver(_ f: Fan) -> Bool {
        if read(f.mode) == 1 { return true }
        if write(f.mode, 1), read(f.mode) == 1 { return true }
        guard let unlock, write(unlock, 1) else { return false }
        for _ in 0..<80 {
            if write(f.mode, 1), read(f.mode) == 1 { return true }
            usleep(100_000)
        }
        return false
    }

    func restore() {
        mode = .automatic; smooth = nil; retryAt = 0
        timer?.cancel(); timer = nil
        release()
    }
    /// Gives the fans back to macOS. The mode stays, so "cool" can take them again later.
    private func release() {
        // No marker means we never took the fans, and another tool may hold them.
        guard FileManager.default.fileExists(atPath: marker) else { return }
        var ok = true
        for f in fans { ok = write(f.mode, 0) && ok }
        if let unlock { ok = write(unlock, 0) && ok }
        // Keep the marker if a write failed, so the next launch tries again.
        if ok { try? FileManager.default.removeItem(atPath: marker) }
    }
}

final class Service: NSObject, NSXPCListenerDelegate, FanHelperProtocol {
    let fans = Fans()
    private var clients = 0

    func apply(_ data: Data, reply: @escaping (String?) -> Void) {
        guard data.count < 4096, let mode = try? JSONDecoder().decode(FanMode.self, from: data) else { return reply("Invalid request.") }
        fans.queue.async { reply(self.fans.set(mode)) }
    }

    func listener(_ l: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        c.exportedInterface = NSXPCInterface(with: FanHelperProtocol.self)
        c.exportedObject = self
        fans.queue.async { self.clients += 1 }
        c.invalidationHandler = { [weak self] in
            guard let self else { return }
            fans.queue.async {
                self.clients -= 1
                guard self.clients == 0 else { return }
                self.fans.restore()
                exit(0) // launchd starts it again on the next connection
            }
        }
        c.resume()
        return true
    }
}

func ownTeam() -> String? {
    var code: SecCode?, stat: SecStaticCode?, info: CFDictionary?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
          SecCodeCopyStaticCode(code, [], &stat) == errSecSuccess, let stat,
          SecCodeCopySigningInformation(stat, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
    return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
}

#if DEBUG
// Without root every write is refused, which shows that a failure is retried.
if CommandLine.arguments.contains("--retrytest") {
    let f = Fans(); f.queue.async { print("set:", f.set(.cool(above: 30, percent: 80)) ?? "ok") }
    RunLoop.main.run(until: .now + 42); exit(0)
}
#endif

// Without a team there is no way to tell our app from any other caller, so refuse to run.
guard let team = ownTeam(), team.allSatisfy({ $0.isLetter || $0.isNumber }) else {
    FileHandle.standardError.write(Data("fan helper: not signed with a team, refusing to serve\n".utf8))
    exit(1)
}
let service = Service()
let listener = NSXPCListener(machServiceName: AppID.fanHelper)
listener.setConnectionCodeSigningRequirement("anchor apple generic and identifier \"\(AppID.app)\" and certificate leaf[subject.OU] = \"\(team)\"")
listener.delegate = service

signal(SIGTERM, SIG_IGN)
let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: service.fans.queue)
term.setEventHandler { service.fans.restore(); exit(0) }
term.resume()
listener.resume()
RunLoop.main.run()

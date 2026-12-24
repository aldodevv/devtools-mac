import AppKit
import CShim
import DevToolsCore
import Observation

struct ProcRow: Identifiable, Equatable {
    var id: Int32 { pid }
    let pid: Int32, name: String, app: String, path: String
    var cpu = 0.0, memory: UInt64 = 0, milliwatts = 0.0
}

/// Turns raw process counters into per-app numbers.
final class ProcReader {
    private struct Seen { var usage: dt_proc_usage; let name, app, path: String }
    private var seen: [Int32: Seen] = [:]
    private var last: UInt64 = 0

    static func path(_ pid: Int32) -> String {
        var b = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &b, 4096) > 0 ? String(cString: b) : ""
    }
    /// Outermost .app bundle, so helpers count towards the app the user knows.
    static func bundle(_ path: String) -> String? {
        path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
    }

    /// Changes since the previous call. The first call only sets the baseline.
    func sample() -> (rows: [ProcRow], joules: [String: Double]) {
        var pids = [Int32](repeating: 0, count: 4096)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * 4)))
        let now = DispatchTime.now().uptimeNanoseconds, dt = Double(now - last)
        let first = last == 0
        last = now
        var rows: [ProcRow] = [], joules: [String: Double] = [:], alive = Set<Int32>()
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var u = dt_proc_usage()
            guard dt_proc_read(pid, &u) else { continue }
            alive.insert(pid)
            let old = seen[pid].flatMap { $0.usage.start == u.start ? $0 : nil }
            let me: Seen
            if var o = old { o.usage = u; me = o } else {
                let p = Self.path(pid), own = Self.bundle(p)
                let app = Self.bundle(Self.path(dt_responsible_pid(pid))) ?? own ?? p
                me = Seen(usage: u, name: (p as NSString).lastPathComponent, app: app, path: p)
            }
            seen[pid] = me
            var row = ProcRow(pid: pid, name: me.name, app: me.app, path: me.path, memory: u.footprint)
            // A process that started since the last pass is counted from zero.
            let e0 = old?.usage.energy_nj ?? 0, c0 = old?.usage.cpu_ns ?? 0
            if !first, u.energy_nj >= e0, u.cpu_ns >= c0 {
                let nj = Double(u.energy_nj - e0)
                row.cpu = Double(u.cpu_ns - c0) / dt * 100
                row.milliwatts = nj / dt * 1000
                if !me.app.isEmpty { joules[me.app, default: 0] += nj / 1e9 }
            }
            rows.append(row)
        }
        seen = seen.filter { alive.contains($0.key) }
        return (rows, joules)
    }
}

@MainActor @Observable
final class EnergyTracker {
    static let shared = EnergyTracker()
    private(set) var ledger = EnergyLedger()
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private let queue = DispatchQueue(label: "energy", qos: .utility)
    @ObservationIgnored private var unsaved = 0
    private static let file = URL.applicationSupportDirectory.appending(path: "DevTools/energy.json")

    func update() { Features.shared[.energy] || Features.shared[.batteryGuard] ? start() : stop() }
    private func start() {
        guard timer == nil else { return }
        if let d = try? Data(contentsOf: Self.file), let l = try? JSONDecoder().decode(EnergyLedger.self, from: d) { ledger = l }
        let reader = ProcReader()
        var last: UInt64 = 0
        let t = DispatchSource.makeTimerSource(queue: queue)
        // Counters accumulate in the kernel, so one relaxed pass a minute misses very little.
        t.schedule(deadline: .now(), repeating: 60, leeway: .seconds(20))
        t.setEventHandler {
            let j = reader.sample().joules, b = HardwareReader.battery(), now = DispatchTime.now().uptimeNanoseconds, dt = last == 0 ? 0 : Double(now - last) / 1e9
            last = now
            Task { @MainActor in EnergyTracker.shared.record(j, dt, b) }
        }
        t.resume(); timer = t
    }
    private func stop() { timer?.cancel(); timer = nil; save() }
    func erase() { ledger = EnergyLedger(); unsaved = 0; try? FileManager.default.removeItem(at: Self.file) }
    private func record(_ j: [String: Double], _ seconds: Double, _ b: Battery) {
        guard timer != nil, !j.isEmpty else { return }
        BatteryGuard.shared.record(j, seconds: seconds, onBattery: !b.plugged, capacityJoules: (b.capacityWh ?? 0) * 3600)
        guard Features.shared[.energy] else { return }
        ledger.add(j, onBattery: !b.plugged)
        unsaved += 1
        if unsaved >= 15 { save() }
    }
    #if DEBUG
    func debugAdd(_ j: [String: Double]) { ledger.add(j, onBattery: false) }
    #endif
    func save() {
        guard unsaved > 0 else { return }
        unsaved = 0
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(ledger).write(to: Self.file, options: .atomic)
    }
    nonisolated static func name(_ key: String) -> String {
        let n = (key as NSString).lastPathComponent
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }
}

@MainActor @Observable
final class ProcessStore {
    var rows: [ProcRow] = []
    var ports: [ListeningPort] = []
    var message: String?
    @ObservationIgnored private let reader = ProcReader()
    @ObservationIgnored private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        let reader = reader
        task = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                if Sampler.shared.hidden, !first { try? await Task.sleep(for: .seconds(3), tolerance: .seconds(1)); continue }
                let r = await Task.detached(priority: .utility) { reader.sample().rows }.value
                if Task.isCancelled { return }
                self?.rows = r
                try? await Task.sleep(for: .seconds(first ? 1 : 3), tolerance: .seconds(0.5)); first = false
            }
        }
    }
    func stop() { task?.cancel(); task = nil }
    func loadPorts() async {
        ports = PortParser.parse(await Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]).output)
    }
    func end(_ pid: Int32, name: String, force: Bool) {
        // The pid may have been reused while the dialog was open.
        let now = (ProcReader.path(pid) as NSString).lastPathComponent
        guard now == name || now.hasPrefix(name) else { message = "\(name) has already quit."; return }
        message = kill(pid, force ? SIGKILL : SIGTERM) == 0 ? nil : "\(name): \(String(cString: strerror(errno)))"
        rows.removeAll { $0.pid == pid && message == nil }
    }
}

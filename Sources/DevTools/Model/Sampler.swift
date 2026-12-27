import CShim
import Foundation
import IOKit
import IOKit.ps
import Observation

struct Battery: Equatable {
    var percent = 0, charging = false, plugged = false, minutes: Int?
    var cycles: Int?, health: Double?, watts: Double?, capacityWh: Double?
}

/// macOS smooths this number itself, so it is read from macOS and not calculated from the sensors. Once a day is enough.
@MainActor
enum BatteryHealth {
    nonisolated static var percent: Double? { let v = UserDefaults.standard.double(forKey: "health.value"); return v > 0 ? v : nil }
    private static var busy = false
    static func refresh() {
        let day = Int(Date.now.timeIntervalSince1970 / 86400), d = UserDefaults.standard
        guard !busy, d.integer(forKey: "health.day") != day || percent == nil else { return }
        busy = true
        Task {
            let r = await Shell.run("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"], timeout: 20); busy = false
            guard let j = try? JSONSerialization.jsonObject(with: Data(r.output.utf8)) as? [String: Any], let l = j["SPPowerDataType"] as? [[String: Any]],
                  let s = l.lazy.compactMap({ ($0["sppower_battery_health_info"] as? [String: Any])?["sppower_battery_health_maximum_capacity"] as? String }).first, let v = Double(s.filter(\.isNumber)) else { return }
            d.set(v, forKey: "health.value"); d.set(day, forKey: "health.day")
        }
    }
}

struct FanReading: Identifiable, Equatable { let id: Int; var rpm, min, max: Double }

struct Sensor: Identifiable, Equatable { let id: String; var value: Double }

/// Reads hardware only while something on screen shows it.
@MainActor @Observable
final class Sampler {
    static let shared = Sampler()
    private(set) var cpu = 0.0
    private(set) var cores: [Double] = []
    private(set) var gpu = 0.0
    private(set) var memUsed: UInt64 = 0
    let memTotal = ProcessInfo.processInfo.physicalMemory
    private(set) var netIn = 0.0
    private(set) var netOut = 0.0
    private(set) var diskRead = 0.0
    private(set) var diskWrite = 0.0
    private(set) var cpuTemp: Double?
    private(set) var gpuTemp: Double?
    private(set) var hottest: Double?
    private(set) var batteryTemp: Double?
    private(set) var ssdTemp: Double?
    private(set) var fans: [FanReading] = []
    private(set) var watts: Double?
    private(set) var battery = Battery()
    private(set) var cpuHistory: [Double] = []
    private(set) var tempHistory: [Double] = []
    private(set) var gpuHistory: [Double] = []
    private(set) var netHistory: [Double] = []

    @ObservationIgnored private var users = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var busy = false
    /// True while the main window is fully covered or minimized and nothing else shows live numbers.
    @ObservationIgnored var hidden = false
    @ObservationIgnored let reader = HardwareReader()

    func begin() {
        users += 1
        guard users == 1 else { return }
        BatteryHealth.refresh()
        tick()
        let t = Timer(timeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { Sampler.shared.tick() } }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common); timer = t
    }
    func end() {
        users = max(0, users - 1)
        if users == 0 { timer?.invalidate(); timer = nil }
    }
    func refreshBattery() { battery = HardwareReader.battery() }

    private func tick() {
        guard !busy, !hidden || IslandModel.shared.expanded || AppDelegate.shared.panelOpen else { return }
        busy = true
        Task {
            let s = await reader.read()
            busy = false
            cpu = s.cpu; cores = s.cores; gpu = s.gpu; memUsed = s.mem
            netIn = s.netIn; netOut = s.netOut; diskRead = s.diskRead; diskWrite = s.diskWrite
            cpuTemp = s.cpuTemp; gpuTemp = s.gpuTemp; hottest = s.hottest; batteryTemp = s.batteryTemp; ssdTemp = s.ssdTemp
            fans = s.fans; watts = s.watts; battery = s.battery
            push(&cpuHistory, s.cpu); push(&gpuHistory, s.gpu); push(&netHistory, s.netIn + s.netOut)
            if let t = s.cpuTemp { push(&tempHistory, t) }
        }
    }
    private func push(_ a: inout [Double], _ v: Double) { a.append(v); if a.count > 60 { a.removeFirst() } }
}

actor HardwareReader {
    struct Snapshot: Sendable {
        var cpu = 0.0, cores: [Double] = [], gpu = 0.0, mem: UInt64 = 0
        var netIn = 0.0, netOut = 0.0, diskRead = 0.0, diskWrite = 0.0
        var cpuTemp, gpuTemp, hottest, batteryTemp, ssdTemp, watts: Double?
        var fans: [FanReading] = [], battery = Battery()
    }
    private var ticks: [(busy: UInt64, total: UInt64)] = []
    private var last: (date: Date, net: (UInt64, UInt64), disk: (UInt64, UInt64))?
    private var cpuKeys: [dt_smc_key] = [], gpuKeys: [dt_smc_key] = [], ready = false
    private var fanKeys: [(rpm: dt_smc_key, min: Double, max: Double)] = []
    private var power: dt_smc_key?, batt: dt_smc_key?, ssd: dt_smc_key?

    private static func key(_ n: String) -> dt_smc_key? { var k = dt_smc_key(); return dt_smc_lookup(n, &k) ? k : nil }
    private static func value(_ k: dt_smc_key?) -> Double? {
        guard var k else { return nil }
        var v = 0.0
        return dt_smc_read(&k, &v) ? v : nil
    }
    private static func temps(_ keys: [dt_smc_key]) -> [Double] { keys.compactMap(value).filter { $0 > 10 && $0 < 130 } }

    private func prepare() {
        guard !ready else { return }
        ready = true
        var list = [dt_smc_key](repeating: dt_smc_key(), count: 1024)
        let n = Int(dt_smc_list(CChar(UInt8(ascii: "T")), &list, 1024))
        for k in list.prefix(n) {
            // Sleeping GPU sensors read 0 now and come alive later, so filter when reading, not here.
            guard Self.value(k) != nil else { continue }
            switch UInt8(truncatingIfNeeded: k.code >> 16) {
            case UInt8(ascii: "p"), UInt8(ascii: "e"): cpuKeys.append(k)
            case UInt8(ascii: "g"): gpuKeys.append(k)
            default: break
            }
        }
        for i in 0..<Int(Self.value(Self.key("FNum")) ?? 0) {
            if let r = Self.key("F\(i)Ac") {
                fanKeys.append((r, Self.value(Self.key("F\(i)Mn")) ?? 0, Self.value(Self.key("F\(i)Mx")) ?? 0))
            }
        }
        power = Self.key("PSTR"); batt = Self.key("TB0T"); ssd = Self.key("TH0x")
    }

    func fans() -> [FanReading] {
        prepare()
        return fanKeys.enumerated().map { FanReading(id: $0.offset, rpm: Self.value($0.element.rpm) ?? 0, min: $0.element.min, max: $0.element.max) }
    }
    /// Just the CPU temperature, for the menu bar.
    func temperature() -> Double? {
        prepare()
        let c = Self.temps(cpuKeys)
        return c.isEmpty ? nil : c.reduce(0, +) / Double(c.count)
    }

    func read() -> Snapshot {
        prepare()
        var s = Snapshot()
        readCPU(&s)
        s.mem = Self.memory(); s.gpu = Self.gpuLoad()
        let now = Date(), net = Self.network(), disk = Self.disk()
        if let l = last {
            let dt = max(0.1, now.timeIntervalSince(l.date))
            func rate(_ a: UInt64, _ b: UInt64) -> Double { a >= b ? Double(a - b) / dt : 0 }
            s.netIn = rate(net.0, l.net.0); s.netOut = rate(net.1, l.net.1)
            s.diskRead = rate(disk.0, l.disk.0); s.diskWrite = rate(disk.1, l.disk.1)
        }
        last = (now, net, disk)
        let c = Self.temps(cpuKeys), g = Self.temps(gpuKeys)
        if !c.isEmpty { s.cpuTemp = c.reduce(0, +) / Double(c.count) }
        if !g.isEmpty { s.gpuTemp = g.reduce(0, +) / Double(g.count) }
        s.hottest = (c + g).max()
        s.batteryTemp = Self.value(batt); s.ssdTemp = Self.value(ssd); s.watts = Self.value(power)
        s.fans = fans()
        s.battery = Self.battery()
        return s
    }

    private func readCPU(_ s: inout Snapshot) {
        var count: natural_t = 0, info: processor_info_array_t?, size: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &size) == KERN_SUCCESS, let info else { return }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(size) * MemoryLayout<integer_t>.stride)) }
        let new: [(busy: UInt64, total: UInt64)] = (0..<Int(count)).map { i in
            let t = (0..<Int(CPU_STATE_MAX)).map { UInt64(UInt32(bitPattern: info[i * Int(CPU_STATE_MAX) + $0])) }
            let total = t.reduce(0, +)
            return (total - t[Int(CPU_STATE_IDLE)], total)
        }
        if ticks.count == new.count {
            var busy = 0.0, total = 0.0
            s.cores = zip(new, ticks).map { n, o in
                guard n.total > o.total, n.busy >= o.busy else { return 0 }
                let b = Double(n.busy - o.busy), t = Double(n.total - o.total)
                busy += b; total += t
                return b / t * 100
            }
            s.cpu = total > 0 ? busy / total * 100 : 0
        }
        ticks = new
    }

    private static func memory() -> UInt64 {
        var v = vm_statistics64(), n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &v) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) } }
        guard r == KERN_SUCCESS else { return 0 }
        // Same sum as Activity Monitor: app memory + wired + compressed.
        let app = UInt64(v.internal_page_count) - min(UInt64(v.internal_page_count), UInt64(v.purgeable_count))
        return (app + UInt64(v.wire_count) + UInt64(v.compressor_page_count)) * UInt64(vm_kernel_page_size)
    }

    private static func properties(_ cls: String, _ body: ([String: Any]) -> Void) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(it) }
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            let key = cls == "IOAccelerator" ? "PerformanceStatistics" : "Statistics"
            if let d = IORegistryEntryCreateCFProperty(e, key as CFString, nil, 0)?.takeRetainedValue() as? [String: Any] { body(d) }
        }
    }
    private static func gpuLoad() -> Double {
        var v = 0.0
        properties("IOAccelerator") { v = max(v, ($0["Device Utilization %"] as? NSNumber)?.doubleValue ?? 0) }
        return v
    }
    private static func disk() -> (UInt64, UInt64) {
        var r: UInt64 = 0, w: UInt64 = 0
        properties("IOBlockStorageDriver") {
            r += ($0["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0; w += ($0["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (r, w)
    }
    private static func network() -> (UInt64, UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0], len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0 else { return (0, 0) }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return (0, 0) }
        var i: UInt64 = 0, o: UInt64 = 0, at = 0
        buf.withUnsafeBytes { p in
            while at + MemoryLayout<if_msghdr>.size <= len {
                let h = p.loadUnaligned(fromByteOffset: at, as: if_msghdr.self)
                guard h.ifm_msglen > 0 else { break }
                if Int32(h.ifm_type) == RTM_IFINFO2, at + MemoryLayout<if_msghdr2>.size <= len {
                    let m = p.loadUnaligned(fromByteOffset: at, as: if_msghdr2.self)
                    // Physical Ethernet and Wi-Fi only, so VPN traffic is not counted twice.
                    if m.ifm_data.ifi_type == UInt8(IFT_ETHER) { i += m.ifm_data.ifi_ibytes; o += m.ifm_data.ifi_obytes }
                }
                at += Int(h.ifm_msglen)
            }
        }
        return (i, o)
    }

    static func battery() -> Battery {
        var b = Battery()
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        for s in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
            guard let d = IOPSGetPowerSourceDescription(info, s)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            b.percent = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            b.charging = d[kIOPSIsChargingKey] as? Bool ?? false
            b.plugged = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let m = d[b.charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
            b.minutes = m > 0 ? m : nil
        }
        let e = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard e != 0 else { return b }
        defer { IOObjectRelease(e) }
        func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(e, k as CFString, nil, 0)?.takeRetainedValue() }
        let data = prop("BatteryData") as? [String: Any] ?? [:]
        func number(_ keys: String...) -> Double? {
            for k in keys { if let v = (prop(k) ?? data[k]) as? NSNumber, v.doubleValue > 0 { return v.doubleValue } }
            return nil
        }
        b.cycles = number("CycleCount").map { Int($0) }
        let full = number("NominalChargeCapacity", "AppleRawMaxCapacity")
        b.health = BatteryHealth.percent
        if let mv = number("Voltage", "AppleRawBatteryVoltage") {
            if let full { b.capacityWh = full * mv / 1_000_000 }
            if let ma = (prop("InstantAmperage") ?? prop("Amperage")) as? NSNumber {
                b.watts = Double(Int64(truncatingIfNeeded: ma.int64Value)) * mv / 1_000_000
            }
        }
        return b
    }
}

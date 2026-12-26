import AppKit
import AudioToolbox
import CoreAudio
import CShim
import Observation

struct AudioDevice: Identifiable, Hashable { let id: AudioObjectID, uid: String, name: String, output: Bool, input: Bool, builtIn: Bool }

/// Thin wrappers over Core Audio properties.
enum CA {
    static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain) }
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static func get<T>(_ o: AudioObjectID, _ a: AudioObjectPropertyAddress, _ start: T) -> T? {
        var a = a, v = start, n = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(o, &a, 0, nil, &n, $0) } == noErr ? v : nil
    }
    @discardableResult static func set<T>(_ o: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: T) -> Bool {
        var a = a, v = v
        return withUnsafePointer(to: &v) { AudioObjectSetPropertyData(o, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0) } == noErr
    }
    static func list(_ o: AudioObjectID, _ a: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var a = a, n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(o, &a, 0, nil, &n) == noErr, n > 0 else { return [] }
        var v = [AudioObjectID](repeating: 0, count: Int(n) / 4)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr ? Array(v.prefix(Int(n) / 4)) : []
    }
    static func string(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = address(s), v: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(o, &a, 0, nil, &n, $0) } == noErr ? v?.takeRetainedValue() as String? : nil
    }
    static func channels(_ o: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        var a = address(kAudioDevicePropertyStreams, scope), n: UInt32 = 0
        return AudioObjectGetPropertyDataSize(o, &a, 0, nil, &n) == noErr && n > 0
    }
}

/// Plays one app's sound at its own volume. It exists only while that volume differs from normal.
final class AppTap {
    private var tap = AudioObjectID(0), device = AudioObjectID(0), proc: AudioDeviceIOProcID?
    private let gain: UnsafeMutablePointer<Float>
    let processes: [AudioObjectID], output: String

    init?(processes: [AudioObjectID], output: String, volume: Double) {
        self.processes = processes; self.output = output
        gain = .allocate(capacity: 1); gain.initialize(to: Float(volume))
        let d = CATapDescription(stereoMixdownOfProcesses: processes)
        d.uuid = UUID(); d.muteBehavior = .mutedWhenTapped; d.isPrivate = true; d.name = "DevTools"
        guard AudioHardwareCreateProcessTap(d, &tap) == noErr else { return nil }
        let info: [String: Any] = [
            kAudioAggregateDeviceNameKey: "DevTools mixer", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: output, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        guard AudioHardwareCreateAggregateDevice(info as CFDictionary, &device) == noErr else { return nil }
        let gain = gain
        let made = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, _, out, _ in
            // Real-time thread: no locks, no allocation.
            let i = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)), o = UnsafeMutableAudioBufferListPointer(out)
            for b in o { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
            // Inputs of the device itself come first, the tap comes last.
            guard let src = i.last, let s = src.mData?.assumingMemoryBound(to: Float.self), src.mNumberChannels > 0 else { return }
            let inCh = Int(src.mNumberChannels), inFrames = Int(src.mDataByteSize) / 4 / inCh, g = gain.pointee
            var first = 0
            for b in o {
                guard let d = b.mData?.assumingMemoryBound(to: Float.self), b.mNumberChannels > 0 else { continue }
                let n = Int(b.mNumberChannels), frames = min(inFrames, Int(b.mDataByteSize) / 4 / n)
                for c in 0..<n where first + c < 2 {
                    let from = min(first + c, inCh - 1)
                    for f in 0..<frames { d[f * n + c] = max(-1, min(1, s[f * inCh + from] * g)) }
                }
                first += n
            }
        }
        guard made == noErr, AudioDeviceStart(device, proc) == noErr else { return nil }
    }
    func set(_ v: Double) { gain.pointee = Float(v) }
    deinit {
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        gain.deallocate()
    }
}

@MainActor @Observable
final class Sound {
    static let shared = Sound()
    struct Mix: Codable, Equatable { var volume = 1.0, muted = false, device: String?; var normal: Bool { volume == 1 && !muted && device == nil } }
    struct App: Identifiable, Equatable { var id: String { path }; let path: String, processes: [AudioObjectID], playing: Bool; var name: String { EnergyTracker.name(path) } }

    private(set) var devices: [AudioDevice] = []
    private(set) var apps: [App] = []
    private(set) var output: AudioObjectID = 0
    private(set) var input: AudioObjectID = 0
    private(set) var alerts: AudioObjectID = 0
    private(set) var outputVolume: Double?
    private(set) var inputVolume: Double?
    private(set) var denied = false
    private(set) var mixes: [String: Mix] = UserDefaults.standard.json("sound.mixes", [String: Mix].self) ?? [:]
    var lowerOnUnplug = UserDefaults.standard.bool(forKey: "sound.lower") { didSet { UserDefaults.standard.set(lowerOnUnplug, forKey: "sound.lower"); listen() } }
    @ObservationIgnored private var taps: [String: AppTap] = [:]
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var watched: [(AudioObjectID, AudioObjectPropertyAddress)] = []
    @ObservationIgnored private var last: AudioDevice?
    @ObservationIgnored private lazy var changed: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { Sound.shared.refreshSoon() } }
    @ObservationIgnored private var soon: DispatchWorkItem?

    /// At launch: only does something when an app has its own volume, or the unplug option is on.
    func start() { guard Features.shared.has(.sound) else { return }; listen(); if watching { refresh() } }
    func stop() { taps = [:]; visible = false; unlisten() }
    func reset() { mixes = [:]; UserDefaults.standard.removeObject(forKey: "sound.mixes"); lowerOnUnplug = false; stop() }
    func show(_ on: Bool) { visible = on; listen(); if on { refresh() } }
    private var watching: Bool { visible || lowerOnUnplug || mixes.contains { !$0.value.normal } }

    private func unlisten() { for (o, a) in watched { var a = a; AudioObjectRemovePropertyListenerBlock(o, &a, .main, changed) }; watched = [] }
    private func listen() {
        unlisten()
        guard watching, Features.shared.has(.sound) else { return }
        var l: [(AudioObjectID, AudioObjectPropertyAddress)] = [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices, kAudioHardwarePropertyProcessObjectList].map { (CA.system, CA.address($0)) }
        if visible {
            l += [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice].map { (CA.system, CA.address($0)) }
            if output != 0 { l.append((output, CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput))) }
            if input != 0 { l.append((input, CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeInput))) }
        }
        for (o, a) in l { var b = a; if AudioObjectAddPropertyListenerBlock(o, &b, .main, changed) == noErr { watched.append((o, a)) } }
    }
    private func refreshSoon() {
        soon?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated { Sound.shared.refresh() } }
        soon = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
    }

    func refresh() {
        let old = (output, input)
        devices = CA.list(CA.system, CA.address(kAudioHardwarePropertyDevices)).compactMap { d in
            guard let uid = CA.string(d, kAudioDevicePropertyDeviceUID), let name = CA.string(d, kAudioObjectPropertyName), !name.hasPrefix("DevTools mixer"),
                  CA.get(d, CA.address(kAudioDevicePropertyIsHidden), UInt32(0)) != 1 else { return nil }
            return AudioDevice(id: d, uid: uid, name: name, output: CA.channels(d, kAudioDevicePropertyScopeOutput), input: CA.channels(d, kAudioDevicePropertyScopeInput),
                               builtIn: CA.get(d, CA.address(kAudioDevicePropertyTransportType), UInt32(0)) == kAudioDeviceTransportTypeBuiltIn)
        }
        output = CA.get(CA.system, CA.address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)) ?? 0
        input = CA.get(CA.system, CA.address(kAudioHardwarePropertyDefaultInputDevice), AudioObjectID(0)) ?? 0
        alerts = CA.get(CA.system, CA.address(kAudioHardwarePropertyDefaultSystemOutputDevice), AudioObjectID(0)) ?? 0
        outputVolume = volume(output, kAudioDevicePropertyScopeOutput); inputVolume = volume(input, kAudioDevicePropertyScopeInput)
        let now = devices.first { $0.id == output }
        if lowerOnUnplug, let last, let now, last.uid != now.uid, !devices.contains(where: { $0.uid == last.uid }), Self.speakers(now), let v = outputVolume, v > 0.25 { setVolume(0.25); HUD.show("Volume lowered", "speaker.wave.1") }
        last = now
        loadApps(); applyMixes()
        if old != (output, input), visible { listen() }
    }
    private static func speakers(_ d: AudioDevice) -> Bool { d.builtIn && !d.name.lowercased().contains("headphone") }
    private func volume(_ d: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Double? { d == 0 ? nil : CA.get(d, CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope), Float(0)).map(Double.init) }
    func setVolume(_ v: Double) { outputVolume = v; CA.set(output, CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput), Float(v)) }
    func setInput(_ v: Double) { inputVolume = v; CA.set(input, CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeInput), Float(v)) }
    /// For modes: works without starting anything else here.
    static var systemVolume: Double? {
        get { let d = CA.get(CA.system, CA.address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)) ?? 0; return d == 0 ? nil : CA.get(d, CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput), Float(0)).map(Double.init) }
        set { if let newValue, let d = CA.get(CA.system, CA.address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)), d != 0 { CA.set(d, CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput), Float(newValue)) } }
    }
    enum Role { case output, input, alerts }
    func choose(_ d: AudioObjectID, for r: Role) {
        CA.set(CA.system, CA.address(r == .output ? kAudioHardwarePropertyDefaultOutputDevice : r == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultSystemOutputDevice), d)
        refreshSoon()
    }

    private func loadApps() {
        var found: [String: (ids: [AudioObjectID], playing: Bool)] = [:]
        for p in CA.list(CA.system, CA.address(kAudioHardwarePropertyProcessObjectList)) {
            guard let pid = CA.get(p, CA.address(kAudioProcessPropertyPID), pid_t(0)), pid != getpid(), let app = BatteryGuard.owner(pid), !app.hasPrefix("/System/Library/") else { continue }
            let on = CA.get(p, CA.address(kAudioProcessPropertyIsRunningOutput), UInt32(0)) == 1
            found[app, default: ([], false)].ids.append(p); if on { found[app]!.playing = true }
        }
        apps = found.map { App(path: $0.key, processes: $0.value.ids.sorted(), playing: $0.value.playing) }.sorted { ($0.playing ? 0 : 1, $0.name.lowercased()) < ($1.playing ? 0 : 1, $1.name.lowercased()) }
    }

    func mix(_ path: String) -> Mix { mixes[path] ?? Mix() }
    func setMix(_ path: String, _ m: Mix) {
        guard m.normal || allowed() else { return }
        mixes[path] = m.normal ? nil : m
        UserDefaults.standard.setJSON(mixes, "sound.mixes")
        listen(); applyMixes()
    }
    private func applyMixes() {
        guard let main = devices.first(where: { $0.id == output })?.uid else { taps = [:]; return }
        var keep: Set<String> = []
        for (path, m) in mixes where !m.normal {
            guard let a = apps.first(where: { $0.path == path }), !a.processes.isEmpty, Self.permission == 0 else { continue }
            let to = m.device.flatMap { u in devices.contains { $0.uid == u } ? u : nil } ?? main, v = m.muted ? 0 : m.volume
            keep.insert(path)
            if let t = taps[path], t.processes == a.processes, t.output == to { t.set(v) } else {
                taps[path] = nil
                taps[path] = AppTap(processes: a.processes, output: to, volume: v)
            }
        }
        for k in taps.keys where !keep.contains(k) { taps[k] = nil }
    }

    /// Without permission a tapped app would only go silent, so the answer has to be known first. 0 allowed, 1 denied, 2 not asked yet.
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY)
    static var permission: Int32 {
        guard let f = dlsym(tcc, "TCCAccessPreflight") else { return 1 }
        return unsafeBitCast(f, to: (@convention(c) (CFString, CFDictionary?) -> Int32).self)("kTCCServiceAudioCapture" as CFString, nil)
    }
    private func allowed() -> Bool {
        let p = Self.permission
        denied = p == 1
        if p == 2, let f = dlsym(Self.tcc, "TCCAccessRequest") {
            let done: @convention(block) (Bool) -> Void = { ok in DispatchQueue.main.async { MainActor.assumeIsolated { Sound.shared.denied = !ok; if ok { HUD.show("Allowed. Set the volume again", "speaker.wave.2") } } } }
            unsafeBitCast(f, to: (@convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void).self)("kTCCServiceAudioCapture" as CFString, nil, done)
        }
        return p == 0
    }
}

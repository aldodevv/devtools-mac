import AppKit
import CoreAudio
import IOKit.ps
import IOKit.pwr_mgt
import Observation

@MainActor @Observable
final class Tools {
    static let shared = Tools()
    private(set) var awakeUntil: Date?
    private(set) var micMuted = false
    private(set) var dark = false
    private(set) var desktopIcons = true
    private(set) var hiddenFiles = false
    @ObservationIgnored private var assertion: IOPMAssertionID = 0
    @ObservationIgnored private var awakeTimer: Timer?
    var awake: Bool { awakeUntil != nil }

    func refresh() {
        dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let finder = UserDefaults(suiteName: "com.apple.finder")
        desktopIcons = finder?.object(forKey: "CreateDesktop").map { "\($0)" != "0" && "\($0)" != "false" } ?? true
        hiddenFiles = finder?.object(forKey: "AppleShowAllFiles").map { ["1", "true", "YES"].contains("\($0)") } ?? false
        micMuted = Mic.muted
    }

    /// nil minutes keeps the Mac awake until it is turned off.
    func keepAwake(minutes: Int?) {
        stopAwake()
        guard IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "DevTools: keep awake" as CFString, &assertion) == kIOReturnSuccess else { return }
        awakeUntil = minutes.map { Date.now.addingTimeInterval(Double($0) * 60) } ?? .distantFuture
        if let minutes { awakeTimer = .scheduledTimer(withTimeInterval: Double(minutes) * 60, repeats: false) { _ in MainActor.assumeIsolated { Tools.shared.stopAwake() } } }
    }
    func stopAwake() {
        if awake { IOPMAssertionRelease(assertion) }
        awakeUntil = nil; awakeTimer?.invalidate(); awakeTimer = nil
    }

    func toggleMic() {
        micMuted = Mic.set(!Mic.muted)
        HUD.show(micMuted ? "Microphone muted" : "Microphone on", micMuted ? "mic.slash.fill" : "mic.fill")
    }
    func toggleDark() {
        Task {
            let r = await Shell.script("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
            if !r.ok { HUD.show("Allow System Events in Automation settings", "lock") }
            try? await Task.sleep(for: .seconds(0.4)); refresh()
        }
    }
    private func finder(_ key: String, _ on: Bool) {
        Task {
            await Shell.run("/usr/bin/defaults", ["write", "com.apple.finder", key, "-bool", on ? "true" : "false"])
            await Shell.run("/usr/bin/killall", ["Finder"])
        }
    }
    func toggleDesktopIcons() { desktopIcons.toggle(); finder("CreateDesktop", desktopIcons) }
    func toggleHiddenFiles() { hiddenFiles.toggle(); finder("AppleShowAllFiles", hiddenFiles) }
    func displayOff() { Task { await Shell.run("/usr/bin/pmset", ["displaysleepnow"]) } }
    func ejectAll() {
        let v = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsEjectableKey, .volumeIsInternalKey], options: .skipHiddenVolumes) ?? [])
            .filter { let r = try? $0.resourceValues(forKeys: [.volumeIsEjectableKey, .volumeIsInternalKey]); return r?.volumeIsEjectable == true && r?.volumeIsInternal != true }
        guard !v.isEmpty else { return HUD.show("No disks to eject", "eject") }
        Task.detached {
            var bad = 0
            for u in v { do { try NSWorkspace.shared.unmountAndEjectDevice(at: u) } catch { bad += 1 } }
            let failed = bad
            await MainActor.run { HUD.show(failed == 0 ? "Disks ejected" : "\(failed) in use, not ejected", "eject") }
        }
    }

    func pickColor() {
        NSColorSampler().show { c in
            guard let c = c?.usingColorSpace(.sRGB) else { return }
            let hex = String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
            MainActor.assumeIsolated {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(hex, forType: .string)
                HUD.show("\(hex) copied", "eyedropper")
            }
        }
    }
}

enum Mic {
    private static func device() -> AudioObjectID? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(0), n = UInt32(MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &id) == noErr && id != 0 ? id : nil
    }
    private static var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
    }
    static var muted: Bool {
        guard let d = device() else { return false }
        var a = address, v: UInt32 = 0, n: UInt32 = 4
        return AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == noErr && v != 0
    }
    /// Returns the state the device really ended up in.
    static func set(_ on: Bool) -> Bool {
        guard let d = device() else { return false }
        var a = address, v: UInt32 = on ? 1 : 0
        AudioObjectSetPropertyData(d, &a, 0, nil, 4, &v)
        return muted
    }
}

/// Blocks the keyboard while it is being wiped. The mouse always works, and it ends by itself.
@MainActor
final class CleaningMode {
    static let shared = CleaningMode()
    private var windows: [NSWindow] = [], tap: CFMachPort?, timer: Timer?

    func start() {
        guard windows.isEmpty else { return }
        guard Access.accessibility else { return Access.requestAccessibility() }
        let mask: CGEventMask = 1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue | 1 << CGEventType.flagsChanged.rawValue | 1 << 14
        tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, _, _, _ in nil }, userInfo: nil)
        guard let tap else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        for s in NSScreen.screens {
            let w = NSWindow(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .screenSaver; w.backgroundColor = .black; w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.contentView = NSHostingView(rootView: CleaningView(until: .now.addingTimeInterval(90)))
            w.setFrame(s.frame, display: true); w.orderFrontRegardless(); windows.append(w)
        }
        timer = .scheduledTimer(withTimeInterval: 90, repeats: false) { _ in MainActor.assumeIsolated { CleaningMode.shared.stop() } }
    }
    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        tap = nil; timer?.invalidate(); timer = nil
        windows.forEach { $0.orderOut(nil) }; windows = []
    }
}

import SwiftUI
struct CleaningView: View {
    let until: Date
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "sparkles").font(.system(size: 44, weight: .light))
            Text("Keyboard locked for cleaning").font(.title2.weight(.semibold))
            Text(timerInterval: Date.now...until).monospacedDigit().foregroundStyle(.secondary)
            Button("Done") { CleaningMode.shared.stop() }.controlSize(.large).buttonStyle(.glass)
        }
        .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black).environment(\.colorScheme, .dark)
    }
}

/// Power changes arrive as events, so nothing polls. It runs only while a feature listens.
@MainActor
final class PowerEvents {
    static let shared = PowerEvents()
    private var source: CFRunLoopSource?, plugged: Bool?, percent = -1
    /// The flag says whether the charger was connected or removed.
    private var listeners: [String: (Battery, Bool) -> Void] = [:]
    func add(_ name: String, _ f: @escaping (Battery, Bool) -> Void) {
        listeners[name] = f
        guard source == nil else { return }
        plugged = HardwareReader.battery().plugged
        source = IOPSNotificationCreateRunLoopSource({ _ in MainActor.assumeIsolated { PowerEvents.shared.check() } }, nil)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
    }
    func remove(_ name: String) {
        listeners[name] = nil
        if listeners.isEmpty, let source { CFRunLoopSourceInvalidate(source); self.source = nil }
    }
    private func check() {
        let b = HardwareReader.battery(), change = b.plugged != plugged
        guard change || b.percent != percent else { return }
        plugged = b.plugged; percent = b.percent
        listeners.values.forEach { $0(b, change) }
    }
}

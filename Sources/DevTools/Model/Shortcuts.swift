import AppKit
import Carbon.HIToolbox
import DevToolsCore
import Observation

struct ShortcutAction: Identifiable {
    let id: String, title: String, page: Page, standard: Combo?
    let run: @MainActor () -> Void
}

/// Every system-wide shortcut of the app in one list. Carbon wakes us only for our own combinations.
@MainActor @Observable
final class HotKeys {
    static let shared = HotKeys()
    /// A cleared shortcut is stored too, so the standard one does not come back.
    private static let none = Combo(-1, 0)
    private var custom: [String: Combo] = UserDefaults.standard.json("shortcuts", [String: Combo].self) ?? [:]
    private(set) var failed: Set<String> = []
    @ObservationIgnored private var refs: [EventHotKeyRef?] = []
    @ObservationIgnored private var actions: [UInt32: @MainActor () -> Void] = [:]
    @ObservationIgnored private var installed = false
    /// While a new shortcut is being recorded the old ones must reach the recorder.
    @ObservationIgnored var recording = false { didSet { if recording != oldValue { update() } } }

    static let all: [ShortcutAction] = {
        let cc = Combo.control | Combo.command
        return [
            ShortcutAction(id: "open", title: "Open DevTools", page: .overview, standard: nil) { AppDelegate.shared.openWindow() },
            ShortcutAction(id: "panel", title: "Open the menu bar panel", page: .overview, standard: nil) { AppDelegate.shared.togglePanel() },
            ShortcutAction(id: "clipboard", title: "Clipboard history", page: .clipboard, standard: Combo(kVK_ANSI_V, cc)) { ClipPicker.toggle() },
            ShortcutAction(id: "plain", title: "Paste as plain text", page: .clipboard, standard: Combo(kVK_ANSI_P, cc)) { ClipboardStore.shared.pastePlain() },
            ShortcutAction(id: "ocr", title: "Copy text from screen", page: .ocr, standard: Combo(kVK_ANSI_T, cc)) { OCR.shared.fromScreen() },
            ShortcutAction(id: "shot", title: "Screenshot of a part", page: .capture, standard: Combo(kVK_ANSI_X, cc)) { Capture.shared.shoot(.area) },
            ShortcutAction(id: "shot.window", title: "Screenshot of a window", page: .capture, standard: nil) { Capture.shared.shoot(.window) },
            ShortcutAction(id: "record", title: "Start or stop recording", page: .capture, standard: Combo(kVK_ANSI_R, cc)) { Capture.shared.toggleRecording() },
            ShortcutAction(id: "color", title: "Pick a color", page: .tools, standard: Combo(kVK_ANSI_C, cc)) { Tools.shared.pickColor() },
            ShortcutAction(id: "mic", title: "Mute microphone", page: .tools, standard: Combo(kVK_ANSI_M, cc)) { Tools.shared.toggleMic() },
            ShortcutAction(id: "awake", title: "Keep awake on or off", page: .tools, standard: nil) { Tools.shared.awake ? Tools.shared.stopAwake() : Tools.shared.keepAwake(minutes: nil); HUD.show(Tools.shared.awake ? "Keeping awake" : "Normal sleep", "cup.and.saucer") },
            ShortcutAction(id: "passwords", title: "Fill a password", page: .passwords, standard: Combo(kVK_ANSI_K, cc)) { PasswordPicker.toggle() },
            ShortcutAction(id: "bluetooth", title: "Bluetooth on or off", page: .bluetooth, standard: nil) { Bluetooth.shared.toggle() },
        ] + WindowSlot.allCases.map { s in
            ShortcutAction(id: "window.\(s.rawValue)", title: s.title, page: .layout, standard: Combo(s.key, Combo.control | Combo.option)) { WindowLayout.apply(s) }
        }
    }()

    func combo(_ a: ShortcutAction) -> Combo? { let c = custom[a.id] ?? a.standard; return c == Self.none ? nil : c }
    func combo(_ id: String) -> Combo? { Self.all.first { $0.id == id }.flatMap(combo) }
    func isCustom(_ a: ShortcutAction) -> Bool { custom[a.id] != nil }
    func active(_ a: ShortcutAction) -> Bool { Features.shared.has(a.page) && (a.page != .layout || Features.shared[.windowKeys]) }

    /// Names of everything else that answers to this combination.
    func owners(of c: Combo, except id: String = "") -> [String] {
        var out = Self.all.filter { $0.id != id && active($0) && combo($0) == c }.map(\.title)
        if Features.shared[.switcher], c.code == kVK_Tab || c.code == kVK_ANSI_Grave, c.mods == Switcher.shared.options.trigger.carbon { out.append("Window switcher") }
        if Self.system().contains(c) { out.append("macOS") }
        return out
    }
    /// Shortcuts that macOS itself uses right now.
    static func system() -> Set<Combo> {
        var a: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&a) == noErr, let l = a?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(l.compactMap { d in
            guard d[kHISymbolicHotKeyEnabled as String] as? Bool == true, let k = d[kHISymbolicHotKeyCode as String] as? Int, let m = d[kHISymbolicHotKeyModifiers as String] as? Int, k != 65535 else { return nil }
            let c = Combo(k, m)
            // Arrow and function keys always carry the Fn flag. On other keys it means the Globe key.
            if m & (1 << 17) != 0, !(123...126).contains(k), !(c.usable && c.mods == 0) { return nil }
            return c.usable ? c : nil
        })
    }

    /// Returns what is wrong with it, or nil when it was saved.
    func set(_ a: ShortcutAction, _ c: Combo) -> String? {
        guard c.usable else { return "Add ⌘, ⌃ or ⌥ to the key" }
        if let o = owners(of: c, except: a.id).first { return "\(c.label) is already used by \(o)" }
        custom[a.id] = c; store()
        return nil
    }
    func clear(_ a: ShortcutAction) { custom[a.id] = Self.none; store() }
    func reset(_ a: ShortcutAction) { custom[a.id] = nil; store() }
    private func store() { UserDefaults.standard.setJSON(custom, "shortcuts"); update() }

    func update() {
        for r in refs { if let r { UnregisterEventHotKey(r) } }
        refs = []; actions = [:]; failed = []
        guard !recording else { return }
        let keys = Self.all.filter(active).compactMap { a in combo(a).map { (a, $0) } }
        guard !keys.isEmpty else { return }
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
                var id = EventHotKeyID()
                GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let n = id.id
                MainActor.assumeIsolated { HotKeys.shared.actions[n]?() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        for (i, (a, c)) in keys.enumerated() {
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(c.code), UInt32(c.mods), EventHotKeyID(signature: 0x44544F4F, id: UInt32(i)), GetApplicationEventTarget(), 0, &ref) == noErr {
                refs.append(ref); actions[UInt32(i)] = a.run
            } else { failed.insert(a.id) }
        }
    }
}

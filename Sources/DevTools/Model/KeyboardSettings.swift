import Foundation
import Observation

struct ModKey: Identifiable, Hashable { let id: UInt64, name: String }

/// System keyboard settings. Nothing here runs in the background: macOS itself does the work.
@MainActor @Observable
final class KeyboardSettings {
    static let shared = KeyboardSettings()
    static let sources = [ModKey(id: 0x700000039, name: "Caps Lock"), ModKey(id: 0x7000000E0, name: "Left Control"), ModKey(id: 0x7000000E2, name: "Left Option"),
                          ModKey(id: 0x7000000E3, name: "Left Command"), ModKey(id: 0xFF00000003, name: "Globe / Fn"), ModKey(id: 0x7000000E7, name: "Right Command"), ModKey(id: 0x7000000E6, name: "Right Option")]
    static let targets = sources + [ModKey(id: 0x700000029, name: "Escape"), ModKey(id: 0x70000002A, name: "Delete"), ModKey(id: 0x7000000E1, name: "Shift"), ModKey(id: 0x70000006D, name: "F18")]

    /// In steps of 15 ms, like macOS stores them.
    var repeatRate: Double { didSet { write("KeyRepeat", Int(repeatRate)); live() } }
    var repeatDelay: Double { didSet { write("InitialKeyRepeat", Int(repeatDelay)); live() } }
    var holdForAccents: Bool { didSet { write("ApplePressAndHoldEnabled", holdForAccents) } }
    var standardFKeys: Bool { didSet { write("com.apple.keyboard.fnState", standardFKeys) } }
    var autocorrect: Bool { didSet { write("NSAutomaticSpellingCorrectionEnabled", autocorrect) } }
    var capitalize: Bool { didSet { write("NSAutomaticCapitalizationEnabled", capitalize) } }
    var smartQuotes: Bool { didSet { write("NSAutomaticQuoteSubstitutionEnabled", smartQuotes); write("NSAutomaticDashSubstitutionEnabled", smartQuotes) } }
    var periodShortcut: Bool { didSet { write("NSAutomaticPeriodSubstitutionEnabled", periodShortcut) } }
    private(set) var remaps: [UInt64: UInt64]

    private init() {
        func get(_ k: String) -> Any? { CFPreferencesCopyValue(k as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) }
        func bool(_ k: String) -> Bool { get(k) as? Bool ?? true }
        repeatRate = (get("KeyRepeat") as? NSNumber)?.doubleValue ?? 6
        repeatDelay = (get("InitialKeyRepeat") as? NSNumber)?.doubleValue ?? 25
        holdForAccents = bool("ApplePressAndHoldEnabled")
        standardFKeys = get("com.apple.keyboard.fnState") as? Bool ?? false
        autocorrect = bool("NSAutomaticSpellingCorrectionEnabled"); capitalize = bool("NSAutomaticCapitalizationEnabled")
        smartQuotes = bool("NSAutomaticQuoteSubstitutionEnabled"); periodShortcut = bool("NSAutomaticPeriodSubstitutionEnabled")
        remaps = UserDefaults.standard.json("remaps", [UInt64: UInt64].self) ?? [:]
    }
    private func write(_ k: String, _ v: Any) {
        CFPreferencesSetValue(k as CFString, v as CFPropertyList, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
    private func live() {
        let json = "{\"HIDKeyRepeat\":\(Int(repeatRate) * 15_000_000),\"HIDInitialKeyRepeat\":\(Int(repeatDelay) * 15_000_000)}"
        Task { await Shell.run("/usr/bin/hidutil", ["property", "--set", json]) }
    }
    func remap(_ from: UInt64, to: UInt64?) {
        remaps[from] = to == from ? nil : to
        UserDefaults.standard.setJSON(remaps, "remaps")
        applyRemaps()
    }
    func clearRemaps() { if !remaps.isEmpty { remaps = [:]; UserDefaults.standard.removeObject(forKey: "remaps"); applyRemaps() } }
    /// The mapping is lost on restart, so the app sets it again at launch.
    func restoreAtLaunch() { if !remaps.isEmpty { applyRemaps() } }
    private func applyRemaps() {
        let list = remaps.map { "{\"HIDKeyboardModifierMappingSrc\":\($0.key),\"HIDKeyboardModifierMappingDst\":\($0.value)}" }.joined(separator: ",")
        Task { await Shell.run("/usr/bin/hidutil", ["property", "--set", "{\"UserKeyMapping\":[\(list)]}"]) }
    }
}

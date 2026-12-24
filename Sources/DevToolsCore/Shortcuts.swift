import Foundation

/// A key with its modifiers, in the numbers macOS uses for system-wide shortcuts.
public struct Combo: Codable, Hashable, Sendable {
    public static let command = 256, shift = 512, option = 2048, control = 4096
    public var code: Int, mods: Int
    public init(_ code: Int, _ mods: Int) { self.code = code; self.mods = mods & (256 | 512 | 2048 | 4096) }

    static let names: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5",
        24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N",
        46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`", 51: "⌫", 53: "⎋", 76: "⌅", 96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 105: "F13", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
        115: "↖", 116: "⇞", 117: "⌦", 118: "F4", 119: "↘", 120: "F2", 121: "⇟", 122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
    public var label: String {
        (mods & Self.control != 0 ? "⌃" : "") + (mods & Self.option != 0 ? "⌥" : "") + (mods & Self.shift != 0 ? "⇧" : "") + (mods & Self.command != 0 ? "⌘" : "") + (Self.names[code] ?? "Key \(code)")
    }
    /// A system-wide shortcut must not swallow a key that people type with.
    public var usable: Bool {
        let function = Self.names[code]?.first == "F" && Self.names[code] != "F"
        return Self.names[code] != nil && (function || mods & (Self.command | Self.control | Self.option) != 0)
    }
}

public enum ShortcutConflicts {
    /// Every shortcut that is taken more than once, with all of its owners.
    public static func find(_ owners: [(name: String, combo: Combo)]) -> [Combo: [String]] {
        Dictionary(grouping: owners, by: \.combo).mapValues { $0.map(\.name) }.filter { $0.value.count > 1 }
    }
}

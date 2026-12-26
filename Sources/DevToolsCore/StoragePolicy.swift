import Foundation

public enum TrashRule: Equatable, Sendable {
    /// Rebuilt or downloaded again by its owner.
    case safe
    /// The user's own file or app: allowed, but only when picked by hand.
    case ask
    /// Allowed too, but the person should know what it does before they confirm.
    case warn(String)
    /// Part of macOS. Allowed, but asked about in its own way.
    case system(String)
    /// macOS itself refuses this, so offering it would only fail.
    case locked(String)
    public var allowed: Bool { if case .locked = self { false } else { true } }
    public var warning: String? { switch self { case .warn(let w), .system(let w): w; default: nil } }
    public var isSystem: Bool { if case .system = self { true } else { false } }
}

/// Says what happens when something is moved to the Trash. The choice stays with the user:
/// only what macOS refuses is locked, and parts of macOS or keys and passwords come with a warning.
public enum StoragePolicy {
    static let caches = ["Library/Caches", "Library/Logs", "Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/iOS DeviceSupport",
                         "Library/Developer/CoreSimulator/Caches", ".npm/_cacache", ".gradle/caches", ".cache", ".bun/install/cache"]
    /// Folders that macOS protects with a "deny delete" rule. Their contents are free.
    static let fixed: Set<String> = Set(["Desktop", "Documents", "Downloads", "Library", "Music", "Pictures", "Public"] + [
        "Application Support", "Assistants", "Audio", "Caches", "ColorPickers", "Colors", "Compositions", "Favorites", "FontCollections", "Fonts", "Input Methods", "Internet Plug-Ins", "Keyboard Layouts",
        "Logs", "Mobile Documents", "PreferencePanes", "Preferences", "Printers", "Screen Savers", "Services", "Sounds", "Spelling"].map { "Library/" + $0 })
    static let libraries = [".photoslibrary", ".musiclibrary", ".tvlibrary", ".imovielibrary", ".fcpbundle"]
    static let secrets: Set<String> = [".ssh", ".gnupg", ".netrc", ".aws", ".kube"]

    public static func rule(_ path: String, home: String) -> TrashRule {
        let parts = path.split(separator: "/").map(String.init)
        guard path.hasPrefix("/"), !parts.contains(".."), !parts.contains("."), let first = parts.first else { return .locked("Unknown location") }
        if ["System", "bin", "sbin"].contains(first) || first == "usr" && parts.dropFirst().first != "local" || path.hasPrefix("/Library/Apple/") || path == "/Library/Apple" {
            return .locked("Sealed by macOS. Not even an administrator can delete it")
        }
        if path == home || path == home + "/" { return .locked("Your home folder") }
        guard path.hasPrefix(home + "/") else {
            if parts.count < 2 { return .locked("macOS does not allow this. Open it and pick from inside") }
            if first == "Applications" {
                if parts == ["Applications", "Utilities"] { return .locked("macOS does not allow this. Open it and pick from inside") }
                return parts.dropLast().contains { $0.hasSuffix(".app") } ? .warn("Part of an app, which may stop working") : .ask
            }
            if first == "Users" { return parts.count > 2 && parts[1] == "Shared" ? .ask : .locked("Belongs to another user") }
            if path == "/opt/homebrew" { return .warn("Homebrew and everything you installed with it") }
            if first == "Library" {
                if parts.contains(where: { $0.lowercased().hasPrefix("com.apple.") }) { return .system("Used by macOS") }
                if parts.count == 2, StorageGuide.sharedFolders.contains(parts[1]) { return .system("Shared by the whole Mac. Apps and macOS look for this folder") }
                return .warn("Shared by all apps and users of this Mac")
            }
            return first == "opt" || first == "usr" ? .warn("Installed by a developer tool") : .system("Part of macOS")
        }
        let r = path.dropFirst(home.count + 1).split(separator: "/").map(String.init), rel = r.joined(separator: "/")
        guard !r.isEmpty else { return .locked("Your home folder") }
        if fixed.contains(rel) { return .locked("macOS protects this folder. Open it and pick from inside") }
        if r[0] == ".Trash" { return .locked("This is the Trash. Empty it in Finder") }
        if secrets.contains(r[0]) { return .warn("Keys or passwords. You may lose access to servers and accounts") }
        if r.count >= 2, r[0] == "Library", r[1] == "Keychains" { return .system("All passwords and certificates saved on this Mac") }
        if rel.hasPrefix("Library/Application Support/DevTools/Vault") || rel == "Library/Application Support/DevTools" { return .warn("Your DevTools passwords") }
        if rel == "Library/Mobile Documents/com~apple~CloudDocs" || r.starts(with: ["Library", "Mobile Documents"]) { return .warn("iCloud Drive. It is also removed from your other devices") }
        let apple = r[0] == "Library" && r.contains { let n = $0.lowercased(); return n.hasPrefix("com.apple.") || n.hasPrefix("group.com.apple.") || n == "apple" }
        // Videos and pictures that macOS downloads again when you choose them.
        if apple, r.contains(where: { $0.hasPrefix("com.apple.wallpaper") || $0.hasPrefix("com.apple.idleassetsd") }) { return .ask }
        if apple, r.contains(where: { $0.lowercased().hasPrefix("com.apple.dt.") }) { return .warn("Xcode data. Xcode makes most of it again") }
        if apple { return .system("Used by macOS or an Apple app, which may lose settings or data") }
        if r.count >= 2, r[0] == "Library", let m = StorageGuide.macFolders[r[1]] { return .system(m.what) }
        if caches.contains(where: { rel == $0 || rel.hasPrefix($0 + "/") }) { return .safe }
        if ["Library/Containers", "Library/Group Containers"].contains(rel) { return .warn("Data of all your apps, Apple's included") }
        if r.contains(where: { c in libraries.contains { c.lowercased().hasSuffix($0) } }) { return .warn("A media library. All photos or music in it go too") }
        if r.contains(".git") { return .warn("Git history that may exist nowhere else") }
        return .ask
    }

    /// Drops everything that already sits inside another picked folder.
    public static func roots(_ paths: Set<String>) -> [String] {
        paths.filter { p in
            var parent = (p as NSString).deletingLastPathComponent
            while parent.count > 1 { if paths.contains(parent) { return false }; parent = (parent as NSString).deletingLastPathComponent }
            return true
        }.sorted()
    }
}

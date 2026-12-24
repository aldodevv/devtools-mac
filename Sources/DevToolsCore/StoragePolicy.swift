import Foundation

public enum TrashRule: Equatable, Sendable {
    /// Rebuilt or downloaded again by its owner.
    case safe
    /// The user's own file or app: allowed, but only when picked by hand.
    case ask
    case locked(String)
    public var allowed: Bool { if case .locked = self { false } else { true } }
}

/// Decides what the storage page may move to the Trash. Anything not listed here is locked.
public enum StoragePolicy {
    static let caches = ["Library/Caches", "Library/Logs", "Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/iOS DeviceSupport",
                         "Library/Developer/CoreSimulator/Caches", ".npm/_cacache", ".gradle/caches", ".cache", ".bun/install/cache"]
    /// These are useful to clear as a whole. For the others only the contents are.
    static let whole: Set<String> = ["Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/CoreSimulator/Caches",
                                     ".npm/_cacache", ".gradle/caches", ".bun/install/cache"]
    static let libraries = [".photoslibrary", ".musiclibrary", ".tvlibrary", ".imovielibrary", ".fcpbundle"]

    public static func rule(_ path: String, home: String) -> TrashRule {
        let parts = path.split(separator: "/").map(String.init)
        guard path.hasPrefix("/"), !parts.contains(".."), !parts.contains(".") else { return .locked("Unknown location") }
        if parts.first == "Applications" { return parts.last?.hasSuffix(".app") == true && parts.filter { $0.hasSuffix(".app") }.count == 1 ? .ask : .locked("Part of an app") }
        guard path.hasPrefix(home + "/") else { return .locked("Managed by macOS or a tool") }
        let rel = String(path.dropFirst(home.count + 1))
        for c in caches where rel == c || rel.hasPrefix(c + "/") {
            if rel == c { return whole.contains(c) ? .safe : .locked("Open it and pick what to clean") }
            let child = rel.dropFirst(c.count + 1).split(separator: "/").first ?? ""
            return child.lowercased().hasPrefix("com.apple.") ? .locked("Used by macOS") : .safe
        }
        let r = rel.split(separator: "/").map(String.init)
        guard !r.isEmpty else { return .locked("Home folder") }
        if r[0] == "Library" { return .locked("Belongs to an app. Remove the app instead") }
        if r[0].hasPrefix(".") { return .locked("Settings of a tool") }
        if r.count == 1 { return .locked("Main folder. Open it and pick from inside") }
        if r.contains(where: { c in libraries.contains { c.lowercased().hasSuffix($0) } }) { return .locked("Media library. Manage it in its app") }
        if r.contains(".git") { return .locked("Git history") }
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

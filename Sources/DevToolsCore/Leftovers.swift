import Foundation

public enum MatchReason: String, Sendable {
    case bundleID = "Bundle ID"
    case bundlePrefix = "Bundle ID family"
    case appGroup = "App group"
    case name = "Same name"
    /// Only an exact bundle ID proves ownership, so nothing else is ticked for the user.
    public var preselected: Bool { self == .bundleID }
}

public struct AppIdentity: Sendable {
    public let bundleID: String, names: [String], groups: [String]
    public init(bundleID: String, names: [String], groups: [String] = []) {
        self.bundleID = bundleID; self.names = names; self.groups = groups
    }
}

public enum LeftoverMatcher {
    static let suffixes = [".plist", ".savedState", ".binarycookies", ".plist.lockfile", ".sfl4", ".sfl3", ".sfl2"]
    static let generic: Set<String> = ["app", "apps", "helper", "data", "cache", "caches", "logs", "desktop", "google", "microsoft",
                                       "adobe", "apple", "mozilla", "jetbrains", "electron", "crashreporter", "com.apple"]

    static func normalized(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Decides whether one file or folder name belongs to `app`.
    /// `otherIDs` are the bundle IDs of the other installed apps, which always win over a looser match.
    public static func match(_ entry: String, app: AppIdentity, otherIDs: Set<String> = []) -> MatchReason? {
        var base = entry.lowercased()
        for s in suffixes where base.hasSuffix(s.lowercased()) { base.removeLast(s.count); break }
        guard !base.isEmpty, !base.hasPrefix("com.apple.") else { return nil }
        let id = app.bundleID.lowercased()
        if app.groups.contains(where: { $0.lowercased() == base }) { return .appGroup }
        if !id.isEmpty {
            if base == id { return .bundleID }
            // ByHost preferences look like <bundle id>.<hardware UUID>.
            if base.hasPrefix(id + "."), UUID(uuidString: String(base.dropFirst(id.count + 1))) != nil { return .bundleID }
            let owned = otherIDs.contains { o in
                let o = o.lowercased()
                return o != id && (base == o || base.hasPrefix(o + ".")) && o.count > id.count
            }
            if owned { return nil }
            if base.hasPrefix(id + ".") || base.hasSuffix("." + id) { return .bundlePrefix }
        }
        let n = normalized(base)
        guard n.count >= 3, !generic.contains(n) else { return nil }
        return app.names.contains { normalized($0) == n } ? .name : nil
    }
}

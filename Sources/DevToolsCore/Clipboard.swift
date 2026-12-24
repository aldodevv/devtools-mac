import Foundation

public struct Clip: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case text(String)
        case files([URL])
        case image(file: URL, hash: Int, label: String)
    }
    public let id: UUID
    public var content: Content
    public var date: Date
    public var source: String?
    public init(_ content: Content, date: Date = .now, source: String? = nil) {
        id = UUID(); self.content = content; self.date = date; self.source = source
    }
    func sameContent(as other: Clip) -> Bool {
        switch (content, other.content) {
        case let (.text(a), .text(b)): a == b
        case let (.files(a), .files(b)): a == b
        case let (.image(_, a, _), .image(_, b, _)): a == b
        default: false
        }
    }
}

/// Newest first, no duplicates, never more than `limit`.
public struct ClipHistory: Sendable {
    public let limit: Int
    public private(set) var items: [Clip] = []
    public init(limit: Int = 10) { self.limit = limit }

    /// Returns the clips that fell out so their files can be removed.
    public mutating func add(_ clip: Clip) -> [Clip] {
        var dropped = items.filter { $0.sameContent(as: clip) }
        items.removeAll { $0.sameContent(as: clip) }
        items.insert(clip, at: 0)
        if items.count > limit { dropped += items[limit...]; items.removeLast(items.count - limit) }
        return dropped
    }
    public mutating func remove(_ id: UUID) -> Clip? {
        items.firstIndex { $0.id == id }.map { items.remove(at: $0) }
    }
    public mutating func clear() -> [Clip] { defer { items = [] }; return items }
}

public enum URLCleaner {
    static let exact: Set<String> = ["fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid",
                                     "igshid", "igsh", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok", "vero_id", "srsltid"]
    static let perHost: [String: Set<String>] = ["youtube.com": ["si", "feature"], "youtu.be": ["si", "feature"],
                                                  "spotify.com": ["si"], "x.com": ["s", "t"], "twitter.com": ["s", "t"]]

    /// The cleaned link, or nil when `text` is not a single web link or has nothing to remove.
    public static func clean(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count < 8192, !t.contains(where: \.isWhitespace), var c = URLComponents(string: t),
              ["http", "https"].contains(c.scheme?.lowercased()), let host = c.host?.lowercased(),
              let query = c.percentEncodedQueryItems else { return nil }
        let extra = perHost.first { host == $0.key || host.hasSuffix("." + $0.key) }?.value ?? []
        let kept = query.filter { !$0.name.lowercased().hasPrefix("utm_") && !exact.contains($0.name.lowercased()) && !extra.contains($0.name) }
        guard kept.count < query.count else { return nil }
        c.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return c.string
    }
}

/// Remembers only the last few typed characters, enough to match a trigger.
public struct SnippetMatcher: Sendable {
    public var snippets: [String: String]
    private var tail = ""
    public init(_ snippets: [String: String] = [:]) { self.snippets = snippets }
    public mutating func reset() { tail = "" }
    public mutating func type(_ s: String) -> (trigger: String, text: String)? {
        tail = String((tail + s).suffix(32))
        guard let hit = snippets.filter({ !$0.key.isEmpty && tail.hasSuffix($0.key) }).max(by: { $0.key.count < $1.key.count }) else { return nil }
        tail = ""
        return (hit.key, hit.value)
    }
    public mutating func backspace() { if !tail.isEmpty { tail.removeLast() } }
}

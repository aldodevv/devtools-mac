import Foundation

public struct Clip: Identifiable, Equatable, Codable, Sendable {
    public enum Content: Equatable, Codable, Sendable {
        case text(String)
        case files([URL])
        case image(file: URL, hash: Int, label: String)
    }
    public let id: UUID
    public var content: Content
    public var date: Date
    public var source: String?
    public var pinned = false
    /// Copied from a password manager.
    public var secret = false
    public init(_ content: Content, date: Date = .now, source: String? = nil, secret: Bool = false) {
        id = UUID(); self.secret = secret; self.content = content; self.date = date; self.source = source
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

/// Newest first, no duplicates. Pinned clips stay until they are unpinned and do not count towards `limit`.
public struct ClipHistory: Sendable {
    public let limit: Int
    public private(set) var items: [Clip] = []
    public init(limit: Int = 10, pinned: [Clip] = []) { self.limit = limit; items = pinned }
    public var recent: [Clip] { items.filter { !$0.pinned } }
    public var pinned: [Clip] { items.filter(\.pinned) }

    /// Returns the clips that fell out so their files can be removed.
    public mutating func add(_ clip: Clip) -> [Clip] {
        var new = clip
        let same = items.filter { $0.sameContent(as: clip) }
        new.pinned = clip.pinned || same.contains(where: \.pinned)
        items.removeAll { $0.sameContent(as: clip) }
        items.insert(new, at: 0)
        return same + trim()
    }
    private mutating func trim() -> [Clip] {
        let extra = Set(recent.dropFirst(limit).map(\.id)); defer { items.removeAll { extra.contains($0.id) } }
        return items.filter { extra.contains($0.id) }
    }
    /// Unpinning can push the oldest clip out.
    public mutating func pin(_ id: UUID, _ on: Bool) -> [Clip] {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return [] }
        items[i].pinned = on
        return trim()
    }
    public mutating func replace(_ id: UUID, _ content: Clip.Content) { if let i = items.firstIndex(where: { $0.id == id }) { items[i].content = content } }
    public mutating func remove(_ id: UUID) -> Clip? {
        items.firstIndex { $0.id == id }.map { items.remove(at: $0) }
    }
    /// Pinned clips stay.
    public mutating func clear() -> [Clip] { defer { items.removeAll { !$0.pinned } }; return recent }
}

/// Makes copied text easier to read, or shorter. Order and numbers in JSON stay exactly as they were.
public enum TextTidy: String, CaseIterable, Sendable {
    case json = "Format JSON", minify = "Shorten JSON", xml = "Format XML", jwt = "Read token (JWT)", url = "Decode %20 text", base64 = "Decode Base64", trim = "Trim spaces and empty lines", oneLine = "Join into one line"

    public static func options(for s: String) -> [TextTidy] { s.utf8.count > 1_000_000 ? [] : allCases.filter { o in o.apply(s).map { $0 != s } ?? false } }

    public func apply(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .json: return Self.json(t, pretty: true)
        case .minify: return Self.json(t, pretty: false)
        case .xml:
            guard t.hasPrefix("<"), !t.uppercased().contains("<!DOCTYPE"), let d = try? XMLDocument(xmlString: t, options: [.nodePreserveCDATA]) else { return nil }
            return d.xmlString(options: [.nodePrettyPrint])
        case .jwt:
            let p = t.split(separator: ".", omittingEmptySubsequences: false)
            guard p.count == 3, let h = Self.decode64(String(p[0])), let b = Self.decode64(String(p[1])), let a = Self.json(h, pretty: true), let c = Self.json(b, pretty: true) else { return nil }
            return a + "\n" + c
        case .url: return t.contains("%") ? t.removingPercentEncoding : nil
        case .base64: return t.count >= 8 && t.count % 4 == 0 && t.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) }) ? Self.decode64(t).flatMap { x in x.unicodeScalars.allSatisfy { $0.value >= 32 || [9, 10, 13].contains($0.value) } ? x : nil } : nil
        case .trim:
            var out: [String] = []
            for l in s.components(separatedBy: .newlines) { let x = String(l.reversed().drop(while: \.isWhitespace).reversed()); if !x.isEmpty || !(out.last ?? "").isEmpty { out.append(x) } }
            while out.last == "" { out.removeLast() }
            return out.joined(separator: "\n")
        case .oneLine: return t.contains("\n") && Self.json(t, pretty: false) == nil ? t.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ") : nil
        }
    }
    static func decode64(_ s: String) -> String? {
        var x = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/"); while x.count % 4 != 0 { x += "=" }
        return Data(base64Encoded: x).flatMap { String(data: $0, encoding: .utf8) }
    }
    static func json(_ s: String, pretty: Bool) -> String? {
        guard let f = s.first, f == "{" || f == "[", (try? JSONSerialization.jsonObject(with: Data(s.utf8))) != nil else { return nil }
        var out = "", depth = 0, quoted = false, escaped = false
        let c = Array(s.unicodeScalars)
        func line() { if pretty { out += "\n" + String(repeating: "  ", count: depth) } }
        for (i, x) in c.enumerated() {
            if quoted { out.unicodeScalars.append(x); if escaped { escaped = false } else if x == "\\" { escaped = true } else if x == "\"" { quoted = false }; continue }
            switch x {
            case "\"": quoted = true; out += "\""
            case "{", "[":
                out.unicodeScalars.append(x)
                let next = c[(i + 1)...].first { !$0.properties.isWhitespace }
                depth += 1; if next != "}", next != "]" { line() }
            case "}", "]":
                depth -= 1
                let before = c[..<i].last { !$0.properties.isWhitespace }
                if before != "{", before != "[" { line() }
                out.unicodeScalars.append(x)
            case ",": out += ","; line()
            case ":": out += pretty ? ": " : ":"
            default: if !x.properties.isWhitespace { out.unicodeScalars.append(x) }
            }
        }
        return out
    }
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

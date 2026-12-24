import CryptoKit
import Foundation

public struct Login: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID(), title = "", url = "", user = "", password = "", notes = "", changed = Date.now
    public init(title: String = "", url: String = "", user: String = "", password: String = "", notes: String = "") {
        self.title = title; self.url = url; self.user = user; self.password = password; self.notes = notes
    }
}

public enum VaultBox {
    public static func seal(_ items: [Login], key: SymmetricKey) throws -> Data { try AES.GCM.seal(JSONEncoder().encode(items), using: key).combined! }
    public static func open(_ data: Data, key: SymmetricKey) throws -> [Login] { try JSONDecoder().decode([Login].self, from: AES.GCM.open(.init(combined: data), using: key)) }
    /// Both sides reach the same key: one with the private key, one with a throwaway key that is not kept.
    public static func wrapKey(_ s: SharedSecret, salt: Data) -> SymmetricKey {
        s.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("DevTools vault".utf8), outputByteCount: 32)
    }
}

public enum PasswordMaker {
    public static func make(length: Int, digits: Bool = true, symbols: Bool = true) -> String {
        // Characters that look alike are left out.
        let letters = [Array("abcdefghijkmnpqrstuvwxyz"), Array("ABCDEFGHJKLMNPQRSTUVWXYZ")]
        let sets = letters + (digits ? [Array("23456789")] : []) + (symbols ? [Array("!@#$%&*-_=+?")] : [])
        var g = SystemRandomNumberGenerator()
        var out = sets.map { $0.randomElement(using: &g)! }
        let all = sets.flatMap { $0 }
        while out.count < length { out.append(all.randomElement(using: &g)!) }
        out.shuffle(using: &g)
        return String(out.prefix(length))
    }
}

/// Reads and writes the file format that Apple Passwords, Chrome and most managers share.
public enum LoginCSV {
    public static func parse(_ text: String) -> [Login] {
        let rows = table(text)
        guard let head = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) else { return [] }
        func col(_ names: String...) -> Int? { head.firstIndex { names.contains($0) } }
        let t = col("title", "name"), u = col("url", "website", "login_uri"), n = col("username", "user", "login", "login_username"), p = col("password", "login_password"), o = col("notes", "note")
        guard let p else { return [] }
        return rows.dropFirst().compactMap { r in
            func at(_ i: Int?) -> String { i.flatMap { r.indices.contains($0) ? r[$0] : nil } ?? "" }
            guard !at(p).isEmpty else { return nil }
            let url = at(u)
            return Login(title: at(t).isEmpty ? (URL(string: url)?.host() ?? url) : at(t), url: url, user: at(n), password: at(p), notes: at(o))
        }
    }
    public static func write(_ items: [Login]) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return "Title,URL,Username,Password,Notes\n" + items.map { [$0.title, $0.url, $0.user, $0.password, $0.notes].map(q).joined(separator: ",") }.joined(separator: "\n") + "\n"
    }
    static func table(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false
        // Unicode scalars, because Swift reads a Windows line end as one character.
        let s = Array(text.unicodeScalars); var i = s.first?.value == 0xFEFF ? 1 : 0
        func endRow() { row.append(cell); cell = ""; if row != [""] { rows.append(row) }; row = [] }
        while i < s.count {
            let c = s[i]
            if quoted {
                if c == "\"" { if i + 1 < s.count, s[i + 1] == "\"" { cell.unicodeScalars.append(c); i += 1 } else { quoted = false } } else { cell.unicodeScalars.append(c) }
            } else if c == "\"" { quoted = true } else if c == "," { row.append(cell); cell = "" } else if c == "\n" { endRow() } else if c != "\r" { cell.unicodeScalars.append(c) }
            i += 1
        }
        if !cell.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}

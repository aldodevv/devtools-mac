import Foundation

public struct BrewPackage: Identifiable, Equatable, Sendable {
    public let name: String, installed: String, latest: String, isCask: Bool, pinned: Bool
    public var id: String { (isCask ? "cask/" : "formula/") + name }
}

public enum BrewParser {
    private struct Root: Decodable { let formulae: [Item]; let casks: [Item] }
    private struct Item: Decodable {
        let name: String, installed: [String], current: String, pinned: Bool?
        enum K: String, CodingKey { case name, installed_versions, current_version, pinned }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            name = try c.decode(String.self, forKey: .name)
            installed = (try? c.decode([String].self, forKey: .installed_versions)) ?? [(try? c.decode(String.self, forKey: .installed_versions)) ?? "?"]
            current = try c.decode(String.self, forKey: .current_version)
            pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned)
        }
    }
    public static func outdated(_ data: Data) throws -> [BrewPackage] {
        let r = try JSONDecoder().decode(Root.self, from: data)
        func map(_ i: Item, _ cask: Bool) -> BrewPackage {
            BrewPackage(name: i.name, installed: i.installed.last ?? "?", latest: i.current, isCask: cask, pinned: i.pinned ?? false)
        }
        return r.formulae.map { map($0, false) } + r.casks.map { map($0, true) }
    }
}

public struct ListeningPort: Identifiable, Hashable, Sendable {
    public let port: Int, pid: Int32, process: String, address: String
    public var id: String { "\(pid):\(port)" }
}

public enum PortParser {
    /// Parses `lsof -nP -iTCP -sTCP:LISTEN -F pcn`.
    public static func parse(_ out: String) -> [ListeningPort] {
        var pid: Int32 = 0, name = "", seen = Set<String>(), result: [ListeningPort] = []
        for line in out.split(separator: "\n") {
            let value = String(line.dropFirst())
            switch line.first {
            case "p": pid = Int32(value) ?? 0
            case "c": name = value
            case "n":
                guard let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]) else { continue }
                let p = ListeningPort(port: port, pid: pid, process: name, address: String(value[..<colon]))
                if seen.insert(p.id).inserted { result.append(p) }
            default: break
            }
        }
        return result.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }
}

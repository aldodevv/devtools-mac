import Foundation

/// How a running program was started, from the kernel's own record.
public struct Launch: Equatable, Sendable {
    public let exec: String, args: [String], env: [String: String]
    public init(exec: String, args: [String], env: [String: String]) { self.exec = exec; self.args = args; self.env = env }

    /// The layout of KERN_PROCARGS2: a count, the program, padding, the arguments, then the environment.
    public init?(_ d: [UInt8]) {
        guard d.count > 8 else { return nil }
        let count = Int(d.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard count >= 0, count < 100_000 else { return nil }
        var i = 4
        func next() -> String? {
            guard i < d.count else { return nil }
            let e = d[i...].firstIndex(of: 0) ?? d.count
            defer { i = e + 1 }
            return String(decoding: d[i..<e], as: UTF8.self)
        }
        guard let p = next(), !p.isEmpty else { return nil }
        while i < d.count, d[i] == 0 { i += 1 }
        var a: [String] = [], e: [String: String] = [:]
        for _ in 0..<count { guard let s = next() else { break }; a.append(s) }
        while let s = next(), !s.isEmpty { if let q = s.firstIndex(of: "="), q != s.startIndex { e[String(s[..<q])] = String(s[s.index(after: q)...]) } }
        self.init(exec: p, args: a, env: e)
    }
}

/// Rules for servers that a developer started. Nothing here touches a process.
public enum ServerRules {
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish"]
    static let tools: Set<String> = ["npm", "npm-cli.js", "npx", "npx-cli.js", "pnpm", "pnpm.cjs", "yarn", "yarn.js", "bun", "bunx", "deno", "nodemon", "nodemon.js", "next", "vite", "vite.js", "turbo", "tsx", "ts-node", "ts-node-dev", "nest", "nest.js", "concurrently", "webpack", "ng", "astro", "nuxt", "remix", "expo",
                                         "make", "air", "cargo", "go", "uv", "poetry", "flask", "uvicorn", "gunicorn", "manage.py", "rails", "puma", "mix", "gradle", "mvn"]
    private static func base(_ s: String) -> String { (s as NSString).lastPathComponent }
    static func words(_ l: Launch) -> [String] { l.args.prefix(3).flatMap { $0.split(separator: " ").map(String.init) } }

    public static func isShellCommand(_ l: Launch) -> Bool { shells.contains(base(l.exec)) && l.args.dropFirst().first.map { $0.hasPrefix("-") && $0.contains("c") } == true }
    /// A program that starts the real server and would start it again, such as npm or nodemon.
    public static func isRunner(_ l: Launch) -> Bool { !shells.contains(base(l.exec)) && words(l).prefix(3).contains { tools.contains(base($0)) } }

    /// From the listening program up to the tool that started it. A shell window, an editor or an assistant is never part of it.
    /// `chain` starts with the listening program and continues with its parents.
    public static func root(_ chain: [(launch: Launch, sameFolder: Bool)]) -> Int {
        var best = 0
        for i in chain.indices.dropFirst() {
            guard chain[i].sameFolder else { break }
            if isRunner(chain[i].launch) { best = i } else if !isShellCommand(chain[i].launch) { break }
        }
        return best
    }
    public enum Restart: Equatable, Sendable { case program(String, [String]), shell(String) }
    /// nil when the program replaced its own command line, so it cannot be repeated safely.
    public static func restart(_ l: Launch) -> Restart? {
        guard let first = l.args.first else { return nil }
        if first.contains(" ") {
            let line = first.trimmingCharacters(in: .whitespaces), w = line.split(separator: " ").map(String.init)
            guard ["npm", "npx", "pnpm", "yarn", "bun"].contains(w[0]), line.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || " _:./@=-".contains($0)) }) else { return nil }
            return .shell(line)
        }
        return .program(l.exec, Array(l.args.dropFirst()))
    }
    /// Short enough for one line. Values that follow a secret-looking option are left out.
    public static func label(_ l: Launch) -> String {
        var out: [String] = [], hide = false
        for (i, a) in l.args.filter({ !$0.isEmpty }).prefix(8).enumerated() {
            if hide { hide = false; out.append("•••"); continue }
            let low = a.lowercased(), secret = ["token", "password", "secret", "apikey", "api-key", "api_key"].contains(where: low.contains)
            if secret, let e = a.firstIndex(of: "=") { out.append(a[...e] + "•••"); continue }
            hide = secret && a.hasPrefix("-")
            out.append(i < 2 && a.hasPrefix("/") ? base(a) : a)
        }
        return String((out.isEmpty ? base(l.exec) : out.joined(separator: " ")).prefix(120))
    }
}

public enum MeetingLink {
    static let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com", "meet.jit.si"]
    /// The first video call link in a calendar event.
    public static func find(_ texts: [String?]) -> URL? {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for case let t? in texts { for m in d.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
            if let u = m.url, u.scheme == "https", let h = u.host()?.lowercased(), hosts.contains(where: { h == $0 || h.hasSuffix("." + $0) }) { return u }
        } }
        return nil
    }
}

public struct LyricLine: Equatable, Sendable {
    public let at: Double, text: String
    /// Reads "[01:02.50] words". A line may carry several times.
    public static func parse(_ s: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for l in s.split(separator: "\n") {
            var rest = l[...], times: [Double] = []
            while rest.first == "[", let e = rest.firstIndex(of: "]") {
                let p = rest[rest.index(after: rest.startIndex)..<e].split(separator: ":")
                guard p.count == 2, let m = Double(p[0]), let x = Double(p[1]) else { break }
                times.append(m * 60 + x); rest = rest[rest.index(after: e)...]
            }
            let t = rest.trimmingCharacters(in: .whitespaces)
            out += times.map { LyricLine(at: $0, text: t) }
        }
        return out.sorted { $0.at < $1.at }
    }
    public static func index(_ l: [LyricLine], at t: Double) -> Int? { l.lastIndex { $0.at <= t } }
}

import Foundation

public enum ConfigKind: String, Sendable { case zsh, netrc, json, toml, markdown, other
    public static func of(_ path: String) -> ConfigKind {
        let n = (path as NSString).lastPathComponent.lowercased()
        if [".zshrc", ".zprofile", ".zshenv", ".zlogin", ".zlogout"].contains(n) || n.hasSuffix(".zsh") { return .zsh }
        if n == ".netrc" { return .netrc }
        if n.hasSuffix(".json") { return .json }
        if n.hasSuffix(".toml") { return .toml }
        return n.hasSuffix(".md") ? .markdown : .other
    }
    /// Tools refuse these files, or leak secrets, when others can read them.
    public static func isSecret(_ path: String) -> Bool {
        [".netrc", ".npmrc", ".pypirc", "credentials", ".env"].contains((path as NSString).lastPathComponent.lowercased())
    }
}

public enum ConfigCheck {
    /// nil when the text is fine. Shell files are checked by zsh itself.
    public static func problem(_ text: String, _ kind: ConfigKind) -> String? {
        switch kind {
        case .json:
            do { _ = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]); return nil }
            catch { return ((error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String) ?? "Not valid JSON" }
        case .netrc: return netrc(text)
        default: return nil
        }
    }
    static func netrc(_ text: String) -> String? {
        let known: Set<String> = ["login", "password", "account"]
        var open = false, tokens: [String] = [], macro = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            // A macro runs until the next empty line.
            if macro { if line.allSatisfy(\.isWhitespace) { macro = false }; continue }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") { continue }
            let words = t.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.first == "macdef" { macro = true; continue }
            tokens += words
        }
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            if t == "default" { open = true; i += 1; continue }
            guard t == "machine" || known.contains(t) else { return "Unknown word “\(t.count > 3 ? String(t.prefix(2)) + "…" : t)”. Expected machine, login or password" }
            if t != "machine", !open { return "“\(t)” comes before any machine" }
            guard i + 1 < tokens.count else { return "“\(t)” has no value" }
            if t == "machine" { open = true }
            i += 2
        }
        return nil
    }
}

/// The block that lets open terminals load a saved change by themselves.
public enum ReloadHook {
    public static let start = "# >>> DevTools reload >>>", end = "# <<< DevTools reload <<<"
    public static func block(stamp: String) -> String {
        """
        \(start)
        # Loads your config again in open terminals after you save it in DevTools.
        zmodload -F zsh/stat b:zstat 2>/dev/null
        _devtools_reload() {
          local -a _dt; zstat -A _dt +mtime -- "\(stamp)" 2>/dev/null || return 0
          if [[ -n $_devtools_seen && $_dt[1] != $_devtools_seen ]]; then
            typeset -g _devtools_seen=$_dt[1]
            [[ -r ~/.zprofile ]] && source ~/.zprofile
            [[ -r ~/.zshrc ]] && source ~/.zshrc
            print -P '%F{green}Config reloaded%f'
          fi
          typeset -g _devtools_seen=$_dt[1]
        }
        autoload -Uz add-zsh-hook && add-zsh-hook precmd _devtools_reload
        \(end)
        """
    }
    public static func installed(_ text: String) -> Bool { text.contains(start) && text.contains(end) }
    public static func add(_ text: String, stamp: String) -> String {
        let t = remove(text)
        return t + (t.isEmpty || t.hasSuffix("\n") ? "" : "\n") + "\n" + block(stamp: stamp) + "\n"
    }
    public static func remove(_ text: String) -> String {
        guard let a = text.range(of: start), let b = text.range(of: end, range: a.upperBound..<text.endIndex) else { return text }
        var head = String(text[..<a.lowerBound]), tail = String(text[b.upperBound...])
        if tail.hasPrefix("\n") { tail.removeFirst() }
        if head == "\n" || head.hasSuffix("\n\n") { head.removeLast() }
        return head + tail
    }
}

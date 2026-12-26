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
    public static func remove(_ text: String) -> String { HookBlock.remove(text, start, end) }
}

enum HookBlock {
    static func add(_ text: String, _ block: String) -> String { text + (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + "\n" + block + "\n" }
    static func remove(_ text: String, _ start: String, _ end: String) -> String {
        guard let a = text.range(of: start), let b = text.range(of: end, range: a.upperBound..<text.endIndex) else { return text }
        var head = String(text[..<a.lowerBound]), tail = String(text[b.upperBound...])
        if tail.hasPrefix("\n") { tail.removeFirst() }
        if head == "\n" || head.hasSuffix("\n\n") { head.removeLast() }
        return head + tail
    }
}

/// Lets terminals tell the island that a build started and ended. Only the first words of the command are written, never its values.
public enum BuildHook {
    public static let start = "# >>> DevTools builds >>>", end = "# <<< DevTools builds <<<"
    public static func block(folder: String) -> String {
        """
        \(start)
        # Shows running builds in the DevTools island.
        zmodload zsh/datetime 2>/dev/null
        _devtools_build_start() {
          typeset -g _devtools_build=
          case "$1" in
            (flutter\\ build*|dart\\ compile*|*gradlew\\ *|gradle\\ *|npm\\ run\\ build*|npm\\ install*|npm\\ ci*|pnpm\\ *build*|pnpm\\ install*|yarn\\ build*|yarn\\ install*|bun\\ run\\ build*|xcodebuild\\ *|swift\\ build*|swift\\ test*|cargo\\ build*|cargo\\ test*|go\\ build*|go\\ test*|pod\\ install*|docker\\ build*|docker\\ compose\\ build*|make|make\\ *|*/build.sh*)
              [[ -d "\(folder)" ]] || return 0
              typeset -g _devtools_build="\(folder)/$$"
              local -a _dt=(${=1%%$'\\n'*})
              print -r -- "${_dt[1]:t} ${_dt[2]} ${_dt[3]}"$'\\n'"${PWD:t}"$'\\n'"$EPOCHREALTIME" > "$_devtools_build.run" 2>/dev/null ;;
          esac
          return 0
        }
        _devtools_build_end() {
          local _dt_s=$?
          [[ -n $_devtools_build ]] || return 0
          print -r -- "$_dt_s"$'\\n'"$EPOCHREALTIME" >> "$_devtools_build.run" 2>/dev/null && mv -f "$_devtools_build.run" "$_devtools_build.done" 2>/dev/null
          typeset -g _devtools_build=
          return 0
        }
        autoload -Uz add-zsh-hook && add-zsh-hook preexec _devtools_build_start && add-zsh-hook precmd _devtools_build_end
        \(end)
        """
    }
    public static func installed(_ text: String) -> Bool { text.contains(start) && text.contains(end) }
    public static func add(_ text: String, folder: String) -> String { HookBlock.add(remove(text), block(folder: folder)) }
    public static func remove(_ text: String) -> String { HookBlock.remove(text, start, end) }
}
public struct BuildRun: Equatable, Sendable {
    public let command: String, folder: String, started: Date, status: Int32?, ended: Date?
    public init?(_ text: String) {
        let l = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard l.count >= 3, let t = Double(l[2]) else { return nil }
        // A long option can hold a value, so only plain words are shown.
        command = l[0].split(separator: " ").filter { !$0.hasPrefix("-") && !$0.contains("=") }.joined(separator: " "); folder = l[1]; started = Date(timeIntervalSince1970: t)
        status = l.count > 3 ? Int32(l[3]) : nil; ended = l.count > 4 ? Double(l[4]).map(Date.init(timeIntervalSince1970:)) : nil
    }
}

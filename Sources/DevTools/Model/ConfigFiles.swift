import AppKit
import DevToolsCore
import Observation

struct ConfigFile: Identifiable, Hashable {
    var id: String { path }
    let path: String, group: String, name: String
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
    var kind: ConfigKind { .of(path) }
    var secret: Bool { ConfigKind.isSecret(path) }
}

/// Finds, edits and checks the settings files that live as text in the home folder.
@MainActor @Observable
final class ConfigStore {
    static let shared = ConfigStore()
    private(set) var groups: [(name: String, files: [ConfigFile])] = []
    private(set) var file: ConfigFile?
    var text = ""
    private(set) var saved = ""
    private(set) var status: (text: String, good: Bool)?
    private(set) var locked = false
    private(set) var working = false
    private(set) var hook = false
    var dirty: Bool { file != nil && !locked && text != saved }
    @ObservationIgnored private var stamp: Date?
    private static let home = URL.homeDirectory.path
    private static let support = URL.applicationSupportDirectory.appending(path: "DevTools")
    static let reload = support.appending(path: "reload").path
    private static let backups = support.appending(path: "Config backups")

    /// Single files are always offered, even before they exist. Folders list what is inside.
    private static let known: [(String, [String], [String])] = [
        ("Shell", [".zshrc", ".zprofile", ".zshenv"], []),
        ("Accounts & Git", [".netrc", ".gitconfig", ".ssh/config", ".npmrc", ".yarnrc"], []),
        ("Claude", [".claude/CLAUDE.md", ".claude/RTK.md", ".claude/settings.json"], [".claude/agents", ".claude/rules", ".claude/commands", ".claude/skills"]),
        ("Codex", [".codex/AGENTS.md", ".codex/config.toml", ".codex/hooks.json"], [".codex/skills"]),
        ("Gemini & Antigravity", [".gemini/GEMINI.md", ".gemini/settings.json", ".gemini/config/mcp_config.json"], [".gemini/config/rules", ".gemini/rules"]),
        ("Kiro", [".kiro/settings/mcp.json", ".kiro/settings/permissions.yaml"], [".kiro/steering"]),
        ("Cursor & VS Code", [".cursor/mcp.json", ".cursor/hooks.json", ".vscode/settings.json"], [".cursor/rules", ".vscode/rules"]),
        ("Shared agents", [".agentignore"], [".agents/rules", ".agents/skills", ".agent/rules"]),
    ]
    private static let optional: Set<String> = [".zshenv", ".npmrc", ".yarnrc", ".claude/RTK.md"]
    var custom: [String] = UserDefaults.standard.stringArray(forKey: "config.custom") ?? [] { didSet { UserDefaults.standard.set(custom, forKey: "config.custom") } }

    func load() {
        let fm = FileManager.default
        groups = Self.known.compactMap { name, files, folders in
            var out = files.map { ConfigFile(path: "\(Self.home)/\($0)", group: name, name: $0 == ".ssh/config" ? $0 : ($0 as NSString).lastPathComponent) }
                .filter { f in f.exists || (name == "Shell" || name == "Accounts & Git") && !Self.optional.contains(String(f.path.dropFirst(Self.home.count + 1))) }
            for d in folders {
                let base = "\(Self.home)/\(d)", kind = (d as NSString).lastPathComponent
                for n in ((try? fm.contentsOfDirectory(atPath: base)) ?? []).sorted() where !n.hasPrefix(".") {
                    var dir: ObjCBool = false
                    let p = "\(base)/\(n)"
                    guard fm.fileExists(atPath: p, isDirectory: &dir) else { continue }
                    if dir.boolValue { let s = p + "/SKILL.md"; if fm.fileExists(atPath: s) { out.append(ConfigFile(path: s, group: name, name: "\(kind)/\(n)")) } }
                    else { out.append(ConfigFile(path: p, group: name, name: "\(kind)/\(n)")) }
                }
            }
            return out.isEmpty ? nil : (name, out)
        }
        let mine = custom.map { ConfigFile(path: $0, group: "Added by you", name: ($0 as NSString).lastPathComponent) }
        if !mine.isEmpty { groups.append(("Added by you", mine)) }
        hook = ReloadHook.installed((try? String(contentsOfFile: Self.home + "/.zshrc", encoding: .utf8)) ?? "")
    }

    func open(_ f: ConfigFile?) {
        file = f; status = nil; text = ""; saved = ""; stamp = nil; locked = false
        guard let f else { return }
        // Contents of files with passwords appear only after Touch ID.
        if f.secret { locked = true } else { read(f) }
    }
    func unlock() async {
        guard let f = file, locked, await Unlock.ask("show \(f.name)"), file == f else { return }
        locked = false; read(f)
    }
    private func read(_ f: ConfigFile) {
        guard f.exists else { status = ("This file does not exist yet. Saving creates it.", true); return }
        guard let t = try? String(contentsOfFile: f.path, encoding: .utf8) else { status = ("This file is not readable text.", false); locked = true; return }
        text = t; saved = t; stamp = Self.modified(f.path)
    }
    private static func modified(_ p: String) -> Date? { (try? FileManager.default.attributesOfItem(atPath: (p as NSString).resolvingSymlinksInPath))?[.modificationDate] as? Date }
    func revert() { text = saved; status = nil }

    /// Checks first, keeps the old version, writes, then lets a fresh shell load the result.
    func save(force: Bool = false) async {
        guard let f = file, !locked, !working else { return }
        working = true; defer { working = false }
        let t = text
        if f.exists, Self.modified(f.path) != stamp { status = ("Another program changed this file. Open it again to see the new version.", false); return }
        if !force, let p = await Self.check(t, f.kind) { status = (p, false); return }
        do { try Self.write(t, to: f.path, secret: f.secret) } catch { status = (error.localizedDescription, false); return }
        guard file == f else { return }
        saved = t; stamp = Self.modified(f.path)
        load()
        guard f.kind == .zsh else { status = (Self.note(f), true); return }
        status = ("Saved. Loading it in a new shell…", true)
        let start = Date(), r = await Self.source(f.path)
        guard file == f else { return }
        if r.ok, r.output.isEmpty { status = ("Saved and loaded in \(Fmt.num(Date.now.timeIntervalSince(start), 1)) s. \(hook ? "Open terminals load it at their next prompt." : "New terminals use it.")", true) }
        else { status = ("Saved, but the shell reports: \(r.output.isEmpty ? "exit \(r.status)" : String(r.output.prefix(400)))", false) }
        touchStamp()
    }
    private static func note(_ f: ConfigFile) -> String {
        switch f.kind {
        case .netrc: "Saved. Only you can read it. Tools read it at every connection."
        case .json, .toml: "Saved and valid. The app reads it when it starts again."
        default: "Saved. It is used from the next session or command."
        }
    }
    static func check(_ text: String, _ kind: ConfigKind) async -> String? {
        if let p = ConfigCheck.problem(text, kind) { return p }
        guard kind == .zsh else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard FileManager.default.createFile(atPath: tmp.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return "Could not check the file" }
        let r = await Shell.run("/bin/zsh", ["-n", tmp.path], mergeErrors: true, timeout: 5)
        return r.ok ? nil : r.output.replacingOccurrences(of: tmp.path + ":", with: "Line ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// A login shell that also reads .zshrc, the same as a new terminal window.
    static func source(_ path: String) async -> Shell.Result {
        let r = await Shell.run("/bin/zsh", ["-lic", "exit 0"], env: ["TERM": "dumb"], mergeErrors: true, timeout: 15)
        let noise = r.output.split(separator: "\n").filter { !$0.contains("can't set tty pgrp") && !$0.contains("no job control") && !$0.allSatisfy(\.isWhitespace) }
        return .init(status: r.status, output: noise.joined(separator: "\n"))
    }
    static func write(_ text: String, to path: String, secret: Bool) throws {
        let fm = FileManager.default, real = (path as NSString).resolvingSymlinksInPath
        if fm.fileExists(atPath: real) {
            try fm.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let base = path.replacingOccurrences(of: home + "/", with: "").replacingOccurrences(of: "/", with: "__")
            let b = backups.appending(path: "\(base)@\(Int(Date.now.timeIntervalSince1970 * 1000))")
            guard fm.createFile(atPath: b.path, contents: try Data(contentsOf: URL(filePath: real)), attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
            for old in versions(path).dropFirst(10) { try? fm.removeItem(at: old) }
        } else { try fm.createDirectory(atPath: (real as NSString).deletingLastPathComponent, withIntermediateDirectories: true) }
        let mode = secret ? 0o600 : ((try? fm.attributesOfItem(atPath: real))?[.posixPermissions] as? Int ?? 0o644)
        // The new file has its final permissions before it gets any content, and replaces the old one in one step.
        let tmp = real + ".devtools-\(UUID().uuidString.prefix(8))"
        guard fm.createFile(atPath: tmp, contents: Data(text.utf8), attributes: [.posixPermissions: mode]) else { throw CocoaError(.fileWriteNoPermission) }
        guard rename(tmp, real) == 0 else { let e = errno; unlink(tmp); throw POSIXError(.init(rawValue: e) ?? .EIO) }
    }
    static func versions(_ path: String) -> [URL] {
        let base = path.replacingOccurrences(of: home + "/", with: "").replacingOccurrences(of: "/", with: "__") + "@"
        return ((try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix(base) }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    static func date(_ backup: URL) -> Date { Date(timeIntervalSince1970: (Double(backup.lastPathComponent.split(separator: "@").last ?? "") ?? 0) / 1000) }
    /// Puts the old text in the editor. Nothing changes until it is saved.
    func restore(_ b: URL) { if !locked, let t = try? String(contentsOf: b, encoding: .utf8) { text = t; status = ("Older version loaded. Save to use it.", true) } }

    func create(_ name: String, in folder: String) {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, !clean.contains("/"), clean != ".", clean != ".." else { status = ("Choose a name without “/”.", false); return }
        let p = "\(Self.home)/\(folder.isEmpty ? "" : folder + "/")\(clean)"
        guard !FileManager.default.fileExists(atPath: p) else { status = ("\(clean) already exists.", false); return }
        do { try Self.write("", to: p, secret: ConfigKind.isSecret(p)) } catch { status = (error.localizedDescription, false); return }
        load()
        if !groups.contains(where: { $0.files.contains { $0.path == p } }) { custom.append(p); load() }
        open(groups.flatMap(\.files).first { $0.path == p })
    }
    func add(_ u: URL) { if !groups.contains(where: { $0.files.contains { $0.path == u.path } }) { custom.append(u.path); load() }; open(groups.flatMap(\.files).first { $0.path == u.path }) }
    func delete(_ f: ConfigFile) {
        do { try FileManager.default.trashItem(at: URL(filePath: f.path), resultingItemURL: nil) } catch { status = (error.localizedDescription, false); return }
        custom.removeAll { $0 == f.path }; open(nil); load()
    }

    /// Adds or removes the small block in .zshrc that makes open terminals pick up changes.
    func setHook(_ on: Bool) async {
        let p = Self.home + "/.zshrc", old = (try? String(contentsOfFile: p, encoding: .utf8)) ?? ""
        guard !dirty || file?.path != p else { status = ("Save or undo your changes to .zshrc first.", false); return }
        touchStamp(create: true)
        let new = on ? ReloadHook.add(old, stamp: Self.reload) : ReloadHook.remove(old)
        if let e = await Self.check(new, .zsh) { status = (e, false); return }
        do { try Self.write(new, to: p, secret: false) } catch { status = (error.localizedDescription, false); return }
        load(); if file?.path == p { open(file) }
        status = (on ? "Added to .zshrc. Terminals opened from now on reload by themselves." : "Removed from .zshrc.", true)
    }
    private func touchStamp(create: Bool = false) {
        let fm = FileManager.default
        if fm.fileExists(atPath: Self.reload) { try? fm.setAttributes([.modificationDate: Date.now], ofItemAtPath: Self.reload) }
        else if create { try? fm.createDirectory(at: Self.support, withIntermediateDirectories: true); fm.createFile(atPath: Self.reload, contents: nil) }
    }
    static let folders = [".claude/agents", ".claude/rules", ".claude/commands", ".agents/rules", ".gemini/config/rules", ".kiro/steering", ".cursor/rules", ".vscode/rules", ""]
}

import AppKit
import DevToolsCore
import Observation
import Security

struct InstalledApp: Identifiable, Hashable, Sendable {
    var id: String { url.path }
    let url: URL, bundleID: String, name: String, version: String
}
struct Leftover: Identifiable, Sendable {
    var id: String { url.path }
    let url: URL, reason: MatchReason?, bytes: UInt64
}

@MainActor @Observable
final class Uninstaller {
    static let shared = Uninstaller()
    private(set) var apps: [InstalledApp] = []
    func load() async {
        apps = await Task.detached(priority: .userInitiated) {
            let roots = [URL(filePath: "/Applications"), URL.homeDirectory.appending(path: "Applications")]
            var out: [InstalledApp] = []
            for r in roots {
                for u in DiskScan.children(r) {
                    let list = u.pathExtension == "app" ? [u] : (u.hasDirectoryPath ? DiskScan.children(u).filter { $0.pathExtension == "app" } : [])
                    for a in list {
                        // Safari is only a link to the sealed part of macOS.
                        guard (try? a.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true, let b = Bundle(url: a), let id = b.bundleIdentifier, id != AppID.app else { continue }
                        let i = b.infoDictionary ?? [:]
                        out.append(InstalledApp(url: a, bundleID: id, name: a.deletingPathExtension().lastPathComponent, version: i["CFBundleShortVersionString"] as? String ?? ""))
                    }
                }
            }
            return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }.value
    }

    /// Everything in the folders where apps keep data, with the name to match on.
    nonisolated static func entries() -> [(URL, String)] {
        let user = ["Application Support", "Caches", "Preferences", "Preferences/ByHost", "Containers", "Group Containers", "Logs", "Saved Application State", "HTTPStorages",
                    "WebKit", "LaunchAgents", "Application Scripts", "Cookies", "Logs/DiagnosticReports"].map { URL.homeDirectory.appending(path: "Library/\($0)") }
        let system = ["Application Support", "Caches", "Preferences", "LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools", "Logs"].map { URL(filePath: "/Library/\($0)") }
        var entries = (user + system).flatMap(DiskScan.children).map { ($0, $0.lastPathComponent) }
        entries += DiskScan.children(URL.homeDirectory).filter { $0.lastPathComponent.hasPrefix(".") }.map { ($0, String($0.lastPathComponent.dropFirst())) }
        return entries
    }
    /// Other files of something that is not an installed app.
    nonisolated static func related(id: String, name: String) -> [URL] {
        let me = AppIdentity(bundleID: id, names: [name].filter { !$0.isEmpty })
        return entries().filter { LeftoverMatcher.match($0.1, app: me) != nil }.map(\.0)
    }

    /// Reads every folder once and matches all apps against it.
    nonisolated static func searchAll(_ apps: [InstalledApp]) -> [String: [(URL, MatchReason)]] {
        let entries = entries()
        let ids = Set(apps.map(\.bundleID))
        return Dictionary(apps.map { app in
            let info = Bundle(url: app.url)?.infoDictionary ?? [:]
            let names = [app.name, info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String].compactMap { $0 }
            let me = AppIdentity(bundleID: app.bundleID, names: Array(Set(names)), groups: groups(app.url)), others = ids.subtracting([app.bundleID])
            return (app.url.path, entries.compactMap { u, n in LeftoverMatcher.match(n, app: me, otherIDs: others).map { (u, $0) } }
                // Names like “Developer” also belong to macOS folders. For Apple apps only an exact match counts.
                .filter { !app.bundleID.hasPrefix("com.apple.") || $0.1 == .bundleID })
        }, uniquingKeysWith: { a, _ in a })
    }
    nonisolated private static func groups(_ url: URL) -> [String] {
        var code: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return [] }
        let e = (info as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        return e?["com.apple.security.application-groups"] as? [String] ?? []
    }
}

@MainActor @Observable
final class Brew {
    static let shared = Brew()
    private(set) var packages: [BrewPackage] = []
    private(set) var busy: String?
    private(set) var log: [String] = []
    private(set) var checked: Date?
    private(set) var error: String?
    let path = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    private static let env = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_COLOR": "1", "NONINTERACTIVE": "1"]

    private func run(_ title: String, _ args: [String]) async -> Bool {
        guard let path else { return false }
        busy = title
        let r = await Shell.run(path, args, env: Self.env, mergeErrors: true) { line in
            Task { @MainActor in
                let b = Brew.shared
                b.log.append(line); if b.log.count > 400 { b.log.removeFirst(100) }
            }
        }
        busy = nil
        if !r.ok { error = "\(title) failed. The log has the details." }
        return r.ok
    }
    func check(update: Bool) async {
        guard let path, busy == nil else { return }
        error = nil
        if update { log = []; _ = await run("Updating Homebrew", ["update"]) }
        busy = "Checking versions"
        let r = await Shell.run(path, ["outdated", "--json=v2"], env: Self.env)
        busy = nil
        do { packages = try BrewParser.outdated(Data(r.output.utf8)); checked = .now } catch { self.error = "Homebrew's answer could not be read." }
    }
    /// Names go to brew as separate arguments, never through a shell.
    func upgrade(_ list: [BrewPackage]) async {
        guard busy == nil else { return }
        log = []; error = nil
        for (cask, flag) in [(false, "--formula"), (true, "--cask")] {
            let names = list.filter { $0.isCask == cask && !$0.pinned }.map(\.name)
            if !names.isEmpty { _ = await run("Upgrading \(names.count == 1 ? names[0] : "\(names.count) packages")", ["upgrade", flag] + names) }
        }
        let failed = error
        await check(update: false)
        if let failed { error = failed }
    }
    func cleanup() async { log = []; error = nil; _ = await run("Removing old versions", ["cleanup"]) }
}

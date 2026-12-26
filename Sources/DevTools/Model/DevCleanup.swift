import AppKit
import DevToolsCore
import Observation

struct DevItem: Identifiable, Equatable, Sendable {
    enum Group: String, CaseIterable, Sendable { case project = "Projects", cache = "Downloads & caches", sdk = "Simulators & SDK versions" }
    let id: String, group: Group, title: String, note: String, owner: String
    var bytes: UInt64
    /// Set for simulators, which have no folder to move to the Trash.
    var simulator: SimulatorInfo?
    /// Holds something that does not come back by itself, or is still in use.
    var warning: String?
    var url: URL { URL(filePath: id) }
}
struct DevProject: Identifiable, Equatable, Sendable { var id: String { path }; let path: String, name: String, changed: Date?; var items: [DevItem]; var bytes: UInt64 { items.reduce(0) { $0 + $1.bytes } } }

/// Finds what build tools can make again. It reads only when the page asks for it.
@MainActor @Observable
final class DevCleanup {
    static let shared = DevCleanup()
    private(set) var projects: [DevProject] = []
    private(set) var others: [DevItem] = []
    private(set) var scanning = false
    private(set) var scanned = false
    private(set) var working = false
    var message: String?
    var picked: Set<String> = []
    @ObservationIgnored private var flag = CancelFlag()

    var items: [DevItem] { projects.flatMap(\.items) + others }
    /// Everything that comes back by itself. Simulators and SDK versions are only picked by hand.
    var cleanable: [DevItem] { items.filter { $0.group != .sdk && $0.warning == nil } }
    var pickedItems: [DevItem] { items.filter { picked.contains($0.id) }.sorted { $0.bytes > $1.bytes } }
    static func total(_ l: [DevItem]) -> UInt64 { l.reduce(0) { $0 + $1.bytes } }

    struct Found: Sendable { var path: String, name: String, changed: Date?, items: [(URL, DevRules.Artifact)] }
    /// Walks the home folder without entering hidden folders, app bundles, packages or other disks.
    nonisolated static func walk(_ home: URL, _ flag: CancelFlag) -> (found: [Found], flutter: [String: [String]]) {
        let skip: Set<String> = ["Library", "Applications", "Movies", "Music", "Pictures", "Public", "fvm", "go", "Downloads"]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .volumeIdentifierKey, .isPackageKey]
        let disk = try? home.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        var out: [String: Found] = [:], flutter: [String: [String]] = [:]
        func visit(_ dir: URL, _ depth: Int, _ project: String?) {
            guard flag.p.pointee == 0, let list = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
            let names = Set(list.map(\.lastPathComponent)), mine = project ?? (depth > 0 && DevRules.isProject(names) ? dir.path : nil)
            for v in [".fvmrc", ".fvm/fvm_config.json"] { if let d = try? Data(contentsOf: dir.appending(path: v)), let x = DevRules.flutterVersion(d) { flutter[x, default: []].append(depth == 0 ? "your home folder setting" : dir.lastPathComponent) } }
            var newest = Date.distantPast
            for u in list {
                let n = u.lastPathComponent
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { continue }
                guard v.isDirectory == true else { if n != ".DS_Store", let m = v.contentModificationDate { newest = max(newest, m) }; continue }
                if depth == 0, skip.contains(n) { continue }
                if let a = DevRules.artifact(n, siblings: names, inside: { FileManager.default.fileExists(atPath: u.appending(path: $0).path) }) {
                    let p = mine ?? dir.path
                    out[p, default: Found(path: p, name: (p as NSString).lastPathComponent, changed: nil, items: [])].items.append((u, a))
                } else if !n.hasPrefix("."), depth < 7, v.isPackage != true, (v.volumeIdentifier as? NSObject) == disk, n != "node_modules" { visit(u, depth + 1, mine) }
            }
            if let p = mine, out[p] != nil || newest > .distantPast { out[p, default: Found(path: p, name: (p as NSString).lastPathComponent, changed: nil, items: [])].changed = max(out[p]?.changed ?? .distantPast, newest) }
        }
        visit(home, 0, nil)
        return (out.values.filter { !$0.items.isEmpty }, flutter)
    }
    /// A folder that git keeps is part of the project, whatever it is called.
    nonisolated static func tracked(_ u: URL) async -> Bool {
        let r = await Shell.run("/usr/bin/git", ["-c", "core.fsmonitor=false", "-C", u.deletingLastPathComponent().path, "ls-files", "--", u.lastPathComponent], timeout: 8)
        return r.ok && !r.output.isEmpty
    }

    func stop() { flag.cancel() }
    func scan() async {
        guard !scanning, !working else { return }
        scanning = true; scanned = false; message = nil; projects = []; others = []; picked = []
        let f = CancelFlag(); flag = f
        let h = URL.homeDirectory
        let (found, flutter) = await Task.detached(priority: .utility) { Self.walk(h, f) }.value
        for p in found where f.p.pointee == 0 {
            var titles: [String: DevRules.Artifact] = [:], urls: [URL] = []
            for (u, a) in p.items where await !Self.tracked(u) { titles[u.path] = a; urls.append(u) }
            await DiskScan.measure(urls, flag: f) { [self] n, _ in
                await MainActor.run {
                    guard n.bytes > 1_000_000, let a = titles[n.id] else { return }
                    let i = DevItem(id: n.id, group: .project, title: a.title, note: a.again, owner: p.name, bytes: n.bytes)
                    if let at = projects.firstIndex(where: { $0.path == p.path }) { projects[at].items.append(i) } else { projects.append(DevProject(path: p.path, name: p.name, changed: p.changed, items: [i])) }
                }
            }
        }
        if f.p.pointee == 0 { await tools(h, flutter, f) }
        for i in projects.indices { projects[i].items.sort { ($0.bytes, $1.id) > ($1.bytes, $0.id) } }
        projects.sort { ($0.bytes, $1.path) > ($1.bytes, $0.path) }; others.sort { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
        scanning = false; scanned = f.p.pointee == 0
        if !scanned { message = "Scan stopped. The list is incomplete." }
    }
    private func tools(_ h: URL, _ flutter: [String: [String]], _ f: CancelFlag) async {
        let net = "Downloaded again when needed"
        let caches: [(String, String, String)] = [
            (".gradle/caches", "Gradle packages", net), (".gradle/wrapper/dists", "Gradle versions", net), (".npm/_cacache", "npm packages", net), ("Library/pnpm/store", "pnpm packages", net), ("Library/Caches/Yarn", "Yarn packages", net),
            (".bun/install/cache", "Bun packages", net), (".pub-cache/hosted", "Dart packages", "Run flutter pub get in a project to download them again"), ("Library/Caches/CocoaPods", "CocoaPods downloads", net), (".cocoapods/repos", "CocoaPods index", net),
            (".cargo/registry", "Cargo packages", net), ("Library/Caches/pip", "pip packages", net), ("Library/Caches/go-build", "Go build cache", "Made again by the next build"), ("go/pkg/mod", "Go packages", net), ("Library/Caches/Homebrew", "Homebrew downloads", net),
            ("Library/Developer/Xcode/DerivedData", "Xcode builds", "Made again by the next build"), ("Library/Developer/Xcode/iOS DeviceSupport", "iPhone debug files", "Copied again when you connect the iPhone"), ("Library/Developer/CoreSimulator/Caches", "Simulator cache", "Made again when a simulator starts"),
        ]
        var meta: [String: DevItem] = [:]
        for (p, t, n) in caches { let u = h.appending(path: p); meta[u.path] = DevItem(id: u.path, group: .cache, title: t, note: n, owner: "~/" + p, bytes: 0) }
        for base in ["fvm/versions", ".fvm/versions"] { for u in DiskScan.children(h.appending(path: base)) {
            let v = u.lastPathComponent, used = Set(flutter[v] ?? []).sorted(), standard = ["fvm/default", ".fvm/default"].contains { h.appending(path: $0).resolvingSymlinksInPath().path == u.path }
            meta[u.path] = DevItem(id: u.path, group: .sdk, title: "Flutter \(v)", note: used.isEmpty ? "No project here asks for it. fvm install brings it back" : "Used by \(used.joined(separator: ", "))", owner: "fvm", bytes: 0,
                                   warning: used.isEmpty ? (standard ? "Your default Flutter version" : nil) : "\(used.joined(separator: ", ")) will not build without it")
        } }
        let sdk = h.appending(path: "Library/Android/sdk")
        for u in DiskScan.children(sdk.appending(path: "ndk")) { meta[u.path] = DevItem(id: u.path, group: .sdk, title: "Android NDK \(u.lastPathComponent)", note: "Gradle downloads it again if a project asks for it", owner: "Android SDK", bytes: 0) }
        for u in DiskScan.children(sdk.appending(path: "system-images")) { meta[u.path] = DevItem(id: u.path, group: .sdk, title: "Emulator image \(u.lastPathComponent)", note: "Download it again in Android Studio", owner: "Android SDK", bytes: 0, warning: "Emulators made from it stop working") }
        for u in DiskScan.children(h.appending(path: ".android/avd")).filter({ $0.pathExtension == "avd" }) { meta[u.path] = DevItem(id: u.path, group: .sdk, title: "Emulator \(u.deletingPathExtension().lastPathComponent)", note: "An Android emulator with its apps and data", owner: "Android", bytes: 0, warning: "Its apps and data are lost") }
        let known = meta
        await DiskScan.measure(known.values.map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }, flag: f) { [self] n, _ in
            await MainActor.run { if n.bytes > 1_000_000, var i = known[n.id] { i.bytes = n.bytes; others.append(i) } }
        }
        let r = await Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"], timeout: 20)
        for s in SimulatorInfo.parse(Data(r.output.utf8)) where s.bytes > 100_000_000 || !s.available {
            others.append(DevItem(id: "sim:" + s.udid, group: .sdk, title: "\(s.name), \(s.runtime)", note: s.available ? "Erased back to new. The simulator itself stays" : "Its iOS version is gone, so it cannot start", owner: "iOS Simulator", bytes: s.bytes, simulator: s,
                                  warning: s.booted ? "It is running and will be skipped" : s.available ? "Its apps and data are lost" : nil))
        }
    }

    func isPicked(_ p: DevProject) -> Bool { p.items.allSatisfy { picked.contains($0.id) } }
    func pick(_ l: [DevItem], _ on: Bool) { if on { picked.formUnion(l.map(\.id)) } else { picked.subtract(l.map(\.id)) } }

    func clean(_ list: [DevItem], forGood: Bool) async {
        guard !working else { return }
        working = true; message = nil; defer { working = false }
        var gone = Set<String>(), failed: [String] = []
        for i in list {
            if let s = i.simulator {
                // simctl refuses a running simulator, so nothing open is lost.
                let r = await Shell.run("/usr/bin/xcrun", ["simctl", s.available ? "erase" : "delete", s.udid], timeout: 120)
                if r.ok { gone.insert(i.id) } else { failed.append(i.title) }
                continue
            }
            // Go marks its downloads read-only.
            if forGood, i.id.hasSuffix("/go/pkg/mod") { await Shell.run("/bin/chmod", ["-R", "u+w", i.id]) }
            let r = forGood ? await Trash.delete([i.url]) : await Trash.move([i.url])
            if r.failed.isEmpty { gone.insert(i.id) } else { failed.append(i.title) }
        }
        let bytes = Self.total(list.filter { gone.contains($0.id) })
        for i in projects.indices { projects[i].items.removeAll { gone.contains($0.id) } }
        projects.removeAll { $0.items.isEmpty }; others.removeAll { gone.contains($0.id) }; picked.subtract(gone)
        message = (gone.isEmpty ? "Nothing was removed." : forGood ? "Freed \(Fmt.bytes(bytes))." : "Moved \(Fmt.bytes(bytes)) out of the way. Empty the Trash to free the space.") + (failed.isEmpty ? "" : " Could not remove \(failed.prefix(3).joined(separator: ", ")).")
        StorageStore.shared.refreshVolume()
    }
}

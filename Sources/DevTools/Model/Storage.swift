import AppKit
import CShim
import DevToolsCore
import Foundation
import Observation

struct DiskNode: Identifiable, Equatable, Sendable {
    var id: String { url.path }
    let url: URL
    let bytes: UInt64
    let isFolder: Bool
}

enum StorageKind: String, CaseIterable, Identifiable {
    case apps = "Apps", developer = "Developer", documents = "Documents", media = "Media"
    case appData = "App data", caches = "Caches & logs", other = "Other files", system = "macOS & unread"
    var id: String { rawValue }
}

final class CancelFlag: @unchecked Sendable {
    let p = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    init() { p.pointee = 0 }
    deinit { p.deallocate() }
    func cancel() { p.pointee = 1 }
}

enum DiskScan {
    static func children(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
    }
    /// Four at a time on background-friendly priority, so a scan does not heat the Mac up.
    static func measure(_ urls: [URL], flag: CancelFlag, each: @escaping @Sendable (DiskNode, UInt64) async -> Void) async {
        await withTaskGroup(of: Void.self) { g in
            var it = urls.makeIterator()
            func next() {
                guard let u = it.next(), flag.p.pointee == 0 else { return }
                g.addTask(priority: .utility) {
                    let r = dt_dir_size(u.path, flag.p)
                    let dir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                    await each(DiskNode(url: u, bytes: r.bytes, isFolder: dir), r.denied)
                }
            }
            for _ in 0..<4 { next() }
            while await g.next() != nil { next() }
        }
    }
}

/// One line in the list. Apps and folders share it so their sizes can be compared directly.
struct StorageRow: Identifiable, Equatable {
    var id: String { url.path }
    let url: URL
    let name: String
    let detail: String
    let bytes: UInt64
    let kind: StorageKind
    var app: InstalledApp?
    var tag: String?
    var expandable = false
    var rule = TrashRule.locked("")
    var depth = 0
}

/// Everything the info panel and the confirmation say about one item.
struct StorageInfo {
    let url: URL, name: String, bytes: UInt64, rule: TrashRule, owner: StorageOwner, facts: StorageFacts
    var app: InstalledApp?
    var running = false
}
/// Something that belongs to the same app or tool.
struct RelatedItem: Identifiable, Sendable {
    var id: String { url.path }
    let url: URL, bytes: UInt64, isApp: Bool
}

enum StorageFilter: Hashable { case all, safe, kind(StorageKind) }

@MainActor @Observable
final class StorageStore {
    static let shared = StorageStore()
    static let home = URL.homeDirectory
    private(set) var total: UInt64 = 0
    private(set) var free: UInt64 = 0
    private(set) var kinds: [StorageKind: UInt64] = [:]
    private(set) var scanning = false
    private(set) var scanned = false
    private(set) var denied: UInt64 = 0
    private(set) var children: [String: [DiskNode]] = [:]
    private(set) var loading: Set<String> = []
    private(set) var leftovers: [String: [Leftover]] = [:]
    private(set) var safeNodes: [DiskNode] = []
    var filter = StorageFilter.all
    var expanded: Set<String> = []
    var picked: Set<String> = []
    var message: String?
    private(set) var failures: [URL] = []
    /// The failed items were meant to be deleted, not moved.
    private(set) var failedForGood = false
    private(set) var moving = false
    private var top: [DiskNode] = []
    /// Built into macOS. Shown so nothing looks hidden, but macOS keeps it on a sealed, read-only volume.
    private var system: [DiskNode] = []
    private var apps: [String: InstalledApp] = [:]
    /// Which app a file belongs to, by path. The surest match wins.
    @ObservationIgnored private var owners: [String: String] = [:]
    /// Sizes of related items that are not in the list.
    private var measured: [String: UInt64] = [:]
    @ObservationIgnored private var flag = CancelFlag()

    var used: UInt64 { total > free ? total - free : 0 }

    func refreshVolume() {
        let v = try? URL(filePath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        total = UInt64(v?.volumeTotalCapacity ?? 0); free = UInt64(max(0, v?.volumeAvailableCapacityForImportantUsage ?? 0))
    }
    func stop() { flag.cancel() }

    private static let developer: Set<String> = [".gradle", ".npm", ".cargo", ".rustup", ".cache", ".pub-cache", ".android", ".cocoapods", ".m2", ".docker", ".orbstack",
                                                  ".bun", ".pnpm-store", ".yarn", ".nvm", ".local", ".fvm", "fvm", "code", "Developer", "Projects", "go", ".swiftpm", ".vscode", ".pyenv", ".rbenv", ".conda"]
    static func kind(_ u: URL) -> StorageKind {
        let p = u.path, h = home.path
        if p.hasPrefix("/Applications") || p.hasPrefix(h + "/Applications") { return .apps }
        if p.hasPrefix("/System") { return .system }
        if ["/Library/Caches", "/Library/Logs", "/Library/Updates"].contains(where: p.hasPrefix) { return .caches }
        if p.hasPrefix("/opt") || p.hasPrefix("/Library/Developer") || p.hasPrefix(h + "/Library/Developer") || p.hasPrefix(h + "/Library/Android") { return .developer }
        if p.hasPrefix("/Library/") { return .appData }
        if p.hasPrefix("/Users/Shared") { return .other }
        if p.hasPrefix(h + "/Library/Caches") || p.hasPrefix(h + "/Library/Logs") { return .caches }
        if p.hasPrefix(h + "/Library/") { return .appData }
        let n = p.dropFirst(h.count + 1).split(separator: "/").first.map(String.init) ?? ""
        if ["Movies", "Music", "Pictures"].contains(n) { return .media }
        if ["Desktop", "Documents", "Downloads"].contains(n) { return .documents }
        return developer.contains(n) ? .developer : .other
    }

    /// Runs to the end even when the page is closed, so half-finished totals are never shown as results.
    func scan() async {
        guard !scanning else { return }
        scanning = true; scanned = false; message = nil; failures = []; refreshVolume()
        let f = CancelFlag(); flag = f
        kinds = [:]; children = [:]; denied = 0; top = []; system = []; leftovers = [:]; owners = [:]; measured = [:]; safeNodes = []; expanded = []; picked = []
        await Uninstaller.shared.load()
        let list = Uninstaller.shared.apps
        apps = Dictionary(list.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        let h = Self.home, split = Set(["Library", "Applications"])
        let logs = ["Caches", "Logs"].map { h.appending(path: "Library/\($0)") }
        var roots = DiskScan.children(h).filter { !split.contains($0.lastPathComponent) }
        roots += DiskScan.children(h.appending(path: "Library")).filter { u in !logs.contains { $0.lastPathComponent == u.lastPathComponent } }
        roots += logs.flatMap(DiskScan.children)
        roots += DiskScan.children(URL(filePath: "/Applications")) + DiskScan.children(h.appending(path: "Applications"))
        roots += DiskScan.children(URL(filePath: "/Library")).filter { $0.lastPathComponent != "Apple" } + DiskScan.children(URL(filePath: "/Users/Shared"))
        roots += ["/opt/homebrew", "/usr/local"].map { URL(filePath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        await DiskScan.measure(roots, flag: f) { [self] n, bad in
            await MainActor.run {
                kinds[Self.kind(n.url), default: 0] += n.bytes; denied += bad
                if n.bytes > 0 { top.append(n) }
            }
        }
        if f.p.pointee == 0 {
            let known = kinds.values.reduce(0, +)
            kinds[.system] = used > known ? used - known : 0
            let builtIn = DiskScan.children(URL(filePath: "/System/Applications")).filter { $0.lastPathComponent != "Utilities" } + DiskScan.children(URL(filePath: "/System/Applications/Utilities"))
                + ["Desktop Pictures", "Screen Savers", "Fonts"].map { URL(filePath: "/System/Library/" + $0) }
            await DiskScan.measure(builtIn, flag: f) { [self] n, _ in await MainActor.run { if n.bytes > 0 { system.append(n) } } }
            // What belongs to each app, and which developer caches can go.
            let found = await Task.detached(priority: .utility) { Uninstaller.searchAll(list) }.value
            var owner: [String: [(String, MatchReason)]] = [:]
            for (app, items) in found { for (u, r) in items { owner[u.path, default: []].append((app, r)) } }
            let rank: [MatchReason: Int] = [.bundleID: 0, .bundlePrefix: 1, .appGroup: 2, .name: 3]
            owners = owner.compactMapValues { $0.min { (rank[$0.1]!, $0.0) < (rank[$1.1]!, $1.0) }?.0 }
            await DiskScan.measure(owner.keys.map { URL(filePath: $0) }, flag: f) { [self] n, _ in
                await MainActor.run { for (app, r) in owner[n.url.path] ?? [] { leftovers[app, default: []].append(Leftover(url: n.url, reason: r, bytes: n.bytes)) } }
            }
            let dev = ["Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/CoreSimulator/Caches", ".npm/_cacache", ".gradle/caches", ".bun/install/cache"]
                .map { h.appending(path: $0) } + DiskScan.children(h.appending(path: ".cache"))
            safeNodes = top.filter { StoragePolicy.rule($0.url.path, home: h.path) == .safe }
            await DiskScan.measure(dev.filter { FileManager.default.fileExists(atPath: $0.path) }, flag: f) { [self] n, _ in await MainActor.run { safeNodes.append(n) } }
            // A folder and its contents must not count twice.
            let outer = Set(StoragePolicy.roots(Set(safeNodes.map(\.id))))
            safeNodes = safeNodes.filter { $0.bytes > 1_000_000 && outer.contains($0.id) }
        }
        scanning = false; scanned = f.p.pointee == 0
        if !scanned { message = "Scan stopped. The numbers are incomplete." }
    }

    func toggle(_ r: StorageRow) {
        if expanded.remove(r.id) != nil { return }
        expanded.insert(r.id)
        guard r.app == nil, children[r.id] == nil, loading.insert(r.id).inserted else { return }
        Task {
            var out: [DiskNode] = []
            await DiskScan.measure(DiskScan.children(r.url), flag: CancelFlag()) { n, _ in await MainActor.run { out.append(n) } }
            children[r.id] = out.filter { $0.bytes > 0 }.sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
            loading.remove(r.id)
        }
    }

    #if DEBUG
    func debugOwners() async {
        await Uninstaller.shared.load()
        apps = Dictionary(Uninstaller.shared.apps.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        for (a, l) in Uninstaller.searchAll(Uninstaller.shared.apps) { for (u, r) in l { owners[u.path] = a; leftovers[a, default: []].append(Leftover(url: u, reason: r, bytes: 0)) } }
        leftovers = leftovers.mapValues { $0.map { Leftover(url: $0.url, reason: $0.reason, bytes: 1_000_000) } }
    }
    /// Real apps and made-up folders, so a render never reads private folders.
    func debugFill() async {
        refreshVolume(); await Uninstaller.shared.load()
        apps = Dictionary(Uninstaller.shared.apps.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        await DiskScan.measure(DiskScan.children(URL(filePath: "/Applications")), flag: CancelFlag()) { [self] n, _ in await MainActor.run { top.append(n) } }
        for (p, gb) in [("code", 61.0), ("Library/Containers", 22), ("Library/Application Support", 31), ("Downloads", 14), ("Movies", 9), ("Library/Caches/com.example.browser", 4.2), ("Library/Caches/pip", 1.1), (".gradle", 7)] {
            top.append(DiskNode(url: Self.home.appending(path: p), bytes: UInt64(gb * 1e9), isFolder: true))
        }
        for n in top { kinds[Self.kind(n.url), default: 0] += n.bytes }
        kinds[.system] = used - min(used, kinds.values.reduce(0, +))
        safeNodes = top.filter { StoragePolicy.rule($0.id, home: Self.home.path) == .safe }
        if let a = apps.values.first(where: { $0.name == "Bruno" }) {
            leftovers[a.id] = Uninstaller.searchAll([a])[a.id]!.map { Leftover(url: $0.0, reason: $0.1, bytes: 40_000_000) }
            filter = .all; pick(row(top.first { $0.id == a.id }!, depth: 0), true)
        }
        scanned = true
    }
    #endif

    // MARK: Rows

    private func row(_ n: DiskNode, depth: Int, kind: StorageKind? = nil) -> StorageRow {
        let h = Self.home.path, p = n.url.path
        let rule = StoragePolicy.rule(p, home: h)
        if let a = apps[p] {
            let data = (leftovers[p] ?? []).reduce(0) { $0 + $1.bytes }
            return StorageRow(url: n.url, name: a.name, detail: data > 0 ? "\(Fmt.bytes(n.bytes)) app, \(Fmt.bytes(data)) data" : "App \(a.version)", bytes: n.bytes + data,
                              kind: .apps, app: a, expandable: data > 0, rule: rule, depth: depth)
        }
        let parent = n.url.deletingLastPathComponent().path
        return StorageRow(url: n.url, name: n.url.pathExtension == "app" ? n.url.deletingPathExtension().lastPathComponent : n.url.lastPathComponent,
                          detail: Self.reason(rule) ?? (depth > 0 ? "" : parent == h ? "Home folder" : parent.replacingOccurrences(of: h, with: "~")), bytes: n.bytes, kind: kind ?? Self.kind(n.url),
                          expandable: n.isFolder && n.url.pathExtension != "app" && Self.kind(n.url) != .system, rule: rule, depth: depth)
    }
    private static func reason(_ r: TrashRule) -> String? { if case .locked(let w) = r { w } else { nil } }
    func rows(search: String, apps only: Bool = false) -> [StorageRow] {
        let base: [DiskNode] = if only { top.filter { Self.kind($0.url) == .apps } } else { switch filter {
        // Apps have their own page.
        case .all: (search.isEmpty ? top : top + system).filter { Self.kind($0.url) != .apps }
        case .safe: safeNodes
        case .kind(.system): system
        case .kind(let k): top.filter { Self.kind($0.url) == k }
        } }
        var out: [StorageRow] = []
        func add(_ r: StorageRow) {
            out.append(r)
            guard expanded.contains(r.id) else { return }
            if let a = r.app {
                for l in (leftovers[a.url.path] ?? []).sorted(by: { ($0.bytes, $1.id) > ($1.bytes, $0.id) }) {
                    out.append(StorageRow(url: l.url, name: l.url.lastPathComponent, detail: l.url.deletingLastPathComponent().path.replacingOccurrences(of: Self.home.path, with: "~"),
                                          bytes: l.bytes, kind: Self.kind(l.url), tag: l.reason?.rawValue, rule: StoragePolicy.rule(l.url.path, home: Self.home.path), depth: r.depth + 1))
                }
            } else { for n in (children[r.id] ?? []).prefix(100) { add(row(n, depth: r.depth + 1, kind: r.kind)) } }
        }
        base.map { row($0, depth: 0) }.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            .sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }.prefix(200).forEach(add)
        return out
    }

    // MARK: What it is

    private func app(for path: String) -> InstalledApp? {
        var p = path
        while p.count > 1 { if let a = apps[p] ?? owners[p].flatMap({ apps[$0] }) { return a }; p = (p as NSString).deletingLastPathComponent }
        return nil
    }
    func info(_ path: String) -> StorageInfo {
        let h = Self.home.path, rule = StoragePolicy.rule(path, home: h), u = URL(filePath: path)
        var a = app(for: path), owner = StorageOwner.none
        let entry = StorageGuide.entry(path, home: h)
        if let a { owner = .app(a.name) } else if rule.isSystem || path.hasPrefix("/System/") { owner = .macOS }
        else if let e = entry {
            // Extensions carry the ID of their app plus a suffix, so look it up from the longest name to the shortest.
            var id = StorageGuide.bundleID(e.name)
            while let i = id, a == nil {
                if let f = NSWorkspace.shared.urlForApplication(withBundleIdentifier: i) {
                    a = apps[f.path] ?? InstalledApp(url: f, bundleID: i, name: f.deletingPathExtension().lastPathComponent, version: "")
                }
                let p = i.split(separator: "."); id = p.count > 3 ? p.dropLast().joined(separator: ".") : nil
            }
            owner = a.map { .app($0.name) } ?? .missing(e.name)
        }
        let open = a.map { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty } ?? false
        return StorageInfo(url: u, name: u.pathExtension == "app" ? u.deletingPathExtension().lastPathComponent : u.lastPathComponent, bytes: sizes[path] ?? 0, rule: rule, owner: owner,
                           facts: StorageGuide.facts(path, home: h, owner: owner), app: a, running: open)
    }
    /// What else belongs to the same app or tool. The app itself comes first.
    func related(_ path: String) async -> [RelatedItem] {
        let h = Self.home.path, i = info(path)
        var urls: [URL] = StorageGuide.family(path, home: h).map { URL(filePath: $0) }
        if let a = i.app {
            urls.append(a.url)
            if let l = leftovers[a.id] { urls += l.map(\.url) } else { urls += await Task.detached { Uninstaller.related(id: a.bundleID, name: a.name) }.value }
        } else if !i.rule.isSystem, i.owner != .macOS {
            // A main folder like Containers is not a name to search for.
            let parent = i.url.deletingLastPathComponent().path, name = StorageGuide.entry(path, home: h)?.name ?? (parent == "/Library" || parent == h + "/Library" || parent == h && i.name.hasPrefix(".") ? i.name : "")
            if !name.isEmpty, !StorageGuide.isShared(name) {
                let id = StorageGuide.bundleID(name) ?? "", plain = id.isEmpty ? String(name.drop { $0 == "." }) : ""
                urls += await Task.detached { Uninstaller.related(id: id, name: plain) }.value
            }
        }
        var seen = Set<String>()
        urls = urls.filter { u in
            let p = u.path
            return p != path && !path.hasPrefix(p + "/") && !p.hasPrefix(path + "/") && StoragePolicy.rule(p, home: h).allowed && seen.insert(p).inserted && FileManager.default.fileExists(atPath: p)
        }
        let known = sizes
        await DiskScan.measure(urls.filter { known[$0.path] == nil }, flag: CancelFlag()) { [self] n, _ in await MainActor.run { measured[n.id] = n.bytes } }
        let s = sizes
        return urls.map { RelatedItem(url: $0, bytes: s[$0.path] ?? 0, isApp: $0.path == i.app?.url.path) }.sorted { ($0.isApp ? 0 : 1, $1.bytes, $0.id) < ($1.isApp ? 0 : 1, $0.bytes, $1.id) }
    }
    /// Related items of everything that is ticked, without what is already ticked or only a cache.
    func suggestions() async -> [RelatedItem] {
        var out: [RelatedItem] = []
        for p in pickedRoots.prefix(20) where !StorageGuide.disposable(p, home: Self.home.path) { for r in await related(p) where !isPicked(r.id) && !out.contains(where: { $0.id == r.id }) { out.append(r) } }
        return out
    }

    // MARK: Picking

    func set(_ path: String, _ on: Bool) { if on { picked.insert(path) } else { picked.remove(path); release(path) } }

    /// Ticking an app also ticks what surely belongs to it, and opens the row so nothing is hidden.
    func pick(_ r: StorageRow, _ on: Bool) {
        guard r.rule.allowed else { return }
        var ids = [r.id]
        if r.app != nil { ids += (leftovers[r.id] ?? []).filter { !on || $0.reason?.preselected == true }.map(\.id); if on, r.expandable { expanded.insert(r.id) } }
        if on { picked.formUnion(ids) } else { picked.subtract(ids); release(r.id) }
    }
    /// Unticking something inside a ticked folder keeps the rest of that folder ticked.
    private func release(_ id: String) {
        var parent = (id as NSString).deletingLastPathComponent
        while parent.count > 1, !picked.contains(parent) { parent = (parent as NSString).deletingLastPathComponent }
        guard parent.count > 1 else { return }
        picked.remove(parent)
        for c in children[parent] ?? [] where c.id != id && StoragePolicy.rule(c.id, home: Self.home.path).allowed {
            if id.hasPrefix(c.id + "/") { picked.insert(c.id); release(id) } else { picked.insert(c.id) }
        }
    }
    func isPicked(_ r: StorageRow) -> Bool { isPicked(r.id) }
    func isPicked(_ path: String) -> Bool {
        var p = path
        while p.count > 1 { if picked.contains(p) { return true }; p = (p as NSString).deletingLastPathComponent }
        return false
    }
    func pickAllSafe() { picked.formUnion(safeNodes.map(\.id)) }
    private var sizes: [String: UInt64] {
        var s: [String: UInt64] = [:]
        for n in top + safeNodes + children.values.joined() { s[n.id] = n.bytes }
        for l in leftovers.values.joined() { s[l.id] = l.bytes }
        return s.merging(measured) { a, _ in a }
    }
    var pickedRoots: [String] { StoragePolicy.roots(picked).filter { StoragePolicy.rule($0, home: Self.home.path).allowed } }
    var pickedBytes: UInt64 { let s = sizes; return pickedRoots.reduce(0) { $0 + (s[$1] ?? 0) } }

    func remove(forGood: Bool) async {
        let roots = pickedRoots
        for p in roots { if let a = apps[p], !NSRunningApplication.runningApplications(withBundleIdentifier: a.bundleID).isEmpty { message = "Quit \(a.name) first."; return } }
        moving = true
        let s = sizes, urls = roots.map { URL(filePath: $0) }
        let r = forGood ? await Trash.delete(urls) : await Trash.move(urls)
        failures = r.failed.map(\.0); failedForGood = forGood; finish(Set(r.moved.map(\.path)), s, forGood: forGood)
        if forGood, !failures.isEmpty { await deleteAsAdmin() }
    }
    /// macOS asks for the password itself, so DevTools never sees it.
    func deleteAsAdmin() async {
        // A folder on the way that is a link could lead somewhere else, so those are left alone.
        let urls = failures.filter { let d = $0.deletingLastPathComponent(); return d.resolvingSymlinksInPath().path == d.path && StoragePolicy.rule($0.path, home: Self.home.path).allowed }
        guard !urls.isEmpty else { return }
        moving = true
        let s = sizes, before = message, r = await Shell.script(AdminRemove.script(urls.map(\.path)))
        let gone = Set(urls.map(\.path).filter { !Trash.exists($0) })
        failures.removeAll { gone.contains($0.path) }
        finish(gone, s, forGood: true)
        if gone.isEmpty { message = r.output.contains("-128") ? before : "macOS did not allow it." }
    }
    /// Finder asks for the administrator password itself, so DevTools never sees it.
    func trashWithFinder() async {
        moving = true
        let s = sizes, urls = failures, r = await Trash.finder(urls), gone = Set(urls.map(\.path).filter { !FileManager.default.fileExists(atPath: $0) })
        failures = urls.filter { !gone.contains($0.path) }
        finish(gone, s)
        if gone.isEmpty { message = r.ok ? "Nothing was moved." : "Finder did not move it. \(r.output.contains("-1743") ? "Allow Finder for DevTools in Automation settings." : "")" }
    }
    private func finish(_ gone: Set<String>, _ s: [String: UInt64], forGood: Bool = false) {
        let isGone = { (p: String) in gone.contains { p == $0 || p.hasPrefix($0 + "/") } }
        for p in gone { let k = Self.kind(URL(filePath: p)), b = s[p] ?? 0; kinds[k] = (kinds[k] ?? 0) > b ? kinds[k]! - b : 0 }
        // Folders around a removed item got smaller too.
        let shrink = { (n: DiskNode) -> DiskNode in
            let less = gone.filter { $0.hasPrefix(n.id + "/") }.reduce(0) { $0 + (s[$1] ?? 0) }
            return less == 0 ? n : DiskNode(url: n.url, bytes: n.bytes > less ? n.bytes - less : 0, isFolder: n.isFolder)
        }
        top = top.map(shrink); safeNodes = safeNodes.map(shrink); children = children.mapValues { $0.map(shrink) }
        top.removeAll { isGone($0.id) }; safeNodes.removeAll { isGone($0.id) }
        children = children.mapValues { $0.filter { !isGone($0.id) } }
        leftovers = leftovers.mapValues { $0.filter { !isGone($0.id) } }
        picked = []
        if forGood { refreshVolume() }
        message = gone.isEmpty ? nil : forGood ? "Deleted \(Fmt.bytes(gone.reduce(0) { $0 + (s[$1] ?? 0) })) for good." : "Moved \(Fmt.bytes(gone.reduce(0) { $0 + (s[$1] ?? 0) })) to the Trash. The space is free once you empty it."
        moving = false
    }
}

enum Trash {
    @discardableResult static func finder(_ urls: [URL]) async -> Shell.Result {
        let list = urls.map { "POSIX file \"\($0.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\"" }.joined(separator: ", ")
        return await Shell.script("with timeout of 600 seconds\ntell application id \"com.apple.finder\" to delete {\(list)}\nend timeout")
    }
    /// Also true for a link that leads nowhere.
    static func exists(_ path: String) -> Bool { (try? FileManager.default.attributesOfItem(atPath: path)) != nil }
    /// Gone at once, without the Trash. Items of another owner are left whole, not half deleted.
    static func delete(_ urls: [URL]) async -> (moved: Set<URL>, failed: [(URL, String)]) {
        await Task.detached(priority: .userInitiated) {
            var gone = Set<URL>(), failed: [(URL, String)] = []
            for u in urls {
                let owner = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.ownerAccountID] as? NSNumber
                guard owner?.uint32Value == getuid(), access(u.deletingLastPathComponent().path, W_OK) == 0 else { failed.append((u, "administrator")); continue }
                do { try FileManager.default.removeItem(at: u); gone.insert(u) } catch { failed.append((u, error.localizedDescription)) }
            }
            return (gone, failed)
        }.value
    }
    /// Everything is recoverable. Items that need an administrator are reported, never forced.
    static func move(_ urls: [URL]) async -> (moved: Set<URL>, failed: [(URL, String)]) {
        await Task.detached(priority: .userInitiated) {
            var moved = Set<URL>(), failed: [(URL, String)] = []
            for u in urls {
                do { try FileManager.default.trashItem(at: u, resultingItemURL: nil); moved.insert(u) }
                catch { failed.append((u, error.localizedDescription)) }
            }
            return (moved, failed)
        }.value
    }
}

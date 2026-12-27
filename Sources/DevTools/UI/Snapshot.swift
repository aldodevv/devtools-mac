#if DEBUG
import AppKit
import CShim
import DevToolsCore
import SwiftUI

/// `DevTools --snapshot <folder>` draws the app's own views into PNG files and quits.
@MainActor
enum Snapshot {
    static func run(_ dir: URL, dark: Bool) async {
        Page.allCases.forEach(Features.shared.debugShow)
        let l = [Login(title: "Example", url: "https://example.com", user: "me@example.com", password: "x"), Login(title: "Test server", user: "admin", password: "x")]
        ConfigStore.shared.load()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for s in ["let x = 42", "https://example.com/docs", "Second line of notes"] { ClipboardStore.shared.debugAdd(s) }
        await StorageStore.shared.debugFill()
        let reader = ProcReader(); _ = reader.sample(); try? await Task.sleep(for: .seconds(1)); EnergyTracker.shared.debugRecord(reader.sample().joules)
        await shoot(CurveEditor(points: .constant(FanController.shared.curve), now: 62) {}.padding(), CGSize(width: 700, height: 230), dir.appending(path: "curve.png"), wait: 0.5)
        for p in Page.allCases {
            if p == .passwords { Passwords.shared.debugOpen(l) }
            await shoot(MainView(page: p), CGSize(width: 980, height: 660), dir.appending(path: "\(p.rawValue).png"), wait: [.overview, .fans, .battery, .processes, .homebrew].contains(p) ? 4 : 1)
        }
        await shoot(QuickPanel { _ in }, nil, dir.appending(path: "panel.png"), wait: 3)
        await shoot(ClipPickerView(), nil, dir.appending(path: "picker.png"), wait: 1)
        BatteryGuard.shared.debugAlert("/Applications/Vorssaint.app"); await shoot(GuardView(), nil, dir.appending(path: "guard.png"), wait: 0.6)
        await Switcher.shared.debugFill(); await shoot(SwitcherView(width: 1200, height: 700), CGSize(width: 900, height: 290), dir.appending(path: "switcher.png"), wait: 0.6)
        HeatGuard.shared.debugAlert(.init(temp: 88, apps: [.init(app: "/Applications/Dia.app", share: 71), .init(app: "/Applications/Vorssaint.app", share: 12)], rpm: 6550)); await shoot(HeatView(), nil, dir.appending(path: "heat.png"), wait: 0.6)
        Agenda.shared.debugFill(); Builds.shared.debugFill()
        let m = IslandModel.shared
        m.expanded = true
        for t in IslandModel.Tab.allCases { m.tab = t; await shoot(IslandView(), IslandModel.open, dir.appending(path: "island-\(t.rawValue).png"), wait: t == .stats ? 4 : 0.6) }
        m.expanded = false; m.timerEnd = .now.addingTimeInterval(900)
        await shoot(IslandView(), m.size, dir.appending(path: "island-closed.png"), wait: 0.6)
        exit(0)
    }
    /// `DevTools --islandframes <folder>`: the opening animation and the three switcher layouts as pictures.
    static func islandFrames(_ dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let m = IslandModel.shared; m.tab = .timer; m.options.glass = true
        let s = CGSize(width: 600, height: 206), h = NSHostingView(rootView: IslandView().background(.gray)); h.sizingOptions = []
        let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: 200, y: 200), size: s), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = h; w.orderFrontRegardless(); try? await Task.sleep(for: .seconds(0.5))
        let t = Date(); withAnimation(.spring(duration: 0.4, bounce: 0.2)) { m.expanded = true }
        for i in 0..<18 {
            try? await Task.sleep(for: .milliseconds(30))
            if let r = h.bitmapImageRepForCachingDisplay(in: h.bounds) { let ms = Int(Date.now.timeIntervalSince(t) * 1000); h.cacheDisplay(in: h.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: dir.appending(path: String(format: "f%02d-%dms.png", i, ms))) }
        }
        w.orderOut(nil)
        let old = Switcher.shared.options
        for l in Switcher.Layout.allCases { Switcher.shared.options.layout = l; await Switcher.shared.debugFill(); await shoot(SwitcherView(width: 1300, height: 700).background(.gray), CGSize(width: 1200, height: 560), dir.appending(path: "switcher-\(l).png"), wait: 0.6) }
        Switcher.shared.options = old; exit(0)
    }
    /// `DevTools --deletetest`: deletes only files it makes itself, in a new temporary folder.
    static func deleteTest() async {
        let f = FileManager.default, d = f.temporaryDirectory.resolvingSymlinksInPath().appending(path: "devtools-\(UUID().uuidString)")
        let a = d.appending(path: "a"), keep = d.appending(path: "keep"), link = d.appending(path: "link"), odd = d.appending(path: "it's $(touch x) \"q\" \\ ;b"), locked = d.appending(path: "ro")
        for x in [a, keep, odd, locked] { try! f.createDirectory(at: x, withIntermediateDirectories: true); try! Data([1]).write(to: x.appending(path: "f")) }
        try! f.createSymbolicLink(at: link, withDestinationURL: keep); let inside = locked.appending(path: "f"); chmod(locked.path, 0o555)
        let r = await Trash.delete([a, link, inside, URL(filePath: "/Applications/Safari.app/none")])
        print("deleted", r.moved.map(\.lastPathComponent).sorted(), "left", r.failed.map(\.0.lastPathComponent), "link target kept", Trash.exists(keep.path + "/f"), "locked kept", Trash.exists(inside.path))
        let sh = await Shell.script(AdminRemove.script([odd.path]).replacingOccurrences(of: " with administrator privileges", with: "").replacingOccurrences(of: " with prompt \"DevTools wants to delete 1 item for good.\"", with: ""))
        print("odd name gone", !Trash.exists(odd.path), "status", sh.status, sh.output, "nothing else ran", !Trash.exists(d.path + "/x"), "rest", (try? f.contentsOfDirectory(atPath: d.path))?.sorted() ?? [])
        chmod(locked.path, 0o755); try? f.removeItem(at: d); exit(0)
    }
    /// `DevTools --pintest <dir>`: run twice with DEVTOOLS_PINS set to an own folder. Pins, then finds the pin again.
    static func pinTest(_ dir: URL) async {
        guard ProcessInfo.processInfo.environment["DEVTOOLS_PINS"] != nil else { print("set DEVTOOLS_PINS"); exit(1) }
        let c = ClipboardStore.shared; print("pins at start", c.history.pinned.count)
        let first = c.history.pinned.isEmpty
        for i in 1...12 { c.debugAdd("Item \(i)"); if first, i == 1 { c.pin(c.history.items[0], true) } }
        print("pinned", c.history.pinned.count, "recent", c.history.recent.count)
        IslandModel.shared.expanded = true; IslandModel.shared.tab = .clipboard
        await shoot(IslandView(), IslandModel.open, dir.appending(path: "pin.png"), wait: 0.8)
        if !first { c.pin(c.history.pinned[0], false); print("after unpin", c.history.pinned.count) }
        exit(0)
    }
    /// `DevTools --servertest <port>`: restarts and stops the given server, which must be a throwaway one.
    static func serverTest(_ port: Int) async {
        let l = LocalPorts.shared; await l.load()
        guard let s = l.mine.first(where: { $0.port == port }) else { print("not found"); exit(1) }
        print("found", s.project, "|", s.command, "| family", s.family.count, "| can restart", l.canRestart(s))
        await l.restart(s); print("restart:", l.message ?? ""); let n = l.mine.first { $0.port == port }; print("new pid", n != nil && n?.pid != s.pid, n?.command ?? "")
        if let n { await l.stop(n); print("stop:", l.message ?? "", "left", l.servers.contains { $0.port == port }) }
        exit(0)
    }
    /// `DevTools --devclean`: lists what Dev Cleanup finds and cleans only a folder it makes itself.
    static func devClean() async {
        let d = DevCleanup.shared, t = Date(); await d.scan()
        print("projects", d.projects.count, "clean all", Fmt.bytes(DevCleanup.total(d.cleanable)), "seconds", Int(Date.now.timeIntervalSince(t)))
        for p in d.projects.prefix(12) { print(" ", p.name, Fmt.bytes(p.bytes), p.items.map(\.title), p.changed.map { $0.formatted(date: .numeric, time: .omitted) } ?? "") }
        for i in d.others { print("  [\(i.group.rawValue)]", i.title, Fmt.bytes(i.bytes), i.warning ?? "") }
        if let p = d.projects.first(where: { $0.name == "devtools-uji-clean" }) { await d.clean(p.items, forGood: true); print("own test:", d.message ?? "", "source kept", Trash.exists(p.path + "/package.json"), "gone", !Trash.exists(p.path + "/node_modules")) }
        print("hot apps", await HeatGuard.culprits(seconds: 3).map { "\(EnergyTracker.name($0.app)) \(Int($0.share))%" }); exit(0)
    }
    /// `DevTools --storageinfo <folder>`: what the info panel says about real items. Moves nothing.
    static func storageInfo(_ dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = StorageStore.shared, h = URL.homeDirectory.path
        await s.debugOwners()
        for p in ["/Applications/Dia.app", h + "/Library/Application Support/Dia", h + "/Library/Caches/company.thebrowser.dia", h + "/Library/Application Support/Kiro", h + "/Library/Application Support/GitKrakenCLI", h + "/Library/Application Support/PAB", h + "/Library/PAB",
                  h + "/Library/Containers/com.microsoft.Word", h + "/Library/Group Containers/BJ4HAAB9B3.ZoomClient3rd", "/Library/iXGuard", "/Library/Java", h + "/Library/Android", h + "/.gradle", h + "/Library/Metadata", h + "/Library/Containers", h + "/code"] where FileManager.default.fileExists(atPath: p) {
            let i = s.info(p), t = Date(), r = await s.related(p)
            print("\n\(p.replacingOccurrences(of: h, with: "~")) | \(i.owner)\(i.running ? " open" : "")\(i.rule.isSystem ? " MACOS" : i.rule.warning != nil ? " warn" : "")\n  \(i.facts.what). -> \(i.facts.effect)\n  related \(r.count), \(Int(Date.now.timeIntervalSince(t) * 1000)) ms:", r.map { "\($0.url.path.replacingOccurrences(of: h, with: "~")) \(Fmt.bytes($0.bytes))" }.joined(separator: " | "))
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await shoot(StorageAbout(path: h + "/Library/Application Support/Dia").background(.background), CGSize(width: 380, height: 620), dir.appending(path: "about.png"), wait: 4)
        s.picked = [h + "/Library/Metadata", h + "/Library/Application Support/Dia", "/Library/iXGuard"]
        await shoot(TrashSheet(mode: .forGood).background(.background), CGSize(width: 520, height: 760), dir.appending(path: "sheet.png"), wait: 6)
        exit(0)
    }
    /// Reads real data and changes nothing.
    static func selftest() async {
        let r = HardwareReader(); _ = await r.read(); try? await Task.sleep(for: .seconds(1.5)); let h = await r.read()
        print("cpu", h.cpu, "gpu", h.gpu, "mem", Fmt.bytes(h.mem), "cpuT", h.cpuTemp ?? -1, "gpuT", h.gpuTemp ?? -1, "hot", h.hottest ?? -1, "fan", h.fans, "W", h.watts ?? -1)
        print("battery", h.battery)
        let p = ProcReader(); _ = p.sample(); try? await Task.sleep(for: .seconds(2)); let t0 = Date(); let e = p.sample()
        print("procs", e.rows.count, "pass", Int(Date.now.timeIntervalSince(t0) * 1000), "ms; top:", e.joules.sorted { $0.value > $1.value }.prefix(5).map { "\(EnergyTracker.name($0.key)) \(Fmt.num($0.value, 2))J" })
        print("servers", await LocalPorts.read().map { "\($0.port) \($0.program) mine=\($0.mine) \($0.project)" })
        let u = Uninstaller.shared; await u.load(); let t1 = Date(), all = Uninstaller.searchAll(u.apps)
        print("apps", u.apps.count, "matched in", Int(Date.now.timeIntervalSince(t1) * 1000), "ms")
        for a in u.apps where ["Vorssaint", "Bruno", "Dia"].contains(a.name) { print(a.name, all[a.url.path]!.map { "\($0.1.rawValue): \($0.0.path)" }) }
        for d in ["/Applications/Vorssaint.app", "/opt/homebrew"] { let t = Date(), z = dt_dir_size(d, nil); print("size", d, z.bytes / 1024, "KB files", z.files, "denied", z.denied, Int(Date.now.timeIntervalSince(t) * 1000), "ms") }
        await Brew.shared.check(update: false); print("brew", Brew.shared.packages.count, Brew.shared.error ?? "ok")
        exit(0)
    }
    /// `DevTools --selftest2 <Burner.app> <empty folder>`: the parts added in 0.2, on throwaway files and a throwaway app.
    static func selftest2(_ burner: String, _ dir: String) async {
        if burner == "switcher" {
            let t = Date(), l = await Switcher.shared.debugList(); print("switcher", Int(Date.now.timeIntervalSince(t) * 1000), "ms", l)
            Switcher.shared.begin(back: false, windows: false); try? await Task.sleep(for: .seconds(1)); print("open", Switcher.shared.entries.map(\.name), "at", Switcher.shared.index); Switcher.shared.cancel(); print("closed", !Switcher.shared.active); exit(0)
        }
        func state(_ p: Int32) -> String { var i = proc_bsdinfo(); return proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &i, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 ? (i.pbi_status == 4 ? "stopped" : "running") : "gone" }
        let g = BatteryGuard.shared, pids = BatteryGuard.pids(burner)
        print("guard pids", pids.count, pids.map(state)); g.debugHold(burner); try? await Task.sleep(for: .seconds(1)); print("held", g.held.count, pids.map(state))
        g.release(burner); try? await Task.sleep(for: .seconds(0.5)); print("released", g.held.count, pids.map(state))
        g.debugHold(burner); UserDefaults.standard.setJSON(g.held, "guard.held"); g.recover(); try? await Task.sleep(for: .seconds(0.5)); print("recovered", pids.map(state))
        print("mayHold", BatteryGuard.mayHold("/System/Library/CoreServices/MenuBarAgent.app"), BatteryGuard.mayHold("/usr/bin/x"), BatteryGuard.mayHold(burner))
        let f = dir + "/.netrc", l = dir + "/link"
        do {
            try ConfigStore.write("machine a login b password c\n", to: f, secret: true); try FileManager.default.createSymbolicLink(atPath: l, withDestinationPath: f)
            try ConfigStore.write("machine z login b password c\n", to: l, secret: true)
            print("config", (try FileManager.default.attributesOfItem(atPath: f))[.posixPermissions] as? Int == 0o600, (try? FileManager.default.destinationOfSymbolicLink(atPath: l)) != nil, try String(contentsOfFile: f, encoding: .utf8).contains("machine z"), "versions", ConfigStore.versions(l).count)
            ConfigStore.versions(l).forEach { try? FileManager.default.removeItem(at: $0) }; ConfigStore.versions(f).forEach { try? FileManager.default.removeItem(at: $0) }
        } catch { print("config error", error) }
        print("zsh bad:", await ConfigStore.check("if [[ a ]]; then\n", .zsh) ?? "nil", "| good:", await ConfigStore.check("alias a=b\n", .zsh) ?? "nil")
        let t = Date(), src = await ConfigStore.source(""); print("source", src.status, Int(Date.now.timeIntervalSince(t) * 1000), "ms, output lines", src.output.split(separator: "\n").count)
        ConfigStore.shared.load(); print("config groups", ConfigStore.shared.groups.map { "\($0.name) \($0.files.count)" })
        Sound.shared.show(true); try? await Task.sleep(for: .seconds(0.3)); let s = Sound.shared; print("sound", s.devices.map(\.name), "vol", s.outputVolume ?? -1, "mic", s.inputVolume ?? -1, "apps", s.apps.map { $0.name + ($0.playing ? "*" : "") }, "permission", Sound.permission)
        let t2 = Date(), sw = await Switcher.shared.debugList(); print("switcher", Int(Date.now.timeIntervalSince(t2) * 1000), "ms", sw)
        print("macOS shortcuts", HotKeys.system().map(\.label).sorted().joined(separator: " ")); print("clashes", HotKeys.all.compactMap { a in HotKeys.shared.combo(a).flatMap { c in let o = HotKeys.shared.owners(of: c, except: a.id); return o.isEmpty ? nil : "\(a.title): \(o)" } })
        let img = NSImage(size: NSSize(width: 500, height: 120), flipped: false) { r in NSColor.white.setFill(); r.fill(); ("Halo dunia 123\nBaris kedua" as NSString).draw(in: r.insetBy(dx: 20, dy: 20), withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black]); return true }
        print("ocr", OCR.read(img.cgImage(forProposedRect: nil, context: nil, hints: nil)!, OCR.Options()).replacingOccurrences(of: "\n", with: " / "))
        NowPlaying.shared.start(); try? await Task.sleep(for: .seconds(2.5)); let n = NowPlaying.shared; print("music active", n.active, "playing", n.playing, "app", (n.app as NSString).lastPathComponent, "cover", n.artwork != nil, "length", Int(n.duration)); n.stop()
        BatteryHealth.refresh(); try? await Task.sleep(for: .seconds(1.5)); print("health", BatteryHealth.percent ?? -1)
        exit(0)
    }
    private static func shoot(_ v: some View, _ size: CGSize?, _ url: URL, wait: Double) async {
        let c = NSHostingController(rootView: v), w = NSWindow(contentViewController: c)
        w.styleMask = size == nil || size!.height < 300 ? [.borderless] : [.titled, .closable, .resizable, .fullSizeContentView]
        w.isReleasedWhenClosed = false
        if size != nil { c.sizingOptions = [] }
        w.setContentSize(size ?? c.view.fittingSize); w.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(wait))
        if let f = w.contentView?.superview ?? w.contentView, let rep = f.bitmapImageRepForCachingDisplay(in: f.bounds) {
            f.cacheDisplay(in: f.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        w.contentViewController = nil; w.orderOut(nil)
    }
}
extension EnergyTracker { func debugRecord(_ j: [String: Double]) { debugAdd(j) } }
extension ClipboardStore { func debugAdd(_ s: String) { debugInsert(s) } }
#endif

import CShim
import CryptoKit
import XCTest
@testable import DevToolsCore

final class CoreTests: XCTestCase {
    func testFanStaysInHardwareRange() {
        let t = { FanPolicy.targetRPM(mode: $0, average: $1, hottest: $2, min: 2317, max: 6550) }
        XCTAssertNil(t(.automatic, 60, 110))
        XCTAssertEqual(t(.manual(percent: -50), 40, 50), 2317)
        XCTAssertEqual(t(.manual(percent: 900), 40, 50), 6550)
        XCTAssertEqual(t(.manual(percent: 0), 90, 100), 6550, "emergency overrides a low manual speed")
        XCTAssertNil(t(.manual(percent: .nan), 40, 50))
        XCTAssertNil(t(.curve([]), 40, 50))
    }
    func testCurve() {
        let c = [FanPoint(80, 100), FanPoint(50, 0)]
        XCTAssertEqual(FanPolicy.interpolate(c, at: 65), 50)
        XCTAssertEqual(FanPolicy.interpolate(c, at: 10), 0)
        XCTAssertEqual(FanPolicy.interpolate(c, at: 99), 100)
    }
    func testClipboardKeepsTenNewestWithoutDuplicates() {
        var h = ClipHistory(limit: 10)
        for i in 0..<14 { _ = h.add(Clip(.text("\(i)"))) }
        XCTAssertEqual(h.items.count, 10)
        XCTAssertEqual(h.items.first?.content, .text("13"))
        XCTAssertEqual(h.add(Clip(.text("8"))).count, 1)
        XCTAssertEqual(h.items.count, 10)
        XCTAssertEqual(h.items.first?.content, .text("8"))
    }
    func testURLCleaner() {
        XCTAssertEqual(URLCleaner.clean("https://a.com/x?utm_source=q&id=5&fbclid=z"), "https://a.com/x?id=5")
        XCTAssertEqual(URLCleaner.clean("https://youtu.be/abc?si=1"), "https://youtu.be/abc")
        XCTAssertEqual(URLCleaner.clean("https://a.com/?q=a%2Bb&gclid=1"), "https://a.com/?q=a%2Bb")
        XCTAssertNil(URLCleaner.clean("https://a.com/?s=1"))
        XCTAssertNil(URLCleaner.clean("see https://a.com?utm_source=1"))
        XCTAssertNil(URLCleaner.clean("https://notx.com/?s=1&t=2"))
    }
    func testSnippets() {
        var m = SnippetMatcher([";ml": "short", ";;ml": "long"])
        XCTAssertNil(m.type(";")); XCTAssertNil(m.type(";")); XCTAssertNil(m.type("m"))
        XCTAssertEqual(m.type("l")?.text, "long")
        XCTAssertNil(m.type("l"))
    }
    func testLeftovers() {
        let app = AppIdentity(bundleID: "com.acme.Notes", names: ["Acme Notes"], groups: ["TEAM.com.acme.shared"])
        let m = { LeftoverMatcher.match($0, app: app, otherIDs: ["com.acme.Notes.Pro", "com.acme.Paint"]) }
        XCTAssertEqual(m("com.acme.Notes"), .bundleID)
        XCTAssertEqual(m("com.acme.notes.plist"), .bundleID)
        XCTAssertEqual(m("com.acme.Notes.savedState"), .bundleID)
        XCTAssertEqual(m("com.acme.Notes.6F9619FF-8B86-D011-B42D-00CF4FC964FF.plist"), .bundleID)
        XCTAssertEqual(m("com.acme.Notes.helper"), .bundlePrefix)
        XCTAssertEqual(m("acme-notes"), .name)
        XCTAssertEqual(m("TEAM.com.acme.shared"), .appGroup)
        XCTAssertNil(m("com.acme.Notes.Pro.plist"), "belongs to another installed app")
        XCTAssertNil(m("com.acme.Notes2"))
        XCTAssertNil(m("com.acme"))
        XCTAssertNil(LeftoverMatcher.match("Google", app: AppIdentity(bundleID: "x.y", names: ["Google"])))
        XCTAssertNil(LeftoverMatcher.match("com.apple.dock.plist", app: AppIdentity(bundleID: "com.apple.dock", names: [])))
        XCTAssertFalse(MatchReason.name.preselected)
        XCTAssertFalse(MatchReason.appGroup.preselected)
    }
    func testEnergyLedger() {
        var l = EnergyLedger(); let now = Date(timeIntervalSince1970: 3600 * 1000)
        l.add(["old": 99], onBattery: true, at: now.addingTimeInterval(-3600 * 30))
        l.add(["a": 30, "b": 10], onBattery: true, at: now)
        l.add(["b": 60], onBattery: false, at: now)
        XCTAssertEqual(l.shares(hours: 24, batteryOnly: true, now: now).map(\.percent), [75, 25])
        XCTAssertEqual(l.shares(hours: 24, batteryOnly: false, now: now).first?.key, "b")
    }
    func testBrewAndPorts() throws {
        let json = #"{"formulae":[{"name":"fvm","installed_versions":["4.3"],"current_version":"4.4","pinned":true}],"casks":[{"name":"x","installed_versions":"1","current_version":"2"}]}"#
        let p = try BrewParser.outdated(Data(json.utf8))
        XCTAssertEqual(p.map(\.installed), ["4.3", "1"]); XCTAssertTrue(p[0].pinned); XCTAssertTrue(p[1].isCask)
        let ports = PortParser.parse("p12\ncnode\nf3\nn*:3000\nf4\nn[::1]:3000\np5\ncpg\nf1\nn127.0.0.1:543\n")
        XCTAssertEqual(ports.map(\.port), [543, 3000]); XCTAssertEqual(ports[1].process, "node")
    }
    func testSystemServicesAreOneRow() {
        var l = EnergyLedger(); let now = Date(timeIntervalSince1970: 3600 * 1000)
        l.add(["/System/Library/CoreServices/MenuBarAgent.app": 10, "/usr/libexec/x": 10, "/System/Applications/Mail.app": 20, "/Applications/A.app": 60], onBattery: false, at: now)
        let s = l.shares(hours: 1, batteryOnly: false, now: now)
        XCTAssertEqual(s.count, 3); XCTAssertEqual(s.first { $0.key == EnergyScope.macOS }?.percent, 20)
        XCTAssertEqual(l.shares(hours: 1, batteryOnly: false, system: true, now: now).count, 2)
    }
    func testStorageGuide() {
        let h = "/Users/me", rule = { StoragePolicy.rule($0, home: h) }, facts = { StorageGuide.facts($0, home: h, owner: $1) }
        for p in ["Library/Metadata", "Library/Daemon Containers", "Library/Keychains/x", "Library/Containers/com.apple.mail", "Library/Caches/com.apple.Safari", "Library/Biome/a"] { XCTAssertTrue(rule(h + "/" + p).isSystem, p) }
        for p in ["/Library/Fonts", "/Library/Preferences/com.apple.x.plist"] { XCTAssertTrue(rule(p).isSystem, p) }
        for p in ["/Library/Java", "/Library/iXGuard", "/Library/Application Support/Acme", h + "/Library/Containers", h + "/.ssh", h + "/Library/Caches/com.apple.dt.Xcode"] { XCTAssertFalse(rule(p).isSystem, p); XCTAssertNotNil(rule(p).warning, p) }
        for p in ["Library/Android", "Library/pnpm", "Library/DBeaverData", "Library/Containers/com.acme.app"] { XCTAssertEqual(rule(h + "/" + p), .ask, p) }
        XCTAssertEqual(StorageGuide.bundleID("com.acme.app.plist"), "com.acme.app")
        XCTAssertEqual(StorageGuide.bundleID("group.com.acme.app"), "com.acme.app")
        XCTAssertEqual(StorageGuide.bundleID("UBF8T346G9.com.microsoft.teams"), "com.microsoft.teams")
        XCTAssertNil(StorageGuide.bundleID("Google")); XCTAssertNil(StorageGuide.bundleID("zoom.us"))
        XCTAssertEqual(StorageGuide.entry(h + "/Library/Application Support/Acme/a/b", home: h)?.name, "Acme")
        XCTAssertNil(StorageGuide.entry(h + "/Library/Containers", home: h)); XCTAssertNil(StorageGuide.entry(h + "/code/x", home: h))
        XCTAssertTrue(facts(h + "/Library/Caches/com.acme", .app("Acme")).effect.hasPrefix("Nothing is lost. Acme"))
        XCTAssertTrue(facts(h + "/Library/Application Support/Acme", .app("Acme")).effect.contains("starts like new"))
        XCTAssertTrue(facts(h + "/Library/Application Support/Acme", .missing("Acme")).what.contains("no installed app"))
        XCTAssertTrue(facts(h + "/Library/Metadata", .macOS).what.contains("Spotlight"))
        XCTAssertTrue(facts("/Library/iXGuard", .none).effect.hasPrefix("iXGuard and everything"))
        XCTAssertTrue(facts("/Applications/Acme.app", .app("Acme")).effect.hasPrefix("Acme is gone"))
        XCTAssertTrue(facts(h + "/.gradle/daemon", .none).what.hasPrefix("Part of this: gradle"))
        XCTAssertEqual(StorageGuide.family(h + "/.cargo", home: h), [h + "/.rustup"]); XCTAssertTrue(StorageGuide.family(h + "/x", home: h).isEmpty)
        XCTAssertTrue(StorageGuide.disposable(h + "/Library/Caches/com.acme", home: h)); XCTAssertFalse(StorageGuide.disposable(h + "/Library/Android", home: h))
    }
    func testAdminRemoveQuotes() {
        XCTAssertEqual(AdminRemove.shell(["/a b", "/it's $(x)"]), "/bin/rm -rf -- '/a b' '/it'\\''s $(x)'")
        XCTAssertTrue(AdminRemove.script(["/a\"b\\c"]).contains("'/a\\\"b\\\\c'"))
    }
    func testTrashRules() {
        let r = { StoragePolicy.rule($0, home: "/Users/me") }
        for p in ["/Users/me/Library/Caches/com.acme", "/Users/me/Library/Developer/Xcode/DerivedData", "/Users/me/.npm/_cacache", "/Users/me/.cache", "/Users/me/.cache/uv"] { XCTAssertEqual(r(p), .safe, p) }
        for p in ["/Applications/Bruno.app", "/Applications/Xcode.app", "/Applications/Tools/X.app", "/Users/me/Downloads/a.zip", "/Users/me/a.zip", "/Users/me/code", "/Users/me/.gradle", "/Users/me/Library/Application Support/Acme",
                  "/Users/me/Library/Application Support/com.apple.wallpaper", "/Users/me/Library/Application Support/com.apple.wallpaper/aerials", "/Users/Shared/x"] { XCTAssertEqual(r(p), .ask, p) }
        for p in ["/Users/me/.ssh", "/Users/me/.ssh/id", "/Users/me/Library/Caches/com.apple.Safari", "/Users/me/Library/Keychains/x", "/Users/me/Library/Containers/com.apple.mail", "/Users/me/Library/Group Containers/group.com.apple.notes", "/Users/me/Library/Containers",
                  "/Users/me/Library/Mobile Documents/com~apple~CloudDocs", "/Users/me/Pictures/Photos Library.photoslibrary", "/Users/me/code/app/.git", "/Users/me/Library/Application Support/DevTools/Vault/lock.json",
                  "/Library/Java", "/Library/Application Support/Acme", "/opt/homebrew", "/usr/local/bin", "/Applications/A.app/Contents"] { XCTAssertNotNil(r(p).warning, p); XCTAssertTrue(r(p).allowed, p) }
        for p in ["", "/", "/System", "/System/Applications/Chess.app", "/System/Library/Desktop Pictures", "/usr/bin/x", "/bin", "/Library", "/Library/Apple/x", "/Applications", "/Applications/Utilities", "/Users", "/Users/me", "/Users/me/", "/Users/other/a", "/Users/meow/Downloads/a",
                  "/Users/me/Documents", "/Users/me/Library", "/Users/me/Library/Caches", "/Users/me/Library/Application Support", "/Users/me/.Trash", "/Users/me/Downloads/../.ssh"] { XCTAssertFalse(r(p).allowed, p) }
        XCTAssertEqual(StoragePolicy.roots(["/a/b", "/a/b/c", "/a/bc", "/a/b/c/d"]), ["/a/b", "/a/bc"])
    }
    func testDirectorySizeMatchesDuAndIgnoresLinks() throws {
        let d = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: d) }
        try FileManager.default.createDirectory(at: d.appending(path: "a/b"), withIntermediateDirectories: true)
        for i in 0..<600 { try Data(count: 5000).write(to: d.appending(path: "a/b/file-with-a-longer-name-\(i)")) }
        try FileManager.default.createSymbolicLink(at: d.appending(path: "link"), withDestinationURL: URL(filePath: "/Applications"))
        let u = dt_dir_size(d.path, nil)
        XCTAssertEqual(u.bytes, 600 * 8192); XCTAssertEqual(u.denied, 0)
    }

    func testCombos() {
        XCTAssertEqual(Combo(9, Combo.control | Combo.command).label, "⌃⌘V"); XCTAssertFalse(Combo(9, Combo.shift).usable)
        XCTAssertTrue(Combo(96, 0).usable); XCTAssertFalse(Combo(3, 0).usable)
        let a = Combo(9, Combo.command)
        XCTAssertEqual(ShortcutConflicts.find([("Paste", a), ("Picker", a), ("Other", Combo(8, Combo.command))]), [a: ["Paste", "Picker"]])
    }
    func testBatteryGuard() {
        var g = BatteryGuardPolicy(limit: 4, passes: 3); let full = 360_000.0 // 1% an hour is 60 J a minute
        func pass(_ j: [String: Double]) -> BatteryGuardPolicy.Verdict { g.check(joules: j, seconds: 60, capacityJoules: full) }
        XCTAssertEqual(pass(["A": 600]), .fine); XCTAssertEqual(pass(["A": 600]), .fine)
        XCTAssertEqual(pass(["A": 600, "B": 60]), .warn(app: "A", percentPerHour: 10))
        XCTAssertEqual(pass([:]), .fine); XCTAssertEqual(pass(["A": 600]), .fine) // a quiet minute starts over
        g.accept("A"); for _ in 0..<5 { XCTAssertEqual(pass(["A": 600]), .fine) }
        g.charged(); _ = pass(["A": 600]); _ = pass(["A": 600]); XCTAssertNotEqual(pass(["A": 600]), .fine)
        g.always = ["A"]; XCTAssertEqual(pass(["A": 600]), .fine)
    }
    func testConfigChecks() {
        XCTAssertNil(ConfigCheck.problem("machine a.com login me password x\n# note\nmachine b.com\n  login me\n  password y\n", .netrc))
        XCTAssertNotNil(ConfigCheck.problem("login me", .netrc)); XCTAssertNotNil(ConfigCheck.problem("machine a.com password", .netrc))
        XCTAssertFalse(ConfigCheck.problem("machine a.com hunter2secret", .netrc)!.contains("hunter2"))
        XCTAssertNotNil(ConfigCheck.problem("{\"a\":}", .json)); XCTAssertNil(ConfigCheck.problem("{\"a\":1}", .json))
        XCTAssertEqual(ConfigKind.of("/x/.zprofile"), .zsh)
    }
    func testReloadHookLeavesFileAsItWas() {
        for t in ["", "a\n", "a", "a\n\n\nb\n"] {
            let on = ReloadHook.add(t, stamp: "/s"); XCTAssertTrue(ReloadHook.installed(on)); XCTAssertEqual(ReloadHook.add(on, stamp: "/s"), on)
            XCTAssertEqual(ReloadHook.remove(on), t.isEmpty || t.hasSuffix("\n") ? t : t + "\n")
        }
    }
    func testReloadHookInRealShell() throws {
        let d = URL.temporaryDirectory.appending(path: UUID().uuidString); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
        let stamp = d.appending(path: "a stamp").path; FileManager.default.createFile(atPath: stamp, contents: nil)
        try ReloadHook.add("export V=1\n", stamp: stamp).write(to: d.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
        let p = Process(), out = Pipe(); p.executableURL = URL(filePath: "/bin/zsh"); p.environment = ["HOME": d.path, "PATH": "/usr/bin:/bin"]; p.standardOutput = out
        p.arguments = ["-f", "-c", "source ~/.zshrc; _devtools_reload; sed -i '' 's/V=1/V=2/' ~/.zshrc; _devtools_reload; echo $V; touch -t 203001010000 \"\(stamp)\"; _devtools_reload; echo $V; _devtools_reload"]
        try p.run(); let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        let l = s.split(separator: "\n").map(String.init)
        XCTAssertEqual(l.count, 3, s); XCTAssertEqual(l.first, "1"); XCTAssertEqual(l.last, "2")
    }
    func testVault() throws {
        let k = SymmetricKey(size: .bits256), items = [Login(title: "A", url: "https://a.com", user: "me", password: "p\"w,1\nx", notes: "é")]
        let sealed = try VaultBox.seal(items, key: k)
        XCTAssertEqual(try VaultBox.open(sealed, key: k), items); XCTAssertThrowsError(try VaultBox.open(sealed, key: SymmetricKey(size: .bits256)))
        XCTAssertNil(sealed.range(of: Data("a.com".utf8)))
        let back = LoginCSV.parse(LoginCSV.write(items)); XCTAssertEqual(back.first?.password, items[0].password); XCTAssertEqual(back.count, 1)
        XCTAssertEqual(LoginCSV.parse("name,url,username,password\r\n,https://b.com/x,u,s\r\n").first?.title, "b.com")
        let a = P256.KeyAgreement.PrivateKey(), b = P256.KeyAgreement.PrivateKey(), salt = Data([1])
        XCTAssertEqual(VaultBox.wrapKey(try a.sharedSecretFromKeyAgreement(with: b.publicKey), salt: salt), VaultBox.wrapKey(try b.sharedSecretFromKeyAgreement(with: a.publicKey), salt: salt))
        for _ in 0..<50 { let p = PasswordMaker.make(length: 16); XCTAssertEqual(p.count, 16); XCTAssertTrue(p.contains(where: \.isNumber) && p.contains(where: \.isUppercase)) }
    }
}

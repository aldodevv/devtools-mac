import AppKit
import CShim
import DevToolsCore
import Observation

struct LocalServer: Identifiable, Equatable, Sendable {
    struct Proc: Equatable, Sendable { let pid: Int32, start: UInt64 }
    var id: String { "\(pid):\(port)" }
    let port: Int, pid: Int32, address: String, program: String
    /// Started by the user in a project or with Homebrew. Only these can be stopped here.
    let mine: Bool
    let folder: String, project: String, command: String, since: Date?
    /// From the tool that started it down to the program that listens.
    let family: [Proc], launch: Launch?
    var open: Bool { !["127.0.0.1", "[::1]", "localhost"].contains(address) }
    var url: URL { URL(string: "http://localhost:\(port)")! }
}

/// Which local servers run, read only when something shows them.
@MainActor @Observable
final class LocalPorts {
    static let shared = LocalPorts()
    private(set) var servers: [LocalServer] = []
    private(set) var loaded = false
    private(set) var busy: Set<String> = []
    /// Servers that did not stop when asked nicely.
    private(set) var stubborn: Set<String> = []
    var message: String?
    var mine: [LocalServer] { servers.filter(\.mine) }

    // MARK: Reading

    nonisolated static func launch(_ pid: Int32) -> Launch? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], n = 0
        guard sysctl(&mib, 3, nil, &n, nil, 0) == 0, n > 0 else { return nil }
        var b = [UInt8](repeating: 0, count: n)
        return sysctl(&mib, 3, &b, &n, nil, 0) == 0 ? Launch(Array(b.prefix(n))) : nil
    }
    nonisolated static func info(_ pid: Int32) -> (parent: Int32, start: UInt64, uid: uid_t)? {
        var i = proc_bsdinfo(), n = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, n) == n else { return nil }; n = 0
        return (Int32(i.pbi_ppid), i.pbi_start_tvsec * 1_000_000 + i.pbi_start_tvusec, i.pbi_uid)
    }
    nonisolated static func folder(_ pid: Int32) -> String {
        var i = proc_vnodepathinfo(); let n = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &i, n) == n else { return "" }
        return withUnsafeBytes(of: &i.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    nonisolated static func project(_ folder: String, home: String) -> String {
        var p = folder
        while p.hasPrefix(home + "/") {
            if DevRules.isProject(Set((try? FileManager.default.contentsOfDirectory(atPath: p)) ?? [])) { return (p as NSString).lastPathComponent }
            p = (p as NSString).deletingLastPathComponent
        }
        return (folder as NSString).lastPathComponent
    }
    nonisolated static func read() async -> [LocalServer] {
        let list = PortParser.parse(await Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"], timeout: 10).output)
        return await Task.detached(priority: .userInitiated) {
            let h = URL.homeDirectory.path
            var out: [LocalServer] = []
            for p in list {
                guard let me = info(p.pid) else { continue }
                let path = ProcReader.path(p.pid), dir = folder(p.pid), brew = path.hasPrefix("/opt/homebrew/") || path.hasPrefix("/usr/local/")
                // Apps and assistants use high, random numbers for themselves.
                let mine = me.uid == getuid() && ProcReader.bundle(path) == nil && !path.hasPrefix("/System/") && !path.hasPrefix("/usr/libexec/") && p.port < 49152 && (brew || dir.hasPrefix(h + "/"))
                let l = mine ? launch(p.pid) : nil
                var chain: [(launch: Launch, sameFolder: Bool)] = [], procs: [LocalServer.Proc] = []
                if let l {
                    chain = [(l, true)]; procs = [.init(pid: p.pid, start: me.start)]
                    var up = me.parent
                    while up > 1, chain.count < 8, let i = info(up), i.uid == getuid(), let x = launch(up) { chain.append((x, folder(up) == dir)); procs.append(.init(pid: up, start: i.start)); up = i.parent }
                }
                let root = chain.isEmpty ? 0 : ServerRules.root(chain), top = chain.isEmpty ? nil : chain[root].launch
                let app = ProcReader.bundle(path).map { EnergyTracker.name($0) }
                out.append(LocalServer(port: p.port, pid: p.pid, address: p.address, program: app ?? p.process, mine: mine, folder: dir, project: mine && dir.hasPrefix(h + "/") ? project(dir, home: h) : app ?? p.process,
                                       command: top.map(ServerRules.label) ?? "", since: Date(timeIntervalSince1970: Double(me.start) / 1_000_000), family: Array(procs.prefix(root + 1).reversed()), launch: top))
            }
            // IPv4 and IPv6 of the same server are one line.
            var seen = Set<String>(); return out.filter { seen.insert($0.id).inserted }
        }.value
    }
    func load() async {
        let r = await Self.read()
        servers = r; loaded = true; stubborn.formIntersection(r.map(\.id))
    }

    // MARK: Acting

    /// The number may belong to another program by now, so the start time has to match.
    nonisolated private static func alive(_ p: LocalServer.Proc) -> Bool { info(p.pid)?.start == p.start }
    private func end(_ s: LocalServer, force: Bool) async -> Bool {
        for p in s.family where Self.alive(p) { kill(p.pid, force ? SIGKILL : SIGTERM) }
        for _ in 0..<(force ? 10 : 25) { try? await Task.sleep(for: .milliseconds(200)); if !s.family.contains(where: Self.alive) { return true } }
        return false
    }
    func stop(_ s: LocalServer, force: Bool = false) async {
        guard s.mine, busy.insert(s.id).inserted else { return }
        defer { busy.remove(s.id) }
        let ok = await end(s, force: force)
        if ok { stubborn.remove(s.id); message = "Stopped port \(s.port)." } else { stubborn.insert(s.id); message = "Port \(s.port) did not stop yet. Use Force stop if it hangs." }
        await load()
    }
    static func log(_ s: LocalServer) -> URL { URL.homeDirectory.appending(path: "Library/Logs/DevTools/\(s.project.replacingOccurrences(of: "/", with: "-"))-\(s.port).log") }
    func canRestart(_ s: LocalServer) -> Bool { s.mine && s.launch.flatMap(ServerRules.restart) != nil }
    /// Stops it and runs the same command again with the same folder and settings. Its output goes to a log file, because its old terminal cannot be used.
    func restart(_ s: LocalServer) async {
        guard s.mine, let l = s.launch, let how = ServerRules.restart(l), FileManager.default.fileExists(atPath: s.folder), busy.insert(s.id).inserted else { return }
        defer { busy.remove(s.id) }
        guard await end(s, force: false) else { stubborn.insert(s.id); message = "Port \(s.port) did not stop, so it was not started again."; return }
        let log = Self.log(s)
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let p = Process()
        switch how {
        case .program(let e, let a): p.executableURL = URL(filePath: e); p.arguments = a
        case .shell(let c): p.executableURL = URL(filePath: l.env["PATH"] == nil ? "/bin/zsh" : "/bin/sh"); p.arguments = [l.env["PATH"] == nil ? "-lic" : "-c", c]
        }
        p.environment = l.env["PATH"] == nil ? ProcessInfo.processInfo.environment : l.env; p.currentDirectoryURL = URL(filePath: s.folder)
        // Some servers quit when their input ends. A pipe that is open on both sides never ends.
        let fifo = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        if mkfifo(fifo, 0o600) == 0 { let fd = open(fifo, O_RDWR); unlink(fifo); if fd >= 0 { p.standardInput = FileHandle(fileDescriptor: fd, closeOnDealloc: true) } }
        if let h = try? FileHandle(forWritingTo: log) { p.standardOutput = h; p.standardError = h }
        do { try p.run() } catch { message = "Could not start it again: \(error.localizedDescription)"; await load(); return }
        message = "Starting port \(s.port)…"
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500)); await load()
            if servers.contains(where: { $0.port == s.port && $0.mine }) { message = "Port \(s.port) runs again."; return }
            if !p.isRunning { message = "It ended right away. See its log."; return }
        }
        message = "Port \(s.port) is not open yet. See its log."
    }
}

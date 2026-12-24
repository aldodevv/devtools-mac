import AppKit
import CShim
import Observation

/// Cuts a stream into lines. Used from one reader only.
private final class LineBuffer: @unchecked Sendable {
    private var data = Data()
    func add(_ d: Data) -> [Data] {
        data.append(d)
        var out: [Data] = []
        while let nl = data.firstIndex(of: 10) { out.append(Data(data[data.startIndex..<nl])); data.removeSubrange(data.startIndex...nl) }
        return out
    }
}

/// What macOS itself shows as "Now Playing", from any app: Music, Spotify, a browser, a video player.
/// macOS answers only its own programs, so a small library runs inside /usr/bin/perl and reports changes. It never polls.
@MainActor @Observable
final class NowPlaying {
    static let shared = NowPlaying()
    private struct Line: Decodable { var title: String?, artist: String?, playing: Bool?, pid: Int32?, duration: Double?, elapsed: Double?, at: Double?, cover: String?, error: String? }
    private(set) var title = ""
    private(set) var artist = ""
    private(set) var playing = false
    private(set) var app = ""
    private(set) var artwork: NSImage?
    /// The moment the song would have started, if it had never been paused.
    private(set) var started: Date?
    private(set) var elapsed = 0.0
    private(set) var duration = 0.0
    private(set) var failed = false
    var active: Bool { !title.isEmpty }
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var tries = 0

    static var library: URL? {
        [Bundle.main.bundleURL.appending(path: "Contents/Frameworks/NowPlaying.dylib"), URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "build/NowPlaying.dylib")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func start() {
        guard process == nil else { return }
        guard let lib = Self.library else { failed = true; return }
        let p = Process(), out = Pipe(), inp = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/perl")
        p.arguments = ["-e", "require DynaLoader; my $l = DynaLoader::dl_load_file($ARGV[0], 0) or exit 3; my $s = DynaLoader::dl_find_symbol($l, 'devtools_nowplaying') or exit 4; my $f = DynaLoader::dl_install_xsub('main::go', $s); &$f();", lib.path]
        p.standardOutput = out; p.standardInput = inp; p.standardError = FileHandle.nullDevice
        let lines = LineBuffer()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            for l in lines.add(d) {
                if let line = try? JSONDecoder().decode(Line.self, from: l) { DispatchQueue.main.async { MainActor.assumeIsolated { NowPlaying.shared.apply(line) } } }
            }
        }
        p.terminationHandler = { q in DispatchQueue.main.async { MainActor.assumeIsolated { NowPlaying.shared.ended(q) } } }
        do { try p.run() } catch { failed = true; return }
        process = p; input = inp.fileHandleForWriting; failed = false
    }
    func stop() {
        let p = process; process = nil; try? input?.close(); input = nil; p?.terminate(); tries = 0; reset()
    }
    private func reset() { title = ""; artist = ""; playing = false; app = ""; artwork = nil; started = nil; duration = 0; elapsed = 0 }
    private func ended(_ p: Process) {
        guard p === process else { return }
        process = nil; input = nil; reset(); tries += 1
        // A crash may be a one-off. Do not keep restarting something that cannot work.
        if tries <= 3 { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { if Features.shared[.island], IslandModel.shared.options.music { NowPlaying.shared.start() } } } } else { failed = true }
    }
    private func apply(_ l: Line) {
        if l.error != nil { failed = true; return }
        title = l.title ?? ""; artist = l.artist ?? ""; playing = (l.playing ?? false) && !title.isEmpty
        if let c = l.cover { artwork = Data(base64Encoded: c).flatMap(NSImage.init(data:)) }
        duration = l.duration ?? 0; elapsed = l.elapsed ?? 0
        started = playing && duration > 0 ? (l.at.map(Date.init(timeIntervalSince1970:)) ?? .now).addingTimeInterval(-elapsed) : nil
        if let pid = l.pid, pid > 0 { app = ProcReader.bundle(ProcReader.path(dt_responsible_pid(pid))) ?? ProcReader.bundle(ProcReader.path(pid)) ?? "" } else { app = "" }
    }
    enum Command: Int { case toggle = 2, next = 4, previous = 5 }
    func send(_ c: Command) { try? input?.write(contentsOf: Data("\(c.rawValue)\n".utf8)) }
}

import AppKit
import DevToolsCore
import EventKit
import Observation
import SwiftUI

/// The next events. Reads the calendar when it changes or when an event starts, never on a schedule.
@MainActor @Observable
final class Agenda {
    static let shared = Agenda()
    struct Event: Identifiable, Equatable { let id: String, title: String, start: Date, end: Date, link: URL? }
    private(set) var events: [Event] = []
    /// Starts within five minutes.
    private(set) var soon: Event?
    @ObservationIgnored private var store: EKEventStore?
    @ObservationIgnored private var token: NSObjectProtocol?
    @ObservationIgnored private var timer: Timer?
    static var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func update() {
        let on = Features.shared[.island] && IslandModel.shared.options.calendar == true && Self.allowed
        if on, store == nil {
            let s = EKEventStore(); store = s
            token = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: s, queue: .main) { _ in MainActor.assumeIsolated { Agenda.shared.load() } }
            load()
        } else if !on { if let token { NotificationCenter.default.removeObserver(token) }; token = nil; store = nil; timer?.invalidate(); timer = nil; events = []; soon = nil }
    }
    /// macOS asks once. Later the choice is in System Settings.
    func ask() {
        guard !Self.allowed else { return update() }
        guard EKEventStore.authorizationStatus(for: .event) == .notDetermined else { return Access.openSettings("Privacy_Calendars") }
        Task { let ok = (try? await EKEventStore().requestFullAccessToEvents()) ?? false; if !ok { IslandModel.shared.options.calendar = false }; update() }
    }
    private func load() {
        guard let s = store else { return }
        let now = Date.now
        events = s.events(matching: s.predicateForEvents(withStart: now, end: now.addingTimeInterval(86400), calendars: nil))
            .filter { !$0.isAllDay && $0.endDate > now && $0.status != .canceled && $0.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined }.sorted { $0.startDate < $1.startDate }.prefix(3)
            .map { Event(id: ($0.eventIdentifier ?? "") + "\($0.startDate.timeIntervalSince1970)", title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate, link: MeetingLink.find([$0.url?.absoluteString, $0.location, $0.notes])) }
        soon = events.first { $0.start > now && $0.start.timeIntervalSince(now) <= 301 }
        // Sleep until something on this list changes.
        let next = events.flatMap { [$0.start.addingTimeInterval(-300), $0.start, $0.end] }.filter { $0 > now.addingTimeInterval(1) }.min() ?? now.addingTimeInterval(6 * 3600)
        timer?.invalidate(); let t = Timer(fire: next, interval: 0, repeats: false) { _ in MainActor.assumeIsolated { Agenda.shared.load() } }; t.tolerance = 1
        RunLoop.main.add(t, forMode: .common); timer = t
    }
    #if DEBUG
    func debugFill() { events = [Event(id: "1", title: "Design review", start: .now.addingTimeInterval(240), end: .now.addingTimeInterval(3840), link: URL(string: "https://meet.google.com/x")), Event(id: "2", title: "Lunch", start: .now.addingTimeInterval(9000), end: .now.addingTimeInterval(12000), link: nil)]; soon = events[0] }
    #endif
}

/// Builds that a terminal announces by writing a small file. macOS wakes us when that folder changes.
@MainActor @Observable
final class Builds {
    static let shared = Builds()
    private(set) var running: [String: BuildRun] = [:]
    private(set) var installed = false
    private(set) var problem: String?
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    static let folder = URL.applicationSupportDirectory.appending(path: "DevTools/Builds")
    /// How long each command took last time, to guess the progress.
    @ObservationIgnored private var times: [String: Double] = UserDefaults.standard.dictionary(forKey: "builds.times") as? [String: Double] ?? [:]
    private static let zshrc = URL.homeDirectory.appending(path: ".zshrc").path

    var latest: BuildRun? { running.values.max { $0.started < $1.started } }
    func expected(_ b: BuildRun) -> Double? { times["\(b.folder)|\(b.command)"] }

    func update() {
        let on = Features.shared[.island] && IslandModel.shared.options.builds == true
        if on, source == nil {
            try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let fd = open(Self.folder.path, O_EVTONLY); guard fd >= 0 else { return }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            s.setEventHandler { MainActor.assumeIsolated { Builds.shared.read() } }; s.setCancelHandler { close(fd) }; s.resume(); source = s; read()
        } else if !on { source?.cancel(); source = nil; running = [:] }
    }
    private func read() {
        var now: [String: BuildRun] = [:]
        for u in DiskScan.children(Self.folder) {
            guard let b = (try? String(contentsOf: u, encoding: .utf8)).flatMap(BuildRun.init) else { continue }
            let pid = Int32(u.deletingPathExtension().lastPathComponent) ?? 0
            if u.pathExtension == "done" {
                try? FileManager.default.removeItem(at: u)
                guard let e = b.ended else { continue }
                let s = e.timeIntervalSince(b.started)
                if b.status == 0 { times["\(b.folder)|\(b.command)"] = s; if times.count > 60 { times = [:] }; UserDefaults.standard.set(times, forKey: "builds.times") }
                // A short command does not need an announcement.
                if s > 5 { IslandController.shared.flash(.init(icon: b.status == 0 ? "checkmark.circle.fill" : "xmark.octagon.fill", text: s < 60 ? "\(Int(s)) s" : "\(Int(s) / 60)m \(Int(s) % 60)s", good: b.status == 0)) }
            } else if u.pathExtension == "run" { if pid > 0, kill(pid, 0) == 0 { now[u.lastPathComponent] = b } else { try? FileManager.default.removeItem(at: u) } }
        }
        if now != running { running = now }
    }
    func check() { installed = BuildHook.installed((try? String(contentsOfFile: Self.zshrc, encoding: .utf8)) ?? "") }
    /// Adds or removes a marked block in .zshrc. The old file is kept as a version, like every save in Config Files.
    func set(_ on: Bool) async {
        problem = nil
        let c = ConfigStore.shared
        guard !(c.dirty && c.file?.path == Self.zshrc) else { problem = "Save or undo your changes to .zshrc first."; return }
        let old = (try? String(contentsOfFile: Self.zshrc, encoding: .utf8)) ?? "", new = on ? BuildHook.add(old, folder: Self.folder.path) : BuildHook.remove(old)
        if new != old {
            if let e = await ConfigStore.check(new, .zsh) { problem = e; return }
            do { try ConfigStore.write(new, to: Self.zshrc, secret: false) } catch { problem = error.localizedDescription; return }
        }
        IslandModel.shared.options.builds = on; check(); update()
    }
    #if DEBUG
    func debugFill() { running = ["1.run": BuildRun("flutter build apk\nfluttea\n\(Date.now.timeIntervalSince1970 - 40)")!]; times["fluttea|flutter build apk"] = 100 }
    #endif
}

/// Words of the current song from lrclib.net. Only asked for while they are on screen, and kept in memory.
@MainActor @Observable
final class Lyrics {
    static let shared = Lyrics()
    private(set) var lines: [LyricLine] = []
    @ObservationIgnored private var key = ""
    func load(title: String, artist: String, duration: Double) async {
        let k = title + "|" + artist
        guard k != key, !title.isEmpty, !artist.isEmpty else { return }
        key = k; lines = []
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)] + (duration > 0 ? [.init(name: "duration", value: "\(Int(duration.rounded()))")] : [])
        let conf = URLSessionConfiguration.ephemeral; conf.timeoutIntervalForRequest = 8
        struct Answer: Decodable { let syncedLyrics: String? }
        guard let u = c.url, let (d, r) = try? await URLSession(configuration: conf).data(from: u) else { if key == k { key = "" }; return }
        guard key == k, (r as? HTTPURLResponse)?.statusCode == 200 else { return }
        lines = LyricLine.parse((try? JSONDecoder().decode(Answer.self, from: d))?.syncedLyrics ?? "")
    }
}

struct LyricView: View {
    @State private var l = Lyrics.shared
    @State private var music = NowPlaying.shared
    var body: some View {
        Group {
            if let s = music.started, !l.lines.isEmpty {
                // Redrawn only at the moments when a new line starts.
                TimelineView(.explicit([.now] + l.lines.map { s.addingTimeInterval($0.at) }.filter { $0 > .now })) { t in
                    let i = LyricLine.index(l.lines, at: t.date.timeIntervalSince(s))
                    Text(i.map { l.lines[$0].text }.flatMap { $0.isEmpty ? nil : $0 } ?? "♪").id(i).transition(.push(from: .bottom).combined(with: .opacity)).animation(.smooth(duration: 0.3), value: i)
                }.font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.white.opacity(0.85)).frame(maxWidth: .infinity)
            }
        }.task(id: music.title + music.artist) { await l.load(title: music.title, artist: music.artist, duration: music.duration) }
    }
}

struct TodayTab: View {
    @State private var a = Agenda.shared
    @State private var b = Builds.shared
    @State private var m = IslandModel.shared
    var body: some View {
        if a.events.isEmpty, b.running.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "calendar").font(.title2)
                Text(m.options.calendar == true && Agenda.allowed ? "Nothing in the next 24 hours" : "Turn on the calendar in the island settings").font(.callout)
            }.foregroundStyle(.white.opacity(0.55))
        } else {
            VStack(spacing: 7) {
                if let r = b.latest {
                    HStack(spacing: 10) {
                        Image(systemName: "hammer.fill").foregroundStyle(.cyan).frame(width: 18)
                        Text(r.folder).lineLimit(1); Text(r.command).foregroundStyle(.white.opacity(0.55)).lineLimit(1); Spacer()
                        if let x = b.expected(r) { ProgressView(timerInterval: r.started...r.started.addingTimeInterval(max(1, x)), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }.tint(.cyan).frame(width: 80) }
                        Text(r.started, style: .timer).monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
                ForEach(a.events.prefix(b.running.isEmpty ? 3 : 2)) { e in
                    HStack(spacing: 10) {
                        Text(e.start, style: .time).monospacedDigit().foregroundStyle(.white.opacity(0.6)).frame(width: 62, alignment: .leading)
                        Text(e.title).lineLimit(1); Spacer()
                        if e.start <= .now { Text("Now").foregroundStyle(.green) } else if e == a.soon { Text(timerInterval: Date.now...max(e.start, .now)).monospacedDigit().foregroundStyle(.orange).frame(width: 44) }
                        if let u = e.link { Button("Join") { NSWorkspace.shared.open(u) }.buttonStyle(.glass).controlSize(.small) }
                    }
                }
            }.font(.callout)
        }
    }
}

import AppKit
import DevToolsCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class IslandModel {
    static let shared = IslandModel()
    enum Tab: String, CaseIterable, Codable { case music, today, timer, shelf, clipboard, stats
        var icon: String {
            switch self { case .music: "music.note"; case .today: "calendar"; case .timer: "timer"; case .shelf: "tray"; case .clipboard: "doc.on.clipboard"; case .stats: "gauge.with.dots.needle.50percent" }
        }
        var title: String { rawValue.capitalized }
    }
    struct Flash: Equatable { let icon: String, text: String; let good: Bool }
    var expanded = false
    var dropping = false
    var tab = Tab.music
    var notch = CGSize(width: 185, height: 32)
    var hasNotch = true
    var flash: Flash?
    var shelf: [URL] = []
    struct Options: Codable, Equatable { var hidden: Set<Tab> = [], music = true, charging = true, awake = true, hover = true, delay = 100.0, glass = false
        // Added later. Optional, so settings saved before still open.
        var calendar: Bool?, builds: Bool?, lyrics: Bool?
    }
    var options: Options = UserDefaults.standard.json("island", Options.self) ?? Options() {
        didSet { UserDefaults.standard.setJSON(options, "island"); if options.music != oldValue.music { IslandController.shared.updateMusic() }; if options.calendar != oldValue.calendar { Agenda.shared.update() }; if options.builds != oldValue.builds { Builds.shared.update() }; if !tabs.contains(tab) { tab = tabs[0] } }
    }
    var tabs: [Tab] { let t = Tab.allCases.filter { !options.hidden.contains($0) }; return t.isEmpty ? [.stats] : t }
    var timerEnd: Date?
    var timerLength = 0.0

    var active: Bool { flash != nil || timerEnd != nil || Agenda.shared.soon != nil || Builds.shared.latest != nil || NowPlaying.shared.playing || (options.awake && Tools.shared.awake) }
    var wing: CGFloat { flash != nil || timerEnd != nil || Agenda.shared.soon != nil || Builds.shared.latest != nil ? 62 : 40 }
    static let open = CGSize(width: 540, height: 172)
    /// Room around the open island for the overshoot and the shadow. Clicks there go to what is below.
    static let margin = CGSize(width: 30, height: 34)
    var size: CGSize { expanded ? Self.open : CGSize(width: notch.width + (active ? wing * 2 : 0), height: notch.height) }
}

@MainActor
final class IslandController {
    static let shared = IslandController()
    private var panel: NSPanel?, pending: DispatchWorkItem?, flashItem: DispatchWorkItem?, countdown: Timer?, observer: NSObjectProtocol?
    private let model = IslandModel.shared

    func start() {
        guard panel == nil else { return }
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false; p.isMovable = false; p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = IslandContainer(rootView: IslandView())
        panel = p
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { IslandController.shared.place() } }
        updateMusic()
        PowerEvents.shared.add("island") { b, change in
            guard change, IslandModel.shared.options.charging else { return }
            IslandController.shared.flash(.init(icon: b.plugged ? "bolt.fill" : "battery.75percent", text: "\(b.percent)%", good: b.plugged))
        }
        Agenda.shared.update(); Builds.shared.update()
        place(); watch()
    }
    func updateMusic() { panel != nil && model.options.music ? NowPlaying.shared.start() : NowPlaying.shared.stop() }
    func stop() {
        guard let p = panel else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        PowerEvents.shared.remove("island")
        NowPlaying.shared.stop(); cancelTimer(); Agenda.shared.update(); Builds.shared.update()
        model.expanded = false; p.orderOut(nil); p.contentView = nil; panel = nil
    }
    /// Re-place the panel when an activity starts or ends.
    private func watch() {
        withObservationTracking { _ = model.active; _ = model.wing } onChange: {
            Task { @MainActor in let me = IslandController.shared; guard me.panel != nil else { return }; if !me.model.expanded { me.place() }; me.watch() }
        }
    }
    private func place() {
        guard let p = panel, let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first else { return }
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            model.hasNotch = true; model.notch = CGSize(width: s.frame.width - l.width - r.width, height: s.safeAreaInsets.top)
        } else { model.hasNotch = false; model.notch = CGSize(width: 90, height: max(24, NSStatusBar.system.thickness)) }
        var z = model.size
        if model.expanded { z.width += IslandModel.margin.width * 2; z.height += IslandModel.margin.height }
        p.setFrame(CGRect(x: s.frame.midX - z.width / 2, y: s.frame.maxY - z.height, width: z.width, height: z.height), display: true)
        // Without a notch there is nothing to extend, so stay out of the menu bar until needed.
        if model.hasNotch || model.active || model.expanded { p.orderFrontRegardless() } else { p.orderOut(nil) }
    }

    func hover(_ inside: Bool) {
        pending?.cancel()
        if inside, !model.options.hover { return }
        let w = DispatchWorkItem { MainActor.assumeIsolated { IslandController.shared.set(inside) } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? model.options.delay / 1000 : 0.25), execute: w)
    }
    func set(_ open: Bool, tab: IslandModel.Tab? = nil) {
        guard let p = panel else { return }
        if let tab { model.tab = tab }
        if !open, tab == nil, p.frame.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation) { return }
        guard open != model.expanded else { return }
        if open {
            if tab == nil { model.tab = Agenda.shared.soon != nil || Builds.shared.latest != nil ? .today : NowPlaying.shared.active ? .music : model.timerEnd != nil ? .timer : model.shelf.isEmpty ? model.tab : .shelf }
            if !model.tabs.contains(model.tab) { model.tab = model.tabs[0] }
            // Grow the window first, animate inside it, and shrink it only when the animation is over.
            let saved = model.expanded; model.expanded = true; place(); model.expanded = saved
            withAnimation(.spring(duration: 0.4, bounce: 0.2)) { model.expanded = true }
        } else {
            withAnimation(.smooth(duration: 0.28)) { model.expanded = false; model.dropping = false }
            // Width and height have their own timing, so wait for the longer one.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { MainActor.assumeIsolated { if !IslandModel.shared.expanded { IslandController.shared.place() } } }
        }
    }
    /// Plays the animation from the settings.
    func preview() {
        guard panel != nil else { return }
        let replay = model.expanded
        if replay { set(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + (replay ? 0.5 : 0)) { MainActor.assumeIsolated { IslandController.shared.set(true) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { MainActor.assumeIsolated { IslandController.shared.set(false) } }
    }
    func flash(_ f: IslandModel.Flash) {
        guard panel != nil else { return }
        flashItem?.cancel(); model.flash = f
        let w = DispatchWorkItem { MainActor.assumeIsolated { IslandModel.shared.flash = nil } }
        flashItem = w; DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }

    func startTimer(minutes: Double) {
        cancelTimer()
        model.timerLength = minutes * 60; model.timerEnd = .now.addingTimeInterval(minutes * 60)
        countdown = .scheduledTimer(withTimeInterval: minutes * 60, repeats: false) { _ in
            MainActor.assumeIsolated {
                IslandController.shared.cancelTimer(); NSSound(named: "Glass")?.play()
                IslandController.shared.flash(.init(icon: "bell.fill", text: "Done", good: true))
            }
        }
    }
    func cancelTimer() { countdown?.invalidate(); countdown = nil; model.timerEnd = nil }
}

/// Handles hover and file drops itself, because SwiftUI ignores both in windows that are not active.
final class IslandContainer: NSView {
    init(rootView: some View) {
        super.init(frame: .zero)
        let h = NSHostingView(rootView: rootView)
        h.sizingOptions = []; h.safeAreaRegions = []
        h.autoresizingMask = [.width, .height]; h.frame = bounds
        addSubview(h)
        registerForDraggedTypes([.fileURL])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { nil }
    override func mouseEntered(with event: NSEvent) { IslandController.shared.hover(true) }
    override func mouseDown(with event: NSEvent) { if !IslandModel.shared.expanded { IslandController.shared.set(true) } else { super.mouseDown(with: event) } }
    override func hitTest(_ p: NSPoint) -> NSView? { IslandModel.shared.expanded ? super.hitTest(p) : (bounds.contains(convert(p, from: superview)) ? self : nil) }
    override func mouseExited(with event: NSEvent) { IslandController.shared.hover(false) }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        IslandModel.shared.dropping = true; IslandController.shared.set(true, tab: .shelf); return .copy
    }
    override func draggingExited(_ s: NSDraggingInfo?) { IslandModel.shared.dropping = false; IslandController.shared.hover(false) }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let u = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let m = IslandModel.shared
        m.shelf += u.filter { !m.shelf.contains($0) }; m.dropping = false
        return !u.isEmpty
    }
}

/// Hangs from the top edge: round below, and curving outward where it meets the screen edge.
private struct IslandShape: Shape {
    var flare: CGFloat, radius: CGFloat, closed = true
    var animatableData: AnimatablePair<CGFloat, CGFloat> { get { .init(flare, radius) } set { flare = newValue.first; radius = newValue.second } }
    func path(in r: CGRect) -> Path {
        // A spring may swing below zero or past the size of the shape.
        let f = max(0, flare), c = max(0, min(radius, r.height - f, r.width / 2))
        var p = Path()
        p.move(to: CGPoint(x: r.minX - f, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + f), control: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - c))
        p.addCurve(to: CGPoint(x: r.minX + c, y: r.maxY), control1: CGPoint(x: r.minX, y: r.maxY - c * 0.4), control2: CGPoint(x: r.minX + c * 0.4, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - c, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.maxY - c), control1: CGPoint(x: r.maxX - c * 0.4, y: r.maxY), control2: CGPoint(x: r.maxX, y: r.maxY - c * 0.4))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + f))
        p.addQuadCurve(to: CGPoint(x: r.maxX + f, y: r.minY), control: CGPoint(x: r.maxX, y: r.minY))
        if closed { p.closeSubpath() }
        return p
    }
}
/// Parts come into focus one after the other while the island is still growing.
private struct Reveal: ViewModifier {
    let order: Double
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var calm
    func body(content: Content) -> some View {
        content.opacity(on ? 1 : 0).blur(radius: on || calm ? 0 : 9).offset(y: on || calm ? 0 : -14).scaleEffect(on || calm ? 1 : 0.9, anchor: .top)
            .onAppear { withAnimation(.spring(duration: 0.45, bounce: 0.22).delay(0.05 + order * 0.055)) { on = true } }
    }
}
private extension View { func reveal(_ order: Double) -> some View { modifier(Reveal(order: order)) } }

struct IslandView: View {
    @State private var m = IslandModel.shared
    @Namespace private var space
    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        let open = m.expanded, z = m.size, shape = IslandShape(flare: open ? 10 : 0, radius: open ? 30 : 11)
        // It drops first and spreads a moment later, like a liquid. Closing does not bounce.
        let tall: Animation = calm ? .smooth(duration: 0.2) : open ? .spring(duration: 0.42, bounce: 0.34) : .smooth(duration: 0.28)
        let wide: Animation = calm ? .smooth(duration: 0.2) : open ? .spring(duration: 0.5, bounce: 0.3) : .smooth(duration: 0.34)
        ZStack(alignment: .top) {
            // Glass cannot follow a growing shape cleanly, so it comes in when the shape has settled.
            if settled, open, m.options.glass { Color.clear.glassEffect(.regular, in: shape).transition(.opacity) }
            shape.fill(.black.opacity(settled && open && m.options.glass ? 0.35 : 1)).shadow(color: .black.opacity(open ? 0.35 : 0), radius: 10, y: 5)
            if open { IslandOpen(space: space).transition(.asymmetric(insertion: .identity, removal: .opacity.combined(with: .scale(scale: 0.8, anchor: .top)))) }
            else if m.active { IslandWings(space: space).transition(.opacity) }
        }
        .animation(tall) { $0.frame(height: z.height, alignment: .top) }
        .animation(wide) { $0.frame(width: z.width) }
        .task(id: open) {
            guard open, m.options.glass else { settled = false; return }
            try? await Task.sleep(for: .seconds(0.55)); if !Task.isCancelled { withAnimation(.smooth(duration: 0.3)) { settled = true } }
        }
        .overlay { if !calm { EdgeLight(shape: shape, open: open) } }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
    }
}
/// A light that runs from the middle up both sides once when the island opens, then costs nothing.
private struct EdgeLight: View {
    let shape: IslandShape, open: Bool
    var body: some View {
        KeyframeAnimator(initialValue: 0.0, trigger: open) { t in
            let t = min(1, max(0, t)), edge = IslandShape(flare: shape.flare, radius: shape.radius, closed: false)
            edge.trim(from: 0.5 - t / 2, to: 0.5 + t / 2)
                .stroke(LinearGradient(colors: [.cyan, .blue, .purple, .pink], startPoint: .leading, endPoint: .trailing), style: .init(lineWidth: 2.5, lineCap: .round)).blur(radius: 1.5)
                .opacity(open ? sin(t * .pi) : 0)
        } keyframes: { _ in LinearKeyframe(1.0, duration: 0.8); MoveKeyframe(0) }
        .allowsHitTesting(false)
    }
}

private struct IslandWings: View {
    let space: Namespace.ID
    @State private var m = IslandModel.shared
    @State private var music = NowPlaying.shared
    var body: some View {
        HStack(spacing: 0) {
            left.frame(width: m.wing); Spacer(minLength: 0); right.frame(width: m.wing)
        }
        .font(.system(size: 12, weight: .semibold)).frame(height: m.notch.height)
    }
    @ViewBuilder private var left: some View {
        if let f = m.flash { Image(systemName: f.icon).foregroundStyle(f.good ? .green : .white) }
        else if m.timerEnd != nil { Image(systemName: "timer").foregroundStyle(.orange) }
        else if Agenda.shared.soon != nil { Image(systemName: "calendar").foregroundStyle(.orange) }
        else if Builds.shared.latest != nil { Image(systemName: "hammer.fill").foregroundStyle(.cyan) }
        else if music.playing { Cover(size: 20, space: space) }
        else { Image(systemName: "cup.and.saucer.fill").foregroundStyle(.orange) }
    }
    @ViewBuilder private var right: some View {
        if let f = m.flash { Text(f.text).monospacedDigit() }
        else if let e = m.timerEnd { Text(timerInterval: Date.now...max(e, .now)).monospacedDigit().foregroundStyle(.orange).multilineTextAlignment(.center) }
        else if let e = Agenda.shared.soon { Text(timerInterval: Date.now...max(e.start, .now)).monospacedDigit().foregroundStyle(.orange).multilineTextAlignment(.center) }
        else if let b = Builds.shared.latest { Text(b.started, style: .timer).monospacedDigit().foregroundStyle(.cyan).multilineTextAlignment(.center) }
        else if music.playing { Bars().frame(width: 16, height: 12) }
        else { Circle().fill(.orange).frame(width: 5, height: 5) }
    }
}

private struct Cover: View {
    let size: CGFloat, space: Namespace.ID
    @State private var music = NowPlaying.shared
    var body: some View {
        Group {
            if let a = music.artwork { Image(nsImage: a).resizable() }
            else { Image(systemName: "music.note").font(.system(size: size * 0.45)).frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.14)) }
        }
        // The cover next to the notch flies to its place in the open island.
        .clipShape(.rect(cornerRadius: size * 0.22)).matchedGeometryEffect(id: "cover", in: space).frame(width: size, height: size)
    }
}

/// Drawn by the window server at a low frame rate, so the app itself stays asleep.
private struct Bars: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView(); v.wantsLayer = true
        for i in 0..<4 {
            let l = CALayer()
            l.backgroundColor = NSColor.systemGreen.cgColor; l.cornerRadius = 1.25
            l.frame = CGRect(x: Double(i) * 4.2, y: 0, width: 2.5, height: 12)
            let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
            a.values = [[0.3, 0.9, 0.5, 0.3], [0.8, 0.35, 1, 0.8], [0.5, 1, 0.4, 0.5], [0.9, 0.5, 0.75, 0.9]][i]
            a.duration = 0.9 + Double(i) * 0.13; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
            l.add(a, forKey: "bars"); v.layer?.addSublayer(l)
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

private struct IslandOpen: View {
    let space: Namespace.ID
    @State private var m = IslandModel.shared
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(m.tabs, id: \.self) { t in
                    Button { m.tab = t } label: {
                        Image(systemName: t.icon).font(.system(size: 11, weight: .semibold)).frame(width: 28, height: 22)
                            .background(m.tab == t ? .white.opacity(0.18) : .clear, in: .capsule).contentShape(.rect)
                    }
                    .buttonStyle(.plain).foregroundStyle(m.tab == t ? .white : .white.opacity(0.55)).help(t.title).accessibilityLabel(t.title)
                }
                Spacer()
                Button { AppDelegate.shared.openWindow(.island) } label: { Image(systemName: "gearshape").frame(width: 28, height: 22).contentShape(.rect) }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.55)).help("Settings").accessibilityLabel("Dynamic Island settings")
            }
            .frame(height: max(m.notch.height, 28)).padding(.horizontal, 14).reveal(0)
            Group {
                switch m.tab {
                case .music: MusicTab(space: space); case .today: TodayTab().reveal(1); case .timer: TimerTab().reveal(1); case .shelf: ShelfTab().reveal(1); case .clipboard: ClipTab().reveal(1); case .stats: StatsTab().reveal(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 20).padding(.bottom, 12)
        }
        .frame(width: IslandModel.open.width, height: IslandModel.open.height)
    }
}

private struct Hint: View {
    let icon: String, text: String
    var body: some View { VStack(spacing: 8) { Image(systemName: icon).font(.title2); Text(text).font(.callout) }.foregroundStyle(.white.opacity(0.55)) }
}

private struct MusicTab: View {
    let space: Namespace.ID
    @State private var music = NowPlaying.shared
    @State private var m = IslandModel.shared
    var body: some View {
        if !music.active { Hint(icon: "music.note", text: music.failed ? "macOS did not allow reading what is playing" : m.options.music ? "Play something in any app" : "Music is off in the settings").reveal(1) } else {
            VStack(spacing: 8) {
            HStack(spacing: 16) {
                Cover(size: m.options.lyrics == true ? 60 : 72, space: space)
                VStack(alignment: .leading, spacing: 3) {
                    Text(music.title).font(.headline).lineLimit(1)
                    Text(music.artist).font(.callout).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    if music.duration > 0 {
                        Group { if let s = music.started { ProgressView(timerInterval: s...s.addingTimeInterval(music.duration), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() } } else { ProgressView(value: min(1, music.elapsed / music.duration)) } }.tint(.white).frame(maxWidth: 220).padding(.top, 4)
                    }
                }.reveal(1).onTapGesture { if !music.app.isEmpty { NSWorkspace.shared.open(URL(filePath: music.app)) } }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    control("backward.fill", "Previous", .previous, 15).reveal(2)
                    control(music.playing ? "pause.fill" : "play.fill", music.playing ? "Pause" : "Play", .toggle, 24).reveal(3)
                    control("forward.fill", "Next", .next, 15).reveal(4)
                }
            }
            if m.options.lyrics == true { LyricView().reveal(3) }
            }
        }
    }
    private func control(_ icon: String, _ label: String, _ cmd: NowPlaying.Command, _ size: CGFloat) -> some View {
        Button { music.send(cmd) } label: { Image(systemName: icon).font(.system(size: size)).frame(width: 40, height: 40).contentShape(.rect) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
}

private struct TimerTab: View {
    @State private var m = IslandModel.shared
    var body: some View {
        if let e = m.timerEnd {
            HStack(spacing: 20) {
                Text(timerInterval: Date.now...max(e, .now)).font(.system(size: 44, weight: .light)).monospacedDigit()
                Spacer()
                Button("Cancel") { IslandController.shared.cancelTimer() }.buttonStyle(.glass)
            }
        } else {
            HStack(spacing: 8) {
                ForEach([5, 15, 25, 45, 60], id: \.self) { n in
                    Button { IslandController.shared.startTimer(minutes: Double(n)) } label: {
                        VStack(spacing: 0) { Text("\(n)").font(.title2.weight(.medium)).monospacedDigit(); Text("min").font(.caption).foregroundStyle(.white.opacity(0.55)) }
                            .frame(maxWidth: .infinity).frame(height: 62).background(.white.opacity(0.1), in: .rect(cornerRadius: 14)).contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

private struct ShelfTab: View {
    @State private var m = IslandModel.shared
    var body: some View {
        if m.shelf.isEmpty || m.dropping {
            Hint(icon: "tray.and.arrow.down", text: m.dropping ? "Drop to keep it here" : "Drag files onto the notch to hold them")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(m.dropping ? 0.6 : 0.2), style: .init(lineWidth: 1, dash: [5])))
        } else {
            HStack {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(m.shelf, id: \.self) { u in
                            VStack(spacing: 4) {
                                Image(nsImage: Icons.of(u.path)).resizable().frame(width: 44, height: 44)
                                Text(u.lastPathComponent).font(.caption).lineLimit(1).truncationMode(.middle).frame(width: 72)
                            }
                            .onDrag { NSItemProvider(contentsOf: u) ?? NSItemProvider() }
                            .onTapGesture(count: 2) { NSWorkspace.shared.open(u) }
                            .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) }; Button("Remove") { m.shelf.removeAll { $0 == u } } }
                        }
                    }
                }
                Button("Clear") { m.shelf = [] }.buttonStyle(.glass).controlSize(.small)
            }
        }
    }
}

private struct ClipTab: View {
    @State private var store = ClipboardStore.shared
    var body: some View {
        if store.history.items.isEmpty { Hint(icon: "doc.on.clipboard", text: "What you copy shows up here") } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    // Pinned items first, so they are always in reach.
                    ForEach(store.history.pinned + store.history.recent) { ClipCard(clip: $0) }
                }.animation(.smooth(duration: 0.25), value: store.history.pinned.map(\.id))
            }
        }
    }
}

/// Click copies. The pin shows on hover, and stays visible while the item is pinned.
private struct ClipCard: View {
    let clip: Clip
    @State private var hover = false
    var body: some View {
        Button { ClipboardStore.shared.write(clip.content); HUD.show("Copied", "checkmark") } label: {
            ClipPreview(clip: clip).font(.caption).padding(9).frame(width: 118, height: 92, alignment: .topLeading)
                .background(.white.opacity(hover ? 0.16 : 0.1), in: .rect(cornerRadius: 12)).contentShape(.rect)
        }.buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            Button { ClipboardStore.shared.pin(clip, !clip.pinned) } label: {
                Image(systemName: clip.pinned ? "pin.fill" : "pin").font(.system(size: 11, weight: .semibold)).foregroundStyle(clip.pinned ? .orange : .white)
                    .frame(width: 24, height: 24).background(.black.opacity(0.65), in: .circle).contentShape(.circle)
            }.buttonStyle(.plain).padding(5).opacity(hover || clip.pinned ? 1 : 0)
            .help(clip.pinned ? "Unpin" : "Pin").accessibilityLabel(clip.pinned ? "Unpin" : "Pin")
        }
        .onHover { hover = $0 }
    }
}

private struct StatsTab: View {
    @State private var s = Sampler.shared
    var body: some View {
        HStack(spacing: 0) {
            ring("CPU", s.cpu / 100, Fmt.pct(s.cpu))
            ring("GPU", s.gpu / 100, Fmt.pct(s.gpu))
            ring("Memory", Double(s.memUsed) / Double(s.memTotal), Fmt.pct(Double(s.memUsed) / Double(s.memTotal) * 100))
            ring("CPU temp", (s.cpuTemp ?? 0) / 110, s.cpuTemp.map { "\(Int($0))°" } ?? "–")
            if let f = s.fans.first { ring("Fan", f.max > 0 ? f.rpm / f.max : 0, f.rpm < 1 ? "Off" : Fmt.num(f.rpm)) }
        }
        .onAppear { s.begin() }.onDisappear { s.end() }
    }
    private func ring(_ t: String, _ v: Double, _ text: String) -> some View {
        VStack(spacing: 7) { Ring(value: v, text: text).frame(width: 62, height: 62); Text(t).font(.caption).foregroundStyle(.white.opacity(0.6)) }.frame(maxWidth: .infinity)
    }
}

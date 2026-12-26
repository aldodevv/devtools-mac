import DevToolsCore
import SwiftUI

struct IslandPage: View {
    @State private var m = IslandModel.shared
    @State private var music = NowPlaying.shared
    @State private var builds = Builds.shared
    @State private var f = Features.shared
    var body: some View {
        SettingsScroll {
            Card {
                FeatureToggle(feature: .island, icon: "rectangle.topthird.inset.filled", note: "Point at the notch to open it, or drop files on it")
                if Features.vorssaintRunning { Notice(text: "Vorssaint also draws over the notch. Turn its Dynamic Island off first.", icon: "exclamationmark.triangle") }
            }
            Group {
                Card(title: "Tabs") {
                    ForEach(IslandModel.Tab.allCases, id: \.self) { t in
                        HStack { Image(systemName: t.icon).frame(width: 20).foregroundStyle(.secondary); SwitchRow(t.title, on: Binding(get: { !m.options.hidden.contains(t) }, set: { on in if on { m.options.hidden.remove(t) } else if m.tabs.count > 1 { m.options.hidden.insert(t) } })) }
                    }
                }
                Card(title: "Next to the notch") {
                    SwitchRow("Music", note: music.failed ? "macOS did not allow reading what is playing" : music.active ? "Now: \(music.title)" : "From any app, also browsers", on: $m.options.music)
                    SwitchRow("Charger connected and removed", on: $m.options.charging)
                    SwitchRow("Keep awake", on: $m.options.awake)
                }
                Card(title: "Live") {
                    SwitchRow("Next event", note: "Counts down in the last five minutes, with a Join button for video calls", on: Binding(get: { m.options.calendar == true && Agenda.allowed }, set: { m.options.calendar = $0; if $0 { Agenda.shared.ask() } }))
                    SwitchRow("Builds in the terminal", note: "Adds a short block to .zshrc. Works for flutter, gradle, npm, xcodebuild and more in new terminals", on: Binding(get: { m.options.builds == true && builds.installed }, set: { v in Task { await builds.set(v) } }))
                    if let p = builds.problem { Notice(text: p, icon: "exclamationmark.triangle") }
                    SwitchRow("Lyrics", note: "Sends the title and artist to lrclib.net while the music tab is open", on: Binding(get: { m.options.lyrics == true }, set: { m.options.lyrics = $0 }))
                    Notice(text: "These wait for events. While nothing happens they use no processor time.")
                }.onAppear { builds.check() }
                Card(title: "Behavior") {
                    SwitchRow("Open when the pointer is over it", note: "When off, click the notch", on: $m.options.hover)
                    if m.options.hover { SliderRow(title: "Wait before opening", range: 0...1000, step: 50, label: "\(Int(m.options.delay)) ms", value: $m.options.delay) }
                    HStack { Text("Opening animation"); Spacer(); Button("Play") { IslandController.shared.preview() }.controlSize(.small) }
                    SwitchRow("Liquid Glass when open", note: "Black matches the notch better", on: $m.options.glass)
                }
            }.disabled(!f[.island])
        }
    }
}

struct LayoutPage: View {
    var body: some View {
        SettingsScroll {
            Card {
                FeatureToggle(feature: .windowKeys, icon: "rectangle.split.2x1", note: "Move the front window from the keyboard")
                ForEach(WindowSlot.allCases) { s in if let a = HotKeys.all.first(where: { $0.id == "window.\(s.rawValue)" }) { ShortcutRow(action: a) { SlotIcon(unit: s.unit) } } }
            }
        }
    }
}
struct SlotIcon: View {
    let unit: CGRect?
    var body: some View {
        let u = unit ?? CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        ZStack(alignment: .topLeading) { RoundedRectangle(cornerRadius: 3).fill(.quaternary); RoundedRectangle(cornerRadius: 2).fill(Color.data).frame(width: 28 * u.width, height: 18 * u.height).offset(x: 28 * u.minX, y: 18 * u.minY) }.frame(width: 28, height: 18)
    }
}

struct SwitcherPage: View {
    @State private var s = Switcher.shared
    @State private var f = Features.shared
    var body: some View {
        SettingsScroll {
            Card {
                FeatureToggle(feature: .switcher, icon: "macwindow.on.rectangle", note: "Hold \(s.options.trigger.rawValue) and let go on the window you want")
                if Features.vorssaintRunning, s.options.trigger == .command { Notice(text: "If Vorssaint's switcher is on, turn it off there. Both would answer ⌘ Tab.", icon: "exclamationmark.triangle") }
            }
            Group {
                Card(title: "Layout") {
                    HStack(spacing: 10) { ForEach(Switcher.Layout.allCases, id: \.self) { l in LayoutChoice(layout: l, on: s.options.layout == l) { s.options.layout = l; s.preview() } } }
                    Notice(text: "Pick one to see it for a few seconds.")
                    if s.options.layout != .list, !CGPreflightScreenCaptureAccess() { HStack { Notice(text: "Previews need Screen Recording. Without it you see icons.", icon: "lock"); Spacer(); Button("Allow…") { CGRequestScreenCaptureAccess() }.controlSize(.small) } }
                }
                Card(title: "Keys") {
                    ChoiceRow("Open with", Switcher.Trigger.allCases.map { ($0, $0.rawValue) }, $s.options.trigger)
                    if s.options.trigger == .option { HStack { Notice(text: "⌘ Tab still opens the switcher of macOS, which has no layouts.", icon: "exclamationmark.triangle"); Spacer(); Button("Use ⌘ Tab") { s.options.trigger = .command }.controlSize(.small) } }
                    Notice(text: "\(s.options.trigger == .option ? "⌥" : "⌘") ` steps through the windows of the front app. While it is open: ⇧ or ← goes back, W closes, Q quits, Esc cancels.")
                    SwitchRow("Show these hints below the icons", on: $s.options.hints)
                    SwitchRow("Select by pointing", on: $s.options.hover)
                    SliderRow(title: "Wait before it appears", range: 0...500, step: 25, label: "\(Int(s.options.delay)) ms", value: $s.options.delay)
                }
                Card(title: "Windows") {
                    ChoiceRow("Minimized windows", Switcher.Minimized.allCases.map { ($0, $0.rawValue) }, $s.options.minimized)
                    ChoiceRow("Apps without a window", Switcher.Empty.allCases.map { ($0, $0.rawValue) }, $s.options.empty)
                    ChoiceRow("Show on the display", Switcher.Place.allCases.map { ($0, $0.rawValue) }, $s.options.place)
                    SwitchRow("Only windows on the display with the pointer", on: $s.options.currentScreen)
                }
            }.disabled(!f[.switcher])
        }
    }
}
private struct LayoutChoice: View {
    let layout: Switcher.Layout, on: Bool, pick: () -> Void
    var body: some View {
        Button(action: pick) {
            VStack(spacing: 8) {
                VStack(spacing: 5) {
                    if layout == .previews { HStack(spacing: 5) { ForEach(0..<3) { box($0 == 0, 34, 24) } } }
                    if layout == .icons { HStack(spacing: 7) { ForEach(0..<4) { box($0 == 0, 24, 24) } } }
                    if layout == .list { ForEach(0..<3) { i in HStack(spacing: 5) { box(i == 0, 11, 11); Capsule().fill(i == 0 ? AnyShapeStyle(Color.data) : AnyShapeStyle(.tertiary)).frame(width: 62, height: 5) } } }
                }.frame(maxWidth: .infinity).frame(height: 62).background(.quaternary, in: .rect(cornerRadius: 9))
                Text(layout.rawValue).font(.callout.weight(on ? .semibold : .regular))
            }.padding(8).background(on ? AnyShapeStyle(.tint.opacity(0.28)) : AnyShapeStyle(.quinary), in: .rect(cornerRadius: 13)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func box(_ on: Bool, _ w: CGFloat, _ h: CGFloat) -> some View { RoundedRectangle(cornerRadius: 4).fill(on ? AnyShapeStyle(Color.data) : AnyShapeStyle(.tertiary)).frame(width: w, height: h) }
}

@MainActor
enum SwitcherPanel {
    private static var panel: NSPanel?
    static func show() {
        close()
        let m = NSEvent.mouseLocation, s = (Switcher.shared.options.place == .main ? NSScreen.screens.first : NSScreen.screens.first { $0.frame.contains(m) }) ?? NSScreen.main
        guard let area = s?.visibleFrame else { return }
        let p = NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.isReleasedWhenClosed = false; p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let h = NSHostingView(rootView: SwitcherView(width: area.width - 80, height: area.height - 80)); h.sizingOptions = []
        p.contentView = h; p.orderFrontRegardless(); panel = p
    }
    static func close() { let p = panel; panel = nil; p?.orderOut(nil); p?.contentView = nil }
}
struct SwitcherView: View {
    let width: CGFloat, height: CGFloat
    @State private var s = Switcher.shared
    @State private var start = NSEvent.mouseLocation
    var body: some View {
        let o = s.options, e = s.entries.indices.contains(s.index) ? s.entries[s.index] : nil
        ZStack {
            // A click beside the panel closes it.
            Color.black.opacity(0.001).onTapGesture { s.cancel() }
            VStack(spacing: 12) {
                switch o.layout {
                case .icons:
                    grid(112) { i, e in Image(nsImage: e.app.icon ?? Icons.of("")).resizable().frame(width: 96, height: 96) }
                    // Only needed when there is a window to choose.
                    if let e, e.windows.count > 1 { windows(e) }
                    if let e { Text(title(e)).font(.callout.weight(.medium)).lineLimit(1).frame(maxWidth: 420) }
                case .previews:
                    grid(256) { i, e in
                        VStack(spacing: 6) {
                            thumb(e.windows.first, e, 240, 150)
                            HStack(spacing: 6) { Image(nsImage: e.app.icon ?? Icons.of("")).resizable().frame(width: 16, height: 16); Text(title(e)).font(.caption).lineLimit(1) }.frame(width: 240)
                        }
                    }
                case .list:
                    ScrollViewReader { r in
                        ScrollView {
                            VStack(spacing: 2) {
                                ForEach(Array(s.entries.enumerated()), id: \.element.id) { i, e in
                                    HStack(spacing: 10) { Image(nsImage: e.app.icon ?? Icons.of("")).resizable().frame(width: 24, height: 24); Text(e.name).fontWeight(.medium); Text(e.windows.first?.title ?? "").foregroundStyle(.secondary).lineLimit(1); Spacer() }
                                        .padding(.horizontal, 10).frame(height: 36).modifier(Pick(index: i, on: i == s.index, start: start)).id(i)
                                }
                            }
                        }.frame(width: 460, height: min(height - 80, CGFloat(s.entries.count) * 38)).onChange(of: s.index) { r.scrollTo(s.index) }
                    }
                }
                if o.hints { Text("⇥ next   ⇧ or ← back   ` windows   W close   Q quit   ⎋ cancel").font(.caption).foregroundStyle(.secondary) }
            }.padding(18).panelGlass(28).fixedSize()
        }
    }
    private func title(_ e: Switcher.Entry) -> String {
        let w = e.windows.indices.contains(s.window) && s.options.layout == .icons ? e.windows[s.window] : e.windows.first
        return w.map { $0.title.isEmpty || $0.title == e.name ? e.name : "\(e.name) – \($0.title)" } ?? e.name
    }
    private func grid<C: View>(_ cell: CGFloat, @ViewBuilder _ content: @escaping (Int, Switcher.Entry) -> C) -> some View {
        let per = max(1, min(s.entries.count, Int((width - 36) / (cell + 6))))
        return VStack(spacing: 6) {
            ForEach(Array(stride(from: 0, to: s.entries.count, by: per)), id: \.self) { row in
                HStack(spacing: 6) { ForEach(row..<min(row + per, s.entries.count), id: \.self) { i in content(i, s.entries[i]).padding(8).modifier(Pick(index: i, on: i == s.index, start: start)) } }
            }
        }
    }
    @ViewBuilder private func windows(_ e: Switcher.Entry) -> some View {
        if !e.windows.isEmpty {
            HStack(spacing: 8) {
                ForEach(Array(e.windows.prefix(6).enumerated()), id: \.offset) { i, w in
                    thumb(w, e, 150, 94).overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(i == s.window ? Color.accentColor : .clear, lineWidth: 3) }.onTapGesture { s.select(s.index, i); s.commit() }
                }
            }
        }
    }
    private func thumb(_ w: Switcher.Window?, _ e: Switcher.Entry, _ x: CGFloat, _ y: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9).fill(.quaternary)
            if let w, let i = s.images[w.id] { Image(decorative: i, scale: 2).resizable().scaledToFit().clipShape(.rect(cornerRadius: 6)).padding(4) }
            else { VStack(spacing: 4) { Image(nsImage: e.app.icon ?? Icons.of("")).resizable().frame(width: 36, height: 36); if w?.minimized == true { Text("Minimized").font(.caption2).foregroundStyle(.secondary) } } }
        }.frame(width: x, height: y)
    }
}
private struct Pick: ViewModifier {
    let index: Int, on: Bool, start: CGPoint
    @State private var s = Switcher.shared
    func body(content: Content) -> some View {
        content.background(on ? AnyShapeStyle(.tint.opacity(0.35)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 14)).contentShape(.rect)
            // The panel may open under a pointer that has not moved. That is not a choice.
            .onHover { if $0, s.options.hover, NSEvent.mouseLocation != start { s.select(index) } }.onTapGesture { s.select(index); s.commit() }
    }
}

import AppKit
import DevToolsCore
import SwiftUI

extension Color {
    /// Validated chart colors, one step for light and one for dark.
    init(light: UInt32, dark: UInt32) {
        func c(_ v: UInt32) -> NSColor { NSColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: 1) }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) })
    }
    static let data = Color(light: 0x257DE0, dark: 0x338CED)
}

extension StorageKind {
    var color: Color {
        switch self {
        case .apps: Color(light: 0x257DE0, dark: 0x338CED); case .developer: Color(light: 0xF47230, dark: 0xE76624)
        case .documents: Color(light: 0x00B894, dark: 0x00A888); case .media: Color(light: 0xF2A600, dark: 0xD28E05)
        case .appData: Color(light: 0xEE7FAC, dark: 0xE24D8B); case .caches: Color(light: 0x008A17, dark: 0x0AAC23)
        case .other: Color(light: 0x6A4CE2, dark: 0x9887EF); case .system: Color(light: 0x9A9A9A, dark: 0x6E6E6E)
        }
    }
}

@MainActor
enum Icons {
    private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 150; return c }()
    static func of(_ path: String) -> NSImage {
        if let i = cache.object(forKey: path as NSString) { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        i.size = NSSize(width: 32, height: 32)
        cache.setObject(i, forKey: path as NSString)
        return i
    }
}

/// The blurred desktop behind the whole window. The window server draws it, the app does nothing for it.
/// The tint on top keeps text readable on any wallpaper.
struct Backdrop: View {
    @AppStorage("glass.window") private var glass = true
    var body: some View { if glass { ZStack { Blur(); Color(nsColor: .windowBackgroundColor).opacity(0.62) }.ignoresSafeArea() } }
    private struct Blur: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView { let v = NSVisualEffectView(); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active; return v }
        func updateNSView(_ v: NSVisualEffectView, context: Context) {}
    }
}
private struct CardStyle: ViewModifier {
    let radius: CGFloat
    @AppStorage("glass.window") private var glass = true
    func body(content: Content) -> some View {
        if glass { content.glassEffect(.regular, in: .rect(cornerRadius: radius)) } else { content.background(.quinary, in: .rect(cornerRadius: radius, style: .continuous)) }
    }
}
private struct PanelStyle: ViewModifier {
    let radius: CGFloat
    @AppStorage("glass.panel") private var glass = true
    func body(content: Content) -> some View {
        if glass { content.glassEffect(.regular, in: .rect(cornerRadius: radius)) } else { content.background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: radius)).overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.separator) } }
    }
}
extension View {
    func card(_ radius: CGFloat = 18) -> some View { modifier(CardStyle(radius: radius)) }
    func panelGlass(_ radius: CGFloat) -> some View { modifier(PanelStyle(radius: radius)) }
}

struct Card<Content: View>: View {
    var title: String?, padding: CGFloat = 14
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.headline) }
            content
        }
        .padding(padding).frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

struct Ring: View {
    let value: Double, text: String
    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 5)
            Circle().trim(from: 0, to: min(1, max(0, value))).stroke(Color.data, style: .init(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
            Text(text).font(.system(size: 13, weight: .semibold)).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1).padding(8)
        }
    }
}

struct Sparkline: View {
    let values: [Double]; var top: Double?
    var body: some View {
        Canvas { g, z in
            guard values.count > 1 else { return }
            let hi = max(top ?? 0, top == nil ? (values.max() ?? 1) * 1.15 : 0, 0.001), step = z.width / 59
            let pts = values.enumerated().map { CGPoint(x: z.width - Double(values.count - 1 - $0.offset) * step, y: z.height - 1 - min(1, $0.element / hi) * (z.height - 2)) }
            var line = Path(); line.addLines(pts)
            var area = line
            area.addLine(to: CGPoint(x: pts.last!.x, y: z.height)); area.addLine(to: CGPoint(x: pts[0].x, y: z.height)); area.closeSubpath()
            g.fill(area, with: .color(.data.opacity(0.14))); g.stroke(line, with: .color(.data), style: .init(lineWidth: 2, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

struct Meter: View {
    let value: Double; var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            Capsule().fill(.quaternary)
            Capsule().fill(Color.data).frame(width: max(height, g.size.width * min(1, max(0, value))))
        }.frame(height: height)
    }
}

struct FeatureToggle: View {
    let feature: Feature, icon: String; var note: String?
    @State private var features = Features.shared
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 20).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(feature.title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if features[feature], feature.needsAccessibility, !Access.accessibility {
                Button("Allow…") { Access.requestAccessibility() }.controlSize(.small).help("Needs Accessibility access")
            }
            Toggle(feature.title, isOn: Binding(get: { features[feature] }, set: { features[feature] = $0 })).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct Notice: View {
    let text: String; var icon = "info.circle"
    var body: some View { Label(text, systemImage: icon).font(.callout).foregroundStyle(.secondary) }
}

struct ClipPreview: View {
    let clip: Clip
    var body: some View {
        switch clip.content {
        case .text(let s) where clip.secret: Label("Password, \(s.count) characters", systemImage: "key")
        case .text(let s): Text(s.prefix(300).trimmingCharacters(in: .whitespacesAndNewlines))
        case .files(let u): Label(u.count == 1 ? u[0].lastPathComponent : "\(u.count) files", systemImage: "doc")
        case .image(let f, _, let label):
            HStack(spacing: 8) { Thumb(url: f); Text("Image, \(label)") }
        }
    }
}

struct Thumb: View {
    let url: URL
    @State private var image: CGImage?
    var body: some View {
        Group { if let image { Image(decorative: image, scale: 2).resizable().scaledToFit() } else { Color.clear } }
            .frame(width: 44, height: 30).clipShape(.rect(cornerRadius: 4))
            .task(id: url) {
                let u = url
                image = await Task.detached {
                    CGImageSourceCreateWithURL(u as CFURL, nil).flatMap {
                        CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary)
                    }
                }.value
            }
    }
}

@MainActor
enum HUD {
    private static var panel: NSPanel?, hide: DispatchWorkItem?
    static func show(_ text: String, _ icon: String) {
        hide?.cancel(); panel?.orderOut(nil)
        let v = NSHostingView(rootView: Label(text, systemImage: icon).font(.system(size: 14, weight: .medium)).padding(.horizontal, 18).padding(.vertical, 11).glassEffect(.regular, in: .capsule).padding(20))
        let z = v.fittingSize, s = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let p = NSPanel(contentRect: CGRect(x: s.midX - z.width / 2, y: s.minY + 70, width: z.width, height: z.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.ignoresMouseEvents = true; p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.contentView = v
        p.orderFrontRegardless(); panel = p
        let w = DispatchWorkItem { MainActor.assumeIsolated { panel?.orderOut(nil); panel = nil } }
        hide = w; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }
}

/// ⌃⌘V: number keys paste right away, arrows and Return work too.
@MainActor
enum ClipPicker {
    private static var panel: KeyPanel?
    static func toggle() {
        if panel != nil { return close() }
        guard Features.shared[.clipboard] else { return HUD.show("Clipboard history is off", "doc.on.clipboard") }
        let v = NSHostingView(rootView: ClipPickerView()), z = v.fittingSize, m = NSEvent.mouseLocation
        let s = (NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let o = CGPoint(x: min(max(s.minX + 8, m.x - z.width / 2), s.maxX - z.width - 8), y: min(max(s.minY + 8, m.y - z.height), s.maxY - z.height - 8))
        let p = KeyPanel(contentRect: CGRect(origin: o, size: z), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear; p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.contentView = v; p.lost = { close() }
        panel = p; p.makeKeyAndOrderFront(nil)
    }
    static func close() { let p = panel; panel = nil; p?.lost = {}; p?.orderOut(nil) }
}

struct ClipPickerView: View {
    @State private var store = ClipboardStore.shared
    @State private var index = 0
    @FocusState private var focused: Bool
    var body: some View {
        let items = ordered
        VStack(spacing: 2) {
            if items.isEmpty { Text("Nothing copied yet").foregroundStyle(.secondary).padding(24) }
            ForEach(Array(items.enumerated()), id: \.element.id) { i, c in
                HStack(spacing: 10) {
                    Text(c.pinned ? letter(i - store.history.recent.count) : "\((i + 1) % 10)").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(.secondary).frame(width: 14)
                    ClipPreview(clip: c).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if c.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange) }
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(i == index ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 9))
                .contentShape(.rect).onHover { if $0 { index = i } }.onTapGesture { choose(i) }
            }
        }
        .padding(8).frame(width: 360).panelGlass(18)
        .focusable().focusEffectDisabled().focused($focused).onAppear { focused = true }
        .onKeyPress { k in
            switch k.key {
            case .escape: ClipPicker.close()
            case .downArrow: index = min(items.count - 1, index + 1)
            case .upArrow: index = max(0, index - 1)
            case .return: choose(index)
            default:
                if let n = Int(k.characters) { let i = (n + 9) % 10; if i < store.history.recent.count { choose(i) } }
                else if let v = k.characters.lowercased().unicodeScalars.first?.value, (97...122).contains(v) { choose(store.history.recent.count + Int(v) - 97) } else { return .ignored }
            }
            return .handled
        }
    }
    /// The newest clips have numbers, pinned ones have letters.
    private var ordered: [Clip] { store.history.recent + store.history.pinned.prefix(12) }
    private func letter(_ i: Int) -> String { String(UnicodeScalar(UInt8(65 + min(25, max(0, i))))) }
    private func choose(_ i: Int) {
        let items = ordered
        guard items.indices.contains(i) else { return }
        ClipPicker.close(); store.paste(items[i])
    }
}

/// The battery warning. It never takes the keyboard, so typing cannot answer it by accident.
@MainActor
enum GuardPanel {
    private static var panel: NSPanel?
    static func show() {
        close()
        let v = NSHostingView(rootView: GuardView()), z = v.fittingSize, s = NSScreen.main?.visibleFrame ?? .zero
        let p = NSPanel(contentRect: CGRect(x: s.midX - z.width / 2, y: s.maxY - z.height - 14, width: z.width, height: z.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.isReleasedWhenClosed = false; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.contentView = v
        p.orderFrontRegardless(); panel = p; NSSound(named: "Funk")?.play()
    }
    static func close() { let p = panel; panel = nil; p?.orderOut(nil); p?.contentView = nil }
}
struct GuardView: View {
    @State private var g = BatteryGuard.shared
    var body: some View {
        if let a = g.alert {
            let name = EnergyTracker.name(a.app), quit = a.kind == .opened ? g.held.first { $0.app == a.app }?.quit == true : g.options.quit
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(nsImage: Icons.of(a.app)).resizable().frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(a.kind == .draining ? "\(name) drains your battery" : "\(name) is on hold to save battery").font(.headline)
                        Text(a.kind == .draining ? "About \(Fmt.num(a.rate))% of a full battery an hour, for processing alone." : "It works again when you connect the charger.").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let u = a.until { Text(timerInterval: Date.now...max(u, .now), showsHours: false).font(.title2.weight(.semibold)).monospacedDigit().frame(width: 58, alignment: .trailing) }
                }
                if a.kind == .draining { Text(quit ? "When the time is up it is closed, and stays closed until you charge. Save your work." : "When the time is up it is paused until you charge. Nothing you have open in it is lost.").font(.callout) }
                HStack {
                    if a.kind == .draining { Button("Always allow") { g.accept(always: true) }.buttonStyle(.borderless) }
                    Spacer()
                    Button("I understand, keep it running") { g.accept() }
                    Button(a.kind == .opened ? "Keep it on hold" : quit ? "Close now" : "Pause now") { g.hold() }.buttonStyle(.borderedProminent)
                }
            }.padding(18).frame(width: 470).panelGlass(24).fixedSize().padding(10)
        }
    }
}

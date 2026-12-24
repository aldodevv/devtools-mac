import SwiftUI

/// A page is also a part that can be installed or removed on its own.
enum Page: String, CaseIterable, Identifiable {
    case overview, fans, battery, processes, sound, bluetooth, island, layout, switcher, keyboard, mouse, shortcuts, clipboard, ocr, tools, storage, homebrew, config, passwords, features, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: "Overview"; case .fans: "Fans & Temperature"; case .battery: "Battery"; case .processes: "Processes & Ports"; case .sound: "Sound"; case .bluetooth: "Bluetooth"
        case .island: "Dynamic Island"; case .layout: "Window Layout"; case .switcher: "Window Switcher"; case .keyboard: "Keyboard"; case .mouse: "Mouse"; case .shortcuts: "Shortcuts"
        case .clipboard: "Clipboard"; case .ocr: "Text from Images"; case .tools: "Quick Tools"; case .storage: "Storage & Apps"; case .homebrew: "Homebrew"; case .config: "Config Files"; case .passwords: "Passwords"
        case .features: "Features"; case .settings: "General"
        }
    }
    var icon: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"; case .fans: "fan"; case .battery: "battery.75percent"; case .processes: "cpu"; case .sound: "speaker.wave.2"; case .bluetooth: "dot.radiowaves.left.and.right"
        case .island: "rectangle.topthird.inset.filled"; case .layout: "rectangle.split.2x1"; case .switcher: "macwindow.on.rectangle"; case .keyboard: "keyboard"; case .mouse: "computermouse"; case .shortcuts: "command"
        case .clipboard: "doc.on.clipboard"; case .ocr: "text.viewfinder"; case .tools: "wrench.and.screwdriver"; case .storage: "internaldrive"; case .homebrew: "shippingbox"; case .config: "doc.text"; case .passwords: "key"
        case .features: "square.stack.3d.up"; case .settings: "gearshape"
        }
    }
    var optional: Bool { ![.overview, .shortcuts, .features, .settings].contains(self) }
    var summary: String {
        switch self {
        case .fans: "Temperatures, and fan speed by hand or by curve"; case .battery: "Use by app, and a warning for apps that drain it"; case .processes: "What runs, and which program uses a port"
        case .sound: "Volume and output for every app"; case .bluetooth: "Off when locked, asleep or low on battery"; case .island: "Music, timer, file shelf and stats in the notch"; case .layout: "Move windows from the keyboard"
        case .switcher: "Switch windows with previews"; case .keyboard: "Key repeat, remaps, snippets"; case .mouse: "Wheel direction and side buttons"; case .clipboard: "The last 10 things you copied"; case .ocr: "Copy text out of the screen or an image"
        case .tools: "Keep awake, dark mode, color picker and more"; case .storage: "What takes up space, and removing apps with their data"; case .homebrew: "Update packages"; case .config: "Edit .zshrc, .netrc, agent rules and more"; case .passwords: "Logins behind Touch ID"
        default: ""
        }
    }
    /// What it does while no window is open.
    var cost: String {
        switch self {
        case .battery: "Checks once a minute"; case .clipboard: "Checks once a second"; case .island: "Waits for music events"; case .bluetooth: "Waits for lock and sleep"; case .sound: "Only while an app has its own volume"
        case .layout, .ocr: "Waits for its shortcut"; case .switcher, .mouse, .keyboard: "Only for keys or buttons it needs"
        default: "Nothing in the background"
        }
    }
    static let groups: [(String, [Page])] = [
        ("System", [.fans, .battery, .processes]), ("Sound & Devices", [.sound, .bluetooth]), ("Windows & Island", [.island, .layout, .switcher]), ("Keyboard & Mouse", [.keyboard, .mouse, .shortcuts]),
        ("Clipboard & Tools", [.clipboard, .ocr, .tools]), ("Apps & Files", [.storage, .homebrew, .config, .passwords]), ("DevTools", [.features, .settings]),
    ]
    /// Undoes what the part changed and removes what it stored. Saved passwords and config backups stay.
    @MainActor func cleanUp() {
        switch self {
        case .fans: Task { await FanController.shared.disable() }
        case .battery: EnergyTracker.shared.erase()
        case .clipboard: ClipboardStore.shared.clear()
        case .sound: Sound.shared.reset()
        case .keyboard: KeyboardSettings.shared.clearRemaps()
        case .passwords: Passwords.shared.lock()
        case .tools: Tools.shared.stopAwake()
        default: break
        }
    }
}

struct MainView: View {
    @State var page: Page
    @State private var features = Features.shared
    @AppStorage("sidebar.closed") private var closed = ""
    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { Optional(page) }, set: { if let p = $0 { page = p } })) {
                Label(Page.overview.title, systemImage: Page.overview.icon).tag(Page.overview)
                ForEach(Page.groups, id: \.0) { g in
                    let shown = g.1.filter(features.has)
                    if !shown.isEmpty { Section(g.0, isExpanded: expanded(g.0)) { ForEach(shown) { Label($0.title, systemImage: $0.icon).tag($0) } } }
                }
            }.listStyle(.sidebar).navigationSplitViewColumnWidth(min: 200, ideal: 215, max: 250)
        } detail: {
            Group {
                switch features.has(page) ? page : .features {
                case .overview: OverviewPage(page: $page); case .fans: FansPage(); case .battery: BatteryPage(); case .processes: ProcessesPage(); case .sound: SoundPage(); case .bluetooth: BluetoothPage()
                case .island: IslandPage(); case .layout: LayoutPage(); case .switcher: SwitcherPage(); case .keyboard: KeyboardPage(); case .mouse: MousePage(); case .shortcuts: ShortcutsPage()
                case .clipboard: ClipboardPage(); case .ocr: OCRPage(); case .tools: ToolsPage(); case .storage: StoragePage(); case .homebrew: BrewView(); case .config: ConfigPage(); case .passwords: PasswordsPage()
                case .features: FeaturesPage(page: $page); case .settings: SettingsPage()
                }
            }.navigationTitle(features.has(page) ? page.title : Page.features.title).scrollEdgeEffectStyle(.soft, for: .top)
        }
        .frame(minWidth: 880, minHeight: 560).background { Backdrop() }
    }
    private func expanded(_ g: String) -> Binding<Bool> {
        let list = closed.split(separator: "|").map(String.init)
        return Binding(get: { !list.contains(g) }, set: { closed = ($0 ? list.filter { $0 != g } : list + [g]).joined(separator: "|") })
    }
}

/// What opens from the menu bar: the numbers and switches used every day, nothing else.
struct QuickPanel: View {
    @State private var s = Sampler.shared
    @State private var fan = FanController.shared
    @State private var clips = ClipboardStore.shared
    @State private var features = Features.shared
    @State private var bat = BatteryGuard.shared
    let open: (Page) -> Void
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                ring("CPU", s.cpu / 100, Fmt.pct(s.cpu), .processes); ring("Memory", Double(s.memUsed) / Double(s.memTotal), Fmt.pct(Double(s.memUsed) / Double(s.memTotal) * 100), .processes)
                ring("Temp", (s.cpuTemp ?? 0) / 110, s.cpuTemp.map { "\(Int($0))°" } ?? "–", .fans); ring("Battery", Double(s.battery.percent) / 100, "\(s.battery.percent)%", .battery)
            }
            ForEach(bat.held, id: \.app) { h in
                HStack { Image(nsImage: Icons.of(h.app)).resizable().frame(width: 20, height: 20); Text("\(EnergyTracker.name(h.app)) \(h.quit ? "closed" : "paused")").lineLimit(1); Spacer(); Button(h.quit ? "Allow" : "Resume") { bat.resume(h.app) }.controlSize(.small) }
                    .padding(10).background(.quinary, in: .rect(cornerRadius: 11))
            }
            if features.has(.fans), let f = s.fans.first {
                HStack(spacing: 10) {
                    Image(systemName: "fan").foregroundStyle(.secondary); Text(f.rpm < 1 ? "Off" : "\(Int(f.rpm)) rpm").monospacedDigit(); Spacer()
                    if fan.helper == .ready { Picker("Fan", selection: $fan.choice) { ForEach(FanController.Choice.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize() } else { Button("Control…") { open(.fans) }.controlSize(.small) }
                }.padding(10).background(.quinary, in: .rect(cornerRadius: 11))
            }
            if features.has(.tools) || features.has(.ocr) { ToolGrid(minimum: 140) }
            if !clips.history.items.isEmpty {
                VStack(spacing: 0) {
                    ForEach(clips.history.items.prefix(3)) { c in
                        Button { clips.write(c.content); HUD.show("Copied", "checkmark") } label: { HStack { ClipPreview(clip: c).lineLimit(1); Spacer(); Image(systemName: "doc.on.doc").foregroundStyle(.tertiary) }.font(.callout).padding(.horizontal, 10).frame(height: 30).contentShape(.rect) }.buttonStyle(.plain)
                    }
                }.background(.quinary, in: .rect(cornerRadius: 11))
            }
            HStack { Button("Open DevTools") { open(.overview) }; Spacer(); Button("Settings", systemImage: "gearshape") { open(.settings) }.labelStyle(.iconOnly); Button("Quit", systemImage: "power") { NSApp.terminate(nil) }.labelStyle(.iconOnly) }.buttonStyle(.borderless)
        }.padding(14).frame(width: 330).onAppear { s.begin(); fan.refresh() }.onDisappear { s.end() }
    }
    private func ring(_ t: String, _ v: Double, _ text: String, _ p: Page) -> some View {
        Button { open(p) } label: { VStack(spacing: 5) { Ring(value: v, text: text).frame(width: 56, height: 56); Text(t).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity).contentShape(.rect) }.buttonStyle(.plain)
    }
}

/// Its top edge is pinned under the menu bar, so nothing can slide off the screen. Taller content scrolls.
@MainActor
enum MenuPanel {
    private static var panel: KeyPanel?, outside: Any?, top: CGPoint = .zero, limit: CGFloat = 600
    static var isOpen: Bool { panel != nil }
    static func toggle(from b: NSStatusBarButton) {
        if panel != nil { return close() }
        guard let w = b.window, let s = w.screen ?? NSScreen.main else { return }
        let v = s.visibleFrame, y = min(w.frame.minY, v.maxY) - 5
        top = CGPoint(x: min(max(v.minX + 8, w.frame.midX - 165), v.maxX - 338), y: y); limit = y - v.minY - 8
        let p = KeyPanel(contentRect: CGRect(x: top.x, y: top.y - 420, width: 330, height: 420), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.lost = { close() }
        let h = NSHostingView(rootView: PanelRoot(limit: limit) { page in close(); AppDelegate.shared.openWindow(page) }); h.sizingOptions = []
        panel = p; p.contentView = h; p.makeKeyAndOrderFront(nil)
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            // A click on our own menu bar icon is handled by its button.
            MainActor.assumeIsolated { if !w.frame.contains(NSEvent.mouseLocation) { close() } }
        }
    }
    static func resize(_ h: CGFloat) {
        let z = min(h, limit)
        panel?.setFrame(CGRect(x: top.x, y: top.y - z, width: 330, height: z), display: true)
    }
    static func close() {
        if let outside { NSEvent.removeMonitor(outside) }; outside = nil
        let p = panel; panel = nil; p?.lost = {}; p?.orderOut(nil); p?.contentView = nil
    }
}
final class KeyPanel: NSPanel {
    var lost: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func resignKey() { super.resignKey(); lost() }
    override func cancelOperation(_ sender: Any?) { lost() }
}
struct PanelRoot: View {
    let limit: CGFloat, open: (Page) -> Void
    @State private var height: CGFloat = 420
    var body: some View {
        ScrollView {
            QuickPanel(open: open).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0; MenuPanel.resize($0) }
        }
        .scrollIndicators(height > limit ? .automatic : .never).scrollBounceBehavior(.basedOnSize)
        .frame(width: 330, height: min(height, limit)).panelGlass(22).frame(maxHeight: .infinity, alignment: .top)
    }
}

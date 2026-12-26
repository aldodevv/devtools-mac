import SwiftUI

/// A page is also a part that can be installed or removed on its own.
enum Page: String, CaseIterable, Identifiable {
    case overview, fans, battery, processes, sound, bluetooth, island, layout, switcher, keyboard, mouse, shortcuts, clipboard, ocr, tools, storage, homebrew, config, passwords, features, settings, apps, devclean, ports, modes, capture
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: "Overview"; case .fans: "Fans & Temperature"; case .battery: "Battery"; case .processes: "Processes"; case .sound: "Sound"; case .bluetooth: "Bluetooth"
        case .island: "Dynamic Island"; case .layout: "Window Layout"; case .switcher: "Window Switcher"; case .keyboard: "Keyboard"; case .mouse: "Mouse"; case .shortcuts: "Shortcuts"
        case .clipboard: "Clipboard"; case .ocr: "Text from Images"; case .tools: "Quick Tools"; case .storage: "Storage"; case .homebrew: "Homebrew"; case .config: "Config Files"; case .passwords: "Passwords"
        case .features: "Features"; case .settings: "General"
        case .apps: "Apps"; case .devclean: "Dev Cleanup"; case .ports: "Local Ports"; case .modes: "Modes"; case .capture: "Screenshot & Recording"
        }
    }
    var icon: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"; case .fans: "fan"; case .battery: "battery.75percent"; case .processes: "cpu"; case .sound: "speaker.wave.2"; case .bluetooth: "dot.radiowaves.left.and.right"
        case .island: "rectangle.topthird.inset.filled"; case .layout: "rectangle.split.2x1"; case .switcher: "macwindow.on.rectangle"; case .keyboard: "keyboard"; case .mouse: "computermouse"; case .shortcuts: "command"
        case .clipboard: "doc.on.clipboard"; case .ocr: "text.viewfinder"; case .tools: "wrench.and.screwdriver"; case .storage: "internaldrive"; case .homebrew: "shippingbox"; case .config: "doc.text"; case .passwords: "key"
        case .features: "square.stack.3d.up"; case .settings: "gearshape"
        case .apps: "square.grid.2x2"; case .devclean: "hammer"; case .ports: "network"; case .modes: "slider.horizontal.3"; case .capture: "camera.viewfinder"
        }
    }
    var optional: Bool { ![.overview, .shortcuts, .features, .settings].contains(self) }
    var summary: String {
        switch self {
        case .fans: "Cools by itself above a temperature you set, and warns about heat"; case .battery: "Use by app, and a warning for apps that drain it"; case .processes: "What runs, and what it uses"
        case .sound: "Volume and output for every app"; case .bluetooth: "Off when locked, asleep or low on battery"; case .island: "Music, timer, file shelf and stats in the notch"; case .layout: "Move windows from the keyboard"
        case .switcher: "Switch windows with previews"; case .keyboard: "Key repeat, remaps, snippets"; case .mouse: "Wheel direction and side buttons"; case .clipboard: "The last 10 things you copied"; case .ocr: "Copy text out of the screen or an image"
        case .tools: "Keep awake, dark mode, color picker and more"; case .storage: "What takes up space"; case .homebrew: "Update packages"; case .config: "Edit .zshrc, .netrc, agent rules and more"; case .passwords: "Logins behind Touch ID"
        case .apps: "Remove apps together with their data"; case .devclean: "Builds, packages, caches and simulators"; case .ports: "Local servers: open, restart or stop them"; case .modes: "Change sound, fan, display and more at once"; case .capture: "Pictures and videos of the screen"
        default: ""
        }
    }
    /// What it does while no window is open.
    var cost: String {
        switch self {
        case .fans: "Checks the temperature twice a minute"; case .capture: "Waits for its shortcut"
        case .battery: "Checks once a minute"; case .clipboard: "Checks once a second"; case .island: "Waits for music events"; case .bluetooth: "Waits for lock and sleep"; case .sound: "Only while an app has its own volume"
        case .layout, .ocr: "Waits for its shortcut"; case .switcher, .mouse, .keyboard: "Only for keys or buttons it needs"
        default: "Nothing in the background"
        }
    }
    static let groups: [(String, [Page])] = [
        ("System", [.modes, .fans, .battery, .processes]), ("Storage", [.storage, .apps, .devclean]), ("Developer", [.ports, .homebrew, .config]), ("Sound & Devices", [.sound, .bluetooth]), ("Windows & Island", [.island, .layout, .switcher]), ("Keyboard & Mouse", [.keyboard, .mouse, .shortcuts]),
        ("Capture & Tools", [.capture, .clipboard, .ocr, .passwords, .tools]), ("DevTools", [.features, .settings]),
    ]
    /// Undoes what the part changed and removes what it stored. Saved passwords and config backups stay.
    @MainActor func cleanUp() {
        switch self {
        case .fans: Task { await FanController.shared.disable() }
        case .battery: EnergyTracker.shared.erase()
        case .clipboard: ClipboardStore.shared.erase()
        case .sound: Sound.shared.reset()
        case .keyboard: KeyboardSettings.shared.clearRemaps()
        case .passwords: Passwords.shared.lock()
        case .tools: Tools.shared.stopAwake()
        case .modes: Modes.shared.turnOff()
        case .capture: Capture.shared.stop()
        case .island: Task { Builds.shared.check(); if Builds.shared.installed { await Builds.shared.set(false) } }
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
                case .clipboard: ClipboardPage(); case .ocr: OCRPage(); case .tools: ToolsPage(); case .storage: StoragePage(page: $page); case .apps: StoragePage(page: $page, apps: true).id(Page.apps); case .devclean: DevCleanupPage(); case .ports: PortsPage(); case .modes: ModesPage(); case .capture: CapturePage(); case .homebrew: BrewView(); case .config: ConfigPage(); case .passwords: PasswordsPage()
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
    @State private var modes = Modes.shared
    @State private var ports = LocalPorts.shared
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
            if features.has(.modes) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: min(5, max(1, modes.list.count))), spacing: 6) {
                    ForEach(modes.list) { m in
                        let on = modes.active == m.id
                        Button { modes.toggle(m) } label: { VStack(spacing: 4) { Image(systemName: m.icon).font(.system(size: 14)).frame(height: 17); Text(m.name).font(.caption2).lineLimit(1).minimumScaleFactor(0.8) }.frame(maxWidth: .infinity).frame(height: 44).padding(.horizontal, 2).foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)).background(on ? AnyShapeStyle(Color(light: 0x1B64BE, dark: 0x1B64BE)) : AnyShapeStyle(.quinary), in: .rect(cornerRadius: 11)).contentShape(.rect) }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            if features.has(.ports), !ports.mine.isEmpty {
                VStack(spacing: 2) { ForEach(ports.mine.prefix(4)) { ServerRow(server: $0, compact: true) }; if ports.mine.count > 4 { Button("\(ports.mine.count - 4) more…") { open(.ports) }.buttonStyle(.borderless).font(.callout) } }.padding(.horizontal, 10).padding(.vertical, 5).background(.quinary, in: .rect(cornerRadius: 11))
            }
            if features.has(.fans), let f = s.fans.first {
                HStack(spacing: 10) {
                    Image(systemName: "fan").foregroundStyle(.secondary); Text(f.rpm < 1 ? "Off" : "\(Int(f.rpm)) rpm").monospacedDigit(); Spacer()
                    if fan.helper == .ready { Picker("Fan", selection: $fan.choice) { ForEach(FanController.Choice.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize() } else { Button("Control…") { open(.fans) }.controlSize(.small) }
                }.padding(10).background(.quinary, in: .rect(cornerRadius: 11))
            }
            if features.has(.tools) || features.has(.ocr) || features.has(.capture) { ToolGrid(minimum: 140) }
            if !clips.history.items.isEmpty {
                VStack(spacing: 0) {
                    ForEach(clips.history.items.prefix(3)) { c in
                        Button { clips.write(c.content); HUD.show("Copied", "checkmark") } label: { HStack { ClipPreview(clip: c).lineLimit(1); Spacer(); Image(systemName: "doc.on.doc").foregroundStyle(.tertiary) }.font(.callout).padding(.horizontal, 10).frame(height: 30).contentShape(.rect) }.buttonStyle(.plain)
                    }
                }.background(.quinary, in: .rect(cornerRadius: 11))
            }
            HStack { Button("Open DevTools") { open(.overview) }; Spacer(); Button("Settings", systemImage: "gearshape") { open(.settings) }.labelStyle(.iconOnly); Button("Quit", systemImage: "power") { NSApp.terminate(nil) }.labelStyle(.iconOnly) }.buttonStyle(.borderless)
        }.padding(14).frame(width: 330).onAppear { s.begin(); fan.refresh() }.onDisappear { s.end() }.task { if features.has(.ports) { await ports.load() } }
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

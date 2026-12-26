import DevToolsCore
import SwiftUI

struct OverviewPage: View {
    @Binding var page: Page
    @State private var s = Sampler.shared
    private let cols = [GridItem(.adaptive(minimum: 170), spacing: 12)]
    var body: some View {
        ScrollView {
            LazyVGrid(columns: cols, spacing: 12) {
                tile("CPU", "cpu", Fmt.pct(s.cpu), .processes) { CoreBars(cores: s.cores) }
                tile("Temperature", "thermometer.medium", s.cpuTemp.map { "\(Int($0))°C" } ?? "–", .fans) { Sparkline(values: s.tempHistory, top: 110) }
                tile("Fan", "fan", s.fans.first.map { $0.rpm < 1 ? "Off" : "\(Fmt.num($0.rpm)) rpm" } ?? "None", .fans) {
                    if let f = s.fans.first { Spacer(); Meter(value: f.max > 0 ? f.rpm / f.max : 0) }
                }
                tile("Memory", "memorychip", Fmt.bytes(s.memUsed), .processes) { Spacer(); Meter(value: Double(s.memUsed) / Double(s.memTotal)) }
                tile("Battery", s.battery.charging ? "battery.100percent.bolt" : "battery.75percent", "\(s.battery.percent)%", .battery) { Spacer(); Meter(value: Double(s.battery.percent) / 100) }
                tile("GPU", "square.stack.3d.up", Fmt.pct(s.gpu), .processes) { Sparkline(values: s.gpuHistory, top: 100) }
                tile("Network", "arrow.up.arrow.down", Fmt.rate(s.netIn), .processes) {
                    Text("Up \(Fmt.rate(s.netOut))").font(.caption).foregroundStyle(.secondary); Sparkline(values: s.netHistory)
                }
                tile("Disk", "internaldrive", Fmt.rate(s.diskRead), .storage) { Text("Write \(Fmt.rate(s.diskWrite))").font(.caption).foregroundStyle(.secondary); Spacer() }
            }.padding(20)
        }
        .onAppear { s.begin() }.onDisappear { s.end() }
    }
    private func tile<C: View>(_ title: String, _ icon: String, _ value: String, _ go: Page, @ViewBuilder _ chart: () -> C) -> some View {
        let c = chart()
        return Button { page = go } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: icon).font(.callout).foregroundStyle(.secondary)
                Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).contentTransition(.numericText())
                VStack(alignment: .leading, spacing: 4) { c }.frame(height: 40)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect).card()
        }.buttonStyle(.plain)
    }
}

struct CoreBars: View {
    let cores: [Double]
    var body: some View {
        GeometryReader { g in
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(cores.enumerated()), id: \.offset) { i, v in
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                        RoundedRectangle(cornerRadius: 3).fill(Color.data).frame(height: max(3, g.size.height * v / 100))
                    }.help("Core \(i + 1): \(Fmt.pct(v))")
                }
            }
        }
    }
}

struct FansPage: View {
    @State private var features = Features.shared
    @State private var guardian = HeatGuard.shared
    @State private var pending: Task<Void, Never>?
    @State private var s = Sampler.shared
    @State private var fan = FanController.shared
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    temp("CPU", s.cpuTemp); temp("GPU", s.gpuTemp); temp("Hottest", s.hottest); temp("SSD", s.ssdTemp); temp("Battery", s.batteryTemp)
                }
                ForEach(s.fans) { f in
                    Card(title: s.fans.count > 1 ? "Fan \(f.id + 1)" : "Fan speed") {
                        HStack(alignment: .firstTextBaseline) {
                            Text(f.rpm < 1 ? "Off" : "\(Int(f.rpm))").font(.system(size: 34, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
                            if f.rpm >= 1 { Text("rpm").foregroundStyle(.secondary) }; Spacer()
                            Text("\(Int(f.min)) to \(Int(f.max)) rpm").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Meter(value: f.max > 0 ? f.rpm / f.max : 0, height: 8)
                    }
                }
                if s.fans.isEmpty { Card { Notice(text: "This Mac has no fan.", icon: "fan.slash") } } else { control }
                Card(title: "Heat warning") { heat }
            }.padding(20)
        }
        .onAppear { s.begin(); fan.refresh() }.onDisappear { s.end() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in fan.refresh() }
    }
    private func temp(_ t: String, _ v: Double?) -> some View {
        Card(padding: 12) {
            Text(t).font(.callout).foregroundStyle(.secondary)
            Text(v.map { "\(Int($0.rounded()))°" } ?? "–").font(.title2.weight(.semibold)).monospacedDigit()
        }
    }
    private var automatic: some View {
        let now = s.fans.first.map { f in f.rpm < 1 ? "The fan is off" : "It runs at \(Fmt.num(f.rpm)) rpm" } ?? ""
        return Notice(text: "macOS decides from all its sensors and has no fixed starting temperature. \(now)\(s.cpuTemp.map { " with the CPU at \(Int($0))°" } ?? ""). To choose the temperature yourself, use Auto cool.")
    }
    /// A slider sends its last value once, not every step.
    private func later() { pending?.cancel(); pending = Task { try? await Task.sleep(for: .seconds(0.5)); if !Task.isCancelled { fan.commit() } } }
    @ViewBuilder private var heat: some View {
        FeatureToggle(feature: .heatGuard, icon: "thermometer.high", note: "Shows which app causes it. Nothing is stopped")
        if features[.heatGuard] { SliderRow(title: "Warn above", range: 65...100, step: 1, label: "\(Int(guardian.limit))°", value: $guardian.limit) }
    }
    @ViewBuilder private var control: some View {
        Card(title: "Control") {
            if fan.helper != .ready { automatic }
            switch fan.helper {
            case .off:
                HStack { Notice(text: "Changing fan speed needs a small helper that runs as administrator. It only runs while you control the fan.", icon: "lock.shield"); Spacer(); Button("Enable…") { fan.enable() }.buttonStyle(.borderedProminent) }
            case .waiting:
                HStack { Notice(text: "Allow DevTools under Login Items & Extensions, then come back here.", icon: "hand.raised"); Spacer(); Button("Open Settings") { fan.enable() } }
            case .ready:
                HStack {
                    Picker("Mode", selection: $fan.choice) { ForEach(FanController.Choice.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    if fan.working { ProgressView().controlSize(.small) }
                    Spacer()
                    Menu { Button("Remove helper") { Task { await fan.disable() } } } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize()
                }
                switch fan.choice {
                case .auto: automatic
                case .cool:
                    SliderRow(title: "Start when the CPU is above", range: 55...95, step: 1, label: "\(Int(fan.above))°", value: $fan.above).onChange(of: fan.above) { later() }
                    SliderRow(title: "Fan speed then", range: 30...100, step: 5, label: Fmt.pct(fan.power), value: $fan.power).onChange(of: fan.power) { later() }
                    Notice(text: "Below that, macOS decides and the fan may be off. If it still gets hotter, the fan goes up to full speed. It ends at \(Int(fan.above - CoolGate.drop))°, after a minute at least.")
                    HStack { Spacer(); Button("Reset") { fan.above = 75; fan.power = 80 }.controlSize(.small) }
                case .manual:
                    HStack {
                        Slider(value: $fan.percent, in: 0...100) { if !$0 { fan.commit() } }
                        Text(Fmt.pct(fan.percent)).monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    Notice(text: "0% is the fan's lowest speed. At \(Int(FanPolicy.emergency))°C it always goes to full speed.")
                case .curve:
                    CurveEditor(points: $fan.curve, now: s.cpuTemp) { fan.commit() }.frame(height: 200)
                    HStack { Notice(text: "Drag the points. The curve follows the average CPU temperature."); Spacer(); Button("Reset") { fan.curve = FanPolicy.defaultCurve; fan.commit() }.controlSize(.small) }
                }
            }
            if let e = fan.error { Label(e, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
        }
    }
}

struct CurveEditor: View {
    @Binding var points: [FanPoint]
    let now: Double?, done: () -> Void
    private let lo = 40.0, hi = 100.0
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 34, h = g.size.height - 20
            let at = { (t: Double, p: Double) in CGPoint(x: 34 + (t - lo) / (hi - lo) * w, y: h - p / 100 * h) }
            ZStack(alignment: .topLeading) {
                ForEach([0, 50, 100], id: \.self) { p in
                    Path { $0.move(to: at(lo, Double(p))); $0.addLine(to: at(hi, Double(p))) }.stroke(.quaternary, lineWidth: 1)
                    Text("\(p)%").font(.caption).foregroundStyle(.secondary).position(x: 14, y: at(lo, Double(p)).y)
                }
                ForEach([40, 60, 80, 100], id: \.self) { t in Text("\(t)°").font(.caption).foregroundStyle(.secondary).position(x: min(at(Double(t), 0).x, g.size.width - 12), y: h + 12) }
                if let now, now > lo, now < hi { Path { $0.move(to: at(now, 0)); $0.addLine(to: at(now, 100)) }.stroke(.secondary, style: .init(lineWidth: 1, dash: [3])) }
                Path { p in p.move(to: at(lo, points.first?.percent ?? 0)); points.forEach { p.addLine(to: at($0.temp, $0.percent)) }; p.addLine(to: at(hi, points.last?.percent ?? 0)) }.stroke(Color.data, lineWidth: 2)
                ForEach(points.indices, id: \.self) { i in
                    Circle().fill(Color.data).frame(width: 14, height: 14).padding(8).contentShape(.circle).position(at(points[i].temp, points[i].percent))
                        .help("\(Int(points[i].temp))°C, \(Int(points[i].percent))%")
                        .gesture(DragGesture(coordinateSpace: .named("curve")).onChanged { d in
                            let left = i > 0 ? points[i - 1] : FanPoint(lo - 1, 0), right = i < points.count - 1 ? points[i + 1] : FanPoint(hi + 1, 100)
                            // Points keep their order and never slope down, so hotter never means slower.
                            points[i] = FanPoint(min(right.temp - 1, max(left.temp + 1, lo + (d.location.x - 34) / w * (hi - lo))).rounded(), min(right.percent, max(left.percent, (h - d.location.y) / h * 100)).rounded())
                        }.onEnded { _ in done() })
                }
            }.coordinateSpace(.named("curve"))
        }
    }
}

struct BatteryPage: View {
    @State private var s = Sampler.shared
    @State private var tracker = EnergyTracker.shared
    @State private var features = Features.shared
    @State private var hours = 24
    @State private var batteryOnly = false
    @State private var services = false
    @State private var bat = BatteryGuard.shared
    var body: some View {
        let b = s.battery, list = tracker.ledger.shares(hours: hours, batteryOnly: batteryOnly)
        ScrollView {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    stat("Charge", "\(b.percent)%"); stat(b.charging ? "Full in" : "Time left", b.minutes.map { "\($0 / 60)h \($0 % 60)m" } ?? "–")
                    stat("Health", b.health.map(Fmt.pct) ?? "–"); stat("Cycles", b.cycles.map(String.init) ?? "–"); stat("System power", s.watts.map { Fmt.num($0, 1) + " W" } ?? "–")
                }
                Card {
                    HStack {
                        Text("Use by app").font(.headline); Spacer()
                        Toggle("On battery only", isOn: $batteryOnly).toggleStyle(.checkbox)
                        Picker("Period", selection: $hours) { Text("This hour").tag(1); Text("8 hours").tag(8); Text("24 hours").tag(24) }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    if !features[.energy] { Notice(text: "Tracking is off."); Button("Turn on") { features[.energy] = true } }
                    else if list.isEmpty { Notice(text: "Collecting data. The first numbers show up after about a minute.", icon: "hourglass") }
                    if !list.isEmpty {
                        let joules = list.reduce(0) { $0 + $1.joules }
                        if let c = capacity { Text("Together about \(charge(joules, c)) of a full battery").foregroundStyle(.secondary) }
                        HStack(spacing: 10) { Spacer(); Text("Share").frame(width: 50, alignment: .trailing); Text("Battery").frame(width: 70, alignment: .trailing) }.font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(list.prefix(12)) { e in
                        energyRow(e, scale: 100)
                        if e.key == EnergyScope.macOS, services {
                            ForEach(tracker.ledger.shares(hours: hours, batteryOnly: batteryOnly, system: true).prefix(12)) { energyRow($0, scale: 100).padding(.leading, 26) }
                        }
                    }
                    if !list.isEmpty { Notice(text: "Battery is estimated from processor energy. The display, GPU and protected system processes are not included.") }
                }
                Card {
                    FeatureToggle(feature: .batteryGuard, icon: "exclamationmark.triangle", note: "Only on battery. After 3 minutes above the limit you get a countdown")
                    ForEach(bat.held, id: \.app) { h in Row("\(EnergyTracker.name(h.app)) is \(h.quit ? "closed" : "paused") until you charge") { Button(h.quit ? "Allow" : "Resume") { bat.resume(h.app) }.controlSize(.small) } }
                    Group {
                        SliderRow(title: "Limit for one app", range: 1...20, step: 1, label: "\(Int(bat.options.limit))% / hour", value: $bat.options.limit)
                        SliderRow(title: "Countdown", range: 15...180, step: 15, label: "\(Int(bat.options.seconds)) s", value: $bat.options.seconds)
                        Row("When the time is up", note: bat.options.quit ? "Asks the app to quit, and forces it after 20 seconds. Unsaved work can be lost" : "The app freezes where it is and uses no processor time") {
                            Picker("When the time is up", selection: $bat.options.quit) { Text("Pause the app").tag(false); Text("Force it to quit").tag(true) }.labelsHidden().fixedSize()
                        }
                        ForEach(bat.options.always, id: \.self) { a in Row(EnergyTracker.name(a), note: "Always allowed") { Button("Remove") { bat.options.always.removeAll { $0 == a } }.controlSize(.small) } }
                    }.disabled(!features[.batteryGuard])
                }
            }.padding(20)
        }
        .onAppear { s.begin() }.onDisappear { s.end() }
    }
    /// A full battery in joules.
    private var capacity: Double? { s.battery.capacityWh.map { $0 * 3600 } }
    private func charge(_ j: Double, _ c: Double) -> String { let p = j / c * 100; return p < 0.01 ? "<\(Fmt.num(0.01, 2))%" : Fmt.num(p, 2) + "%" }
    private func energyRow(_ e: EnergyShare, scale: Double) -> some View {
        let mac = e.key == EnergyScope.macOS
        return HStack(spacing: 10) {
            Image(nsImage: mac ? Icons.of("/System/Library/CoreServices/Finder.app") : Icons.of(e.key)).resizable().frame(width: 22, height: 22)
            HStack(spacing: 4) {
                Text(mac ? "macOS services" : EnergyTracker.name(e.key)).lineLimit(1)
                if mac { Button { services.toggle() } label: { Image(systemName: "chevron.right").font(.caption).rotationEffect(.degrees(services ? 90 : 0)).frame(width: 18, height: 18).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Show services") }
            }.frame(width: 170, alignment: .leading)
            Meter(value: e.percent / scale, height: 8)
            Text(e.percent < 1 ? "<1%" : Fmt.pct(e.percent)).foregroundStyle(.secondary).monospacedDigit().frame(width: 50, alignment: .trailing)
            Text(capacity.map { charge(e.joules, $0) } ?? "–").fontWeight(.medium).monospacedDigit().frame(width: 70, alignment: .trailing)
        }.help("\(e.key): \(Fmt.num(e.joules)) J")
    }
    private func stat(_ t: String, _ v: String) -> some View {
        Card(padding: 12) { Text(t).font(.callout).foregroundStyle(.secondary).lineLimit(1); Text(v).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7) }
    }
}

struct ProcessesPage: View {
    @State private var store = ProcessStore()
    @State private var search = ""
    @State private var selection: Int32?
    @State private var ending: (pid: Int32, name: String)?
    @State private var order = [KeyPathComparator(\ProcRow.cpu, order: .reverse)]
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Spacer()
                if let m = store.message { Text(m).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Button("End…") { ending = target }.disabled(target == nil)
            }.padding(12)
            Table(store.rows.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }.sorted(using: order), selection: $selection, sortOrder: $order) {
                TableColumn("Name", value: \.name) { r in HStack(spacing: 8) { Image(nsImage: Icons.of(r.app.isEmpty ? r.path : r.app)).resizable().frame(width: 16, height: 16); Text(r.name) } }
                TableColumn("CPU", value: \.cpu) { Text(Fmt.num($0.cpu, 1) + "%").monospacedDigit() }.width(70)
                TableColumn("Memory", value: \.memory) { Text(Fmt.bytes($0.memory)).monospacedDigit() }.width(90)
                TableColumn("Power", value: \.milliwatts) { Text(Fmt.num($0.milliwatts) + " mW").monospacedDigit() }.width(80)
                TableColumn("PID", value: \.pid) { Text(String($0.pid)).monospacedDigit().foregroundStyle(.secondary) }.width(60)
            }
        }
        .onAppear { store.start() }.onDisappear { store.stop() }
        .confirmationDialog("End \(ending?.name ?? "")?", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), presenting: ending) { e in
            Button("Quit") { store.end(e.pid, name: e.name, force: false) }; Button("Force Quit", role: .destructive) { store.end(e.pid, name: e.name, force: true) }
        } message: { _ in Text("Unsaved changes may be lost.") }
    }
    private var target: (pid: Int32, name: String)? { store.rows.first { $0.pid == selection }.map { ($0.pid, $0.name) } }
}

struct PortsPage: View {
    @State private var p = LocalPorts.shared
    @State private var others = false
    var body: some View {
        SettingsScroll {
            Card {
                HStack { Text("Your servers").font(.headline); Spacer(); if let m = p.message { Text(m).font(.callout).foregroundStyle(.secondary).lineLimit(1) }; Button("Refresh", systemImage: "arrow.clockwise") { Task { p.message = nil; await p.load() } }.labelStyle(.iconOnly).buttonStyle(.borderless) }
                if p.mine.isEmpty { Notice(text: p.loaded ? "No local server is running. Start one, for example with npm run dev, and it shows up here." : "Looking…", icon: "network") }
                ForEach(p.mine) { ServerRow(server: $0, compact: false) }
            }
            let l = p.servers.filter { !$0.mine }
            if !l.isEmpty {
                Card {
                    Button { others.toggle() } label: { HStack { Image(systemName: "chevron.right").rotationEffect(.degrees(others ? 90 : 0)).font(.caption.weight(.semibold)); Text("Used by apps and macOS").font(.headline); Text("\(l.count)").foregroundStyle(.secondary); Spacer() }.contentShape(.rect) }.buttonStyle(.plain)
                    if others { ForEach(l) { s in HStack { Text(verbatim: "\(s.port)").font(.body.monospaced()).frame(width: 60, alignment: .leading); Text(s.program).lineLimit(1); Spacer(); Text(s.open ? "All networks" : "This Mac only").font(.caption).foregroundStyle(.secondary) } } }
                }
            }
        }.task { while !Task.isCancelled { if !Sampler.shared.hidden { await p.load() }; try? await Task.sleep(for: .seconds(6), tolerance: .seconds(2)) } }
    }
}
/// One local server with everything that can be done to it, on the page and in the menu bar panel.
struct ServerRow: View {
    let server: LocalServer, compact: Bool
    @State private var p = LocalPorts.shared
    var body: some View {
        let s = server, busy = p.busy.contains(s.id)
        HStack(spacing: 10) {
            Text(verbatim: "\(s.port)").font(.body.monospaced().weight(.semibold)).frame(width: compact ? 46 : 60, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.project).lineLimit(1)
                if !compact { Text("\(s.command)\(s.since.map { ", since \($0.formatted(.relative(presentation: .named)))" } ?? "")").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(s.folder) }
                if !compact, s.open { Text("Others on your network can reach it").font(.caption).foregroundStyle(.orange) }
            }
            Spacer(minLength: 4)
            if busy { ProgressView().controlSize(.small) } else {
                Button("Open in browser", systemImage: "safari") { NSWorkspace.shared.open(s.url) }.help("Open in browser")
                Button("Restart", systemImage: "arrow.clockwise") { Task { await p.restart(s) } }.disabled(!p.canRestart(s)).help(p.canRestart(s) ? "Restart. Its output goes to a log file" : "This program hides how it was started, so DevTools cannot repeat it")
                if p.stubborn.contains(s.id) { Button("Force stop", systemImage: "xmark.octagon.fill") { Task { await p.stop(s, force: true) } }.foregroundStyle(.red).help("Force stop") }
                else { Button("Stop", systemImage: "stop.fill") { Task { await p.stop(s) } }.help("Stop") }
                if !compact {
                    Menu {
                        Button("Copy address") { ClipboardStore.shared.write(.text(s.url.absoluteString)); HUD.show("Copied", "checkmark") }
                        Button("Show folder") { NSWorkspace.shared.open(URL(filePath: s.folder)) }
                        if FileManager.default.fileExists(atPath: LocalPorts.log(s).path) { Button("Open log") { NSWorkspace.shared.open(LocalPorts.log(s)) } }
                        Button("Force stop", role: .destructive) { Task { await p.stop(s, force: true) } }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
        }.labelStyle(.iconOnly).buttonStyle(.borderless).frame(minHeight: compact ? 30 : 38)
    }
}

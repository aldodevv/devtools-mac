import SwiftUI
import UniformTypeIdentifiers

struct ModesPage: View {
    @State private var m = Modes.shared
    @State private var open: String?
    var body: some View {
        SettingsScroll {
            Card {
                SwitchRow("Show modes in the menu bar", note: "Click the icon there to switch. They are also in the DevTools panel", on: $m.inMenuBar)
                Notice(text: "Turning a mode off puts everything it changed back to how it was.")
            }
            ForEach($m.list) { $x in
                Card {
                    HStack(spacing: 12) {
                        Image(systemName: x.icon).font(.title2).frame(width: 34).foregroundStyle(m.active == x.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        VStack(alignment: .leading, spacing: 1) { Text(x.name).font(.headline); Text(summary(x)).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        Spacer()
                        Button(open == x.id ? "Done" : "Edit") { withAnimation(.smooth(duration: 0.2)) { open = open == x.id ? nil : x.id } }.buttonStyle(.borderless)
                        Toggle(x.name, isOn: Binding(get: { m.active == x.id }, set: { _ in m.toggle(x) })).labelsHidden().toggleStyle(.switch)
                    }
                    if open == x.id { Divider(); editor($x) }
                }
            }
            HStack { Button("Add mode", systemImage: "plus") { let n = Mode(name: "New mode", icon: "bolt"); m.list.append(n); open = n.id }; Spacer() }
        }
    }
    private func summary(_ x: Mode) -> String {
        var l: [String] = []
        if let v = x.volume { l.append("volume \(Fmt.pct(v * 100))") }; if let v = x.brightness { l.append("brightness \(Fmt.pct(v * 100))") }; if let v = x.mic { l.append(v ? "microphone on" : "microphone muted") }
        if let v = x.bluetooth { l.append("Bluetooth \(v ? "on" : "off")") }; if let v = x.awake { l.append(v ? "stays awake" : "normal sleep") }; if let v = x.dark { l.append(v ? "dark" : "light") }; if let v = x.fan { l.append("fan: \(v)") }
        if !x.apps.isEmpty { l.append("opens \(x.apps.map(EnergyTracker.name).joined(separator: ", "))") }
        let s = l.joined(separator: ", "); return s.isEmpty ? "Changes nothing yet" : s.prefix(1).uppercased() + s.dropFirst()
    }
    @ViewBuilder private func editor(_ x: Binding<Mode>) -> some View {
        Row("Name") { TextField("Name", text: x.name).textFieldStyle(.roundedBorder).frame(width: 200) }
        Row("Icon") { Picker("Icon", selection: x.icon) { ForEach(Mode.icons, id: \.self) { Image(systemName: $0).tag($0) } }.labelsHidden().fixedSize() }
        level("Volume", x.volume); level("Display brightness", x.brightness)
        choice("Microphone", x.mic, "On", "Muted"); choice("Bluetooth", x.bluetooth, "On", "Off"); choice("Keep awake", x.awake, "On", "Off"); choice("Appearance", x.dark, "Dark", "Light")
        Row("Fan") { Picker("Fan", selection: x.fan) { Text("Leave as it is").tag(String?.none); ForEach(FanController.Choice.allCases) { Text($0.rawValue).tag(Optional($0.rawValue)) } }.labelsHidden().fixedSize() }
        Row("Open apps") {
            ForEach(x.wrappedValue.apps, id: \.self) { a in Button { x.wrappedValue.apps.removeAll { $0 == a } } label: { Image(nsImage: Icons.of(a)).resizable().frame(width: 22, height: 22) }.buttonStyle(.plain).help("Remove \(EnergyTracker.name(a))") }
            Button("Add…") { let p = NSOpenPanel(); p.allowedContentTypes = [.application]; p.directoryURL = URL(filePath: "/Applications"); if p.runModal() == .OK, let u = p.url, !x.wrappedValue.apps.contains(u.path) { x.wrappedValue.apps.append(u.path) } }.controlSize(.small)
        }
        HStack { Spacer(); Button("Delete mode", role: .destructive) { m.delete(x.wrappedValue) }.controlSize(.small) }
    }
    private func choice(_ t: String, _ v: Binding<Bool?>, _ yes: String, _ no: String) -> some View {
        Row(t) { Picker(t, selection: v) { Text("Leave as it is").tag(Bool?.none); Text(yes).tag(Optional(true)); Text(no).tag(Optional(false)) }.labelsHidden().fixedSize() }
    }
    private func level(_ t: String, _ v: Binding<Double?>) -> some View {
        Row(t) {
            if let n = v.wrappedValue { Slider(value: Binding(get: { n }, set: { v.wrappedValue = $0 }), in: 0...1) { Text(t) }.labelsHidden().frame(width: 150); Text(Fmt.pct(n * 100)).monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing) }
            Toggle("Change \(t)", isOn: Binding(get: { v.wrappedValue != nil }, set: { v.wrappedValue = $0 ? 0.5 : nil })).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct CapturePage: View {
    @State private var c = Capture.shared
    var body: some View {
        SettingsScroll {
            Card(title: "Screenshot") {
                HStack(spacing: 10) { Button("Part of the screen", systemImage: "crop") { c.shoot(.area) }.buttonStyle(.borderedProminent); Button("A window", systemImage: "macwindow") { c.shoot(.window) }; Button("Whole screen", systemImage: "display") { c.shoot(.screen) }; Spacer() }
                SwitchRow("Copy to the clipboard", on: $c.options.copy); SwitchRow("Save as a file", on: $c.options.save); SwitchRow("Shadow around windows", on: $c.options.shadow)
            }
            Card(title: "Screen recording") {
                HStack(spacing: 10) {
                    if c.recording { Button("Stop recording", systemImage: "stop.fill") { c.stop() }.buttonStyle(.borderedProminent).tint(.red); if let s = c.started { Text(s, style: .timer).monospacedDigit() } }
                    else { Button("Record the screen", systemImage: "record.circle") { c.toggleRecording() }.buttonStyle(.borderedProminent); Button("Record a part", systemImage: "crop") { c.toggleRecording(area: true) } }
                    Spacer()
                }
                Group { SwitchRow("Record the microphone", on: $c.options.mic); SwitchRow("Record the sound of the Mac", on: $c.options.system); SwitchRow("Show mouse clicks", on: $c.options.clicks) }.disabled(c.recording)
                Notice(text: "Stop with the red button in the menu bar or the shortcut. Records the main display.")
            }
            Card(title: "Files") {
                Row("Save to", note: c.options.folder.replacingOccurrences(of: URL.homeDirectory.path, with: "~")) { Button("Open") { NSWorkspace.shared.open(URL(filePath: c.options.folder)) }.disabled(!FileManager.default.fileExists(atPath: c.options.folder)); Button("Change…") { c.chooseFolder() } }
                ForEach(c.files, id: \.self) { f in
                    HStack(spacing: 10) {
                        if f.pathExtension == "png" { Thumb(url: f) } else { Image(systemName: "film").frame(width: 44, height: 30) }
                        Text(f.deletingPathExtension().lastPathComponent).lineLimit(1); Spacer()
                        Button("Open") { NSWorkspace.shared.open(f) }; Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                    }.buttonStyle(.borderless).onDrag { NSItemProvider(contentsOf: f) ?? NSItemProvider() }
                }
            }
            Card(title: "Shortcuts") { ForEach(HotKeys.all.filter { $0.page == .capture }) { a in ShortcutRow(action: a) { Image(systemName: "camera").foregroundStyle(.secondary) } } }
        }.onAppear { c.refresh() }
    }
}

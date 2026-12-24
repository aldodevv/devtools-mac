import SwiftUI

/// A label on the left and its control on the right, used on every settings page.
struct Row<C: View>: View {
    let title: String; var note: String?
    @ViewBuilder var control: C
    init(_ title: String, note: String? = nil, @ViewBuilder control: () -> C) { self.title = title; self.note = note; self.control = control() }
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) { Text(title); if let note { Text(note).font(.caption).foregroundStyle(.secondary) } }
            Spacer(minLength: 8); control
        }.frame(minHeight: 24)
    }
}
struct SwitchRow: View {
    let title: String; var note: String?; @Binding var on: Bool
    init(_ title: String, note: String? = nil, on: Binding<Bool>) { self.title = title; self.note = note; _on = on }
    var body: some View { Row(title, note: note) { Toggle(title, isOn: $on).labelsHidden().toggleStyle(.switch).controlSize(.small) } }
}
struct ChoiceRow<T: Hashable>: View {
    let title: String, options: [(T, String)]; @Binding var value: T
    init(_ title: String, _ options: [(T, String)], _ value: Binding<T>) { self.title = title; self.options = options; _value = value }
    var body: some View { Row(title) { Picker(title, selection: $value) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }.labelsHidden().fixedSize() } }
}
struct SliderRow: View {
    let title: String, range: ClosedRange<Double>, step: Double, label: String; @Binding var value: Double
    var body: some View { Row(title) { Slider(value: $value, in: range, step: step) { Text(title) }.labelsHidden().frame(width: 190); Text(label).monospacedDigit().foregroundStyle(.secondary).frame(width: 72, alignment: .trailing) } }
}
struct SettingsScroll<C: View>: View {
    @ViewBuilder var content: C
    var body: some View { ScrollView { VStack(spacing: 12) { content }.padding(20) } }
}

struct SoundPage: View {
    @State private var s = Sound.shared
    var body: some View {
        SettingsScroll {
            Card(title: "Devices") {
                device("Output", "speaker.wave.2", s.devices.filter(\.output), s.output, .output)
                if let v = s.outputVolume { slider("Output volume", v) { s.setVolume($0) } }
                device("Microphone", "mic", s.devices.filter(\.input), s.input, .input)
                if let v = s.inputVolume { slider("Microphone level", v) { s.setInput($0) } }
                device("System sounds", "bell", s.devices.filter(\.output), s.alerts, .alerts)
                SwitchRow("Lower the volume when headphones disconnect", note: "To 25%, so the speakers never surprise you", on: $s.lowerOnUnplug)
            }
            Card(title: "Apps") {
                if s.denied { HStack { Notice(text: "DevTools needs permission to record system audio. It only passes the sound on and stores nothing.", icon: "lock"); Spacer(); Button("Open Settings") { Access.openSettings("Privacy_AudioCapture") } } }
                if s.apps.isEmpty { Notice(text: "Apps show up here once they use sound.", icon: "speaker") }
                ForEach(s.apps) { a in MixRow(app: a) }
                Notice(text: "Apps at 100% on the default device are left alone and cost nothing.")
            }
        }.onAppear { s.show(true) }.onDisappear { s.show(false) }
    }
    private func device(_ t: String, _ i: String, _ l: [AudioDevice], _ now: UInt32, _ r: Sound.Role) -> some View {
        HStack { Image(systemName: i).frame(width: 20).foregroundStyle(.secondary); Text(t); Spacer()
            Picker(t, selection: Binding(get: { now }, set: { s.choose($0, for: r) })) { ForEach(l) { Text($0.name).tag($0.id) }; if !l.contains(where: { $0.id == now }) { Text("None").tag(now) } }.labelsHidden().fixedSize() }
    }
    private func slider(_ t: String, _ v: Double, _ set: @escaping (Double) -> Void) -> some View {
        HStack { Slider(value: Binding(get: { v }, set: set), in: 0...1) { Text(t) }.labelsHidden(); Text(Fmt.pct(v * 100)).monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing) }.padding(.leading, 28)
    }
}
private struct MixRow: View {
    let app: Sound.App
    @State private var s = Sound.shared
    var body: some View {
        let m = s.mix(app.path)
        func edit(_ f: (inout Sound.Mix) -> Void) { var n = m; f(&n); s.setMix(app.path, n) }
        return HStack(spacing: 10) {
            Image(nsImage: Icons.of(app.path)).resizable().frame(width: 26, height: 26).overlay(alignment: .bottomTrailing) { if app.playing { Circle().fill(.green).frame(width: 8, height: 8).accessibilityLabel("Playing") } }
            Text(app.name).lineLimit(1).frame(width: 130, alignment: .leading)
            Slider(value: Binding(get: { m.volume }, set: { v in edit { $0.volume = abs(v - 1) < 0.03 ? 1 : v; $0.muted = false } }), in: 0...2) { Text("\(app.name) volume") }.labelsHidden().opacity(m.muted ? 0.4 : 1)
            Text(Fmt.pct(m.volume * 100)).monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
            Button(m.muted ? "Unmute" : "Mute", systemImage: m.muted ? "speaker.slash.fill" : "speaker.wave.2") { edit { $0.muted.toggle() } }.labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 24)
            Picker("Output for \(app.name)", selection: Binding(get: { m.device }, set: { d in edit { $0.device = d } })) { Text("Default").tag(String?.none); ForEach(s.devices.filter(\.output)) { Text($0.name).tag(Optional($0.uid)) } }.labelsHidden().frame(width: 130)
        }
    }
}

struct BluetoothPage: View {
    @State private var b = Bluetooth.shared
    @State private var f = Features.shared
    var body: some View {
        SettingsScroll {
            Card {
                Row("Bluetooth") { Toggle("Bluetooth", isOn: Binding(get: { b.on }, set: { _ in b.toggle() })).labelsHidden().toggleStyle(.switch) }
                if !Bluetooth.usable { Notice(text: "Only works in the built app.", icon: "exclamationmark.triangle") }
                ForEach(b.devices) { d in
                    HStack { Image(systemName: d.input ? "keyboard" : "headphones").frame(width: 20).foregroundStyle(.secondary); Text(d.name).lineLimit(1); if d.connected { Text("Connected").font(.caption).foregroundStyle(.green) }; Spacer(); Button(d.connected ? "Disconnect" : "Connect") { b.connect(d.id, !d.connected) }.controlSize(.small) }
                }
            }
            Card {
                FeatureToggle(feature: .bluetooth, icon: "moon.zzz", note: "And back on when you return")
                Group {
                    SwitchRow("When the screen locks", on: $b.options.lock); SwitchRow("When the Mac sleeps", on: $b.options.sleep); SwitchRow("When the battery is low", on: $b.options.battery)
                    if b.options.battery { SliderRow(title: "Low means", range: 5...50, step: 5, label: "\(Int(b.options.level))%", value: $b.options.level) }
                    SwitchRow("Stay on while a Bluetooth keyboard or mouse is connected", note: "Otherwise you could not type your password with it", on: $b.options.keepForInput)
                    SwitchRow("Turn it back on afterwards", on: $b.options.restore)
                }.disabled(!f[.bluetooth])
            }
        }.onAppear { b.refresh() }
    }
}

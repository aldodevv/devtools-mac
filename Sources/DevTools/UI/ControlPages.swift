import DevToolsCore
import ServiceManagement
import SwiftUI

struct ClipboardPage: View {
    @State private var c = ClipboardStore.shared
    var body: some View {
        SettingsScroll {
            Card {
                FeatureToggle(feature: .clipboard, icon: "doc.on.clipboard", note: "The last 10 items, in memory only. Pinned items stay until you unpin them")
                FeatureToggle(feature: .cleanLinks, icon: "link", note: "Removes tracking such as utm_source and fbclid")
                HStack(spacing: 10) { Image(systemName: "key").frame(width: 20).foregroundStyle(.secondary); SwitchRow("Keep passwords too", note: "From password managers. Hidden in the list and gone when DevTools quits", on: $c.keepSecrets) }
            }
            if !c.history.pinned.isEmpty { Card { HStack { Text("Pinned").font(.headline); Text("\(c.history.pinned.count)").foregroundStyle(.secondary); Spacer() }; ForEach(c.history.pinned) { ClipLine(clip: $0) } } }
            Card {
                HStack { Text("Recent").font(.headline); Text("\(c.history.recent.count) of 10").foregroundStyle(.secondary).monospacedDigit(); Spacer(); Button("Clear") { c.clear() }.controlSize(.small).disabled(c.history.recent.isEmpty) }
                if c.history.recent.isEmpty { Notice(text: "Copy something, or press \(HotKeys.shared.combo("clipboard")?.label ?? "your shortcut") anywhere to open the picker.") }
                ForEach(c.history.recent) { ClipLine(clip: $0) }
            }
        }
    }
}
private struct ClipLine: View {
    let clip: Clip
    @State private var c = ClipboardStore.shared
    @State private var tools: [TextTidy] = []
    var body: some View {
        HStack(spacing: 10) {
            ClipPreview(clip: clip).lineLimit(2); Spacer(); if let s = clip.source { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            if !tools.isEmpty { Menu { ForEach(tools, id: \.self) { t in Button(t.rawValue) { c.tidy(clip, t) } } } label: { Label("Tidy", systemImage: "wand.and.stars") }.menuStyle(.borderlessButton).fixedSize() }
            Button(clip.pinned ? "Unpin" : "Pin", systemImage: clip.pinned ? "pin.slash" : "pin") { c.pin(clip, !clip.pinned) }.help(clip.pinned ? "Unpin" : "Pin")
            Button("Copy", systemImage: "doc.on.doc") { c.write(clip.content); HUD.show("Copied", "checkmark") }.help("Copy")
            Button("Remove", systemImage: "xmark") { c.remove(clip) }.help("Remove")
        }.labelStyle(.iconOnly).buttonStyle(.borderless).padding(.vertical, 3).task(id: clip.id) { if case .text(let s) = clip.content { tools = TextTidy.options(for: s) } }
    }
}

struct KeyboardPage: View {
    @State private var k = KeyboardSettings.shared
    @State private var snippets = Snippets.shared
    @State private var features = Features.shared
    @AppStorage("debounce.ms") private var ms = 40.0
    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 12) {
                    Card(title: "Typing") {
                        slider("Key repeat", Binding(get: { 16 - k.repeatRate }, set: { k.repeatRate = 16 - $0 }), 1...15, "Slow", "Fast")
                        slider("Delay before repeat", Binding(get: { 121 - k.repeatDelay }, set: { k.repeatDelay = 121 - $0 }), 1...106, "Long", "Short")
                        Divider()
                        SwitchRow("Hold a key for accents", on: $k.holdForAccents); SwitchRow("F1, F2… as standard function keys", on: $k.standardFKeys)
                        SwitchRow("Correct spelling", on: $k.autocorrect); SwitchRow("Capitalize sentences", on: $k.capitalize); SwitchRow("Smart quotes and dashes", on: $k.smartQuotes); SwitchRow("Period with double space", on: $k.periodShortcut)
                        Notice(text: "Open apps pick up these switches after they restart.")
                    }
                    Card(title: "Protection") {
                        FeatureToggle(feature: .quitGuard, icon: "power"); FeatureToggle(feature: .debounce, icon: "keyboard", note: "For worn keys that type twice")
                        if features[.debounce] { HStack { Slider(value: $ms, in: 20...120, step: 10) { if !$0 { InputTap.shared.update() } }; Text("\(Int(ms)) ms").monospacedDigit().frame(width: 52, alignment: .trailing) } }
                    }
                }
                VStack(spacing: 12) {
                    Card(title: "Remap keys") {
                        ForEach(KeyboardSettings.sources) { s in
                            Row(s.name) { Picker(s.name, selection: Binding(get: { k.remaps[s.id] ?? s.id }, set: { k.remap(s.id, to: $0) })) { ForEach(KeyboardSettings.targets) { Text($0.id == s.id ? "No change" : $0.name).tag($0.id) } }.labelsHidden().frame(width: 140) }
                        }
                        Notice(text: "Replaces remaps that other apps set.")
                    }
                    Card(title: "Snippets") {
                        FeatureToggle(feature: .snippets, icon: "text.append", note: "Type the trigger, get the full text")
                        ForEach($snippets.items) { $s in
                            HStack(alignment: .top) { TextField(";mail", text: $s.trigger).frame(width: 80); TextField("Full text", text: $s.text, axis: .vertical).lineLimit(1...4)
                                Button("Remove", systemImage: "minus.circle") { snippets.items.removeAll { $0.id == s.id } }.labelStyle(.iconOnly).buttonStyle(.borderless) }.textFieldStyle(.roundedBorder)
                        }
                        Button("Add snippet", systemImage: "plus") { snippets.items.append(Snippet()) }.controlSize(.small)
                    }
                }
            }.padding(20)
        }
    }
    private func slider(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ a: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(t); Slider(value: v, in: r, step: r.upperBound > 20 ? 5 : 1) { Text(t) } minimumValueLabel: { Text(a) } maximumValueLabel: { Text(b) }.labelsHidden().font(.caption).foregroundStyle(.secondary) }
    }
}

struct MousePage: View {
    var body: some View {
        SettingsScroll { Card { FeatureToggle(feature: .invertScroll, icon: "arrow.up.arrow.down", note: "The trackpad keeps its direction"); FeatureToggle(feature: .sideButtons, icon: "arrow.left.arrow.right", note: "In browsers, Finder and other apps that know ⌘[ and ⌘]") } }
    }
}

struct ShortcutsPage: View {
    @State private var k = HotKeys.shared
    @State private var f = Features.shared
    @State private var sw = Switcher.shared
    @State private var system: [Combo] = []
    var body: some View {
        let clash = ShortcutConflicts.find(HotKeys.all.filter(k.active).compactMap { a in k.combo(a).map { (a.title, $0) } })
        SettingsScroll {
            if !clash.isEmpty { Card { ForEach(clash.sorted { $0.key.code < $1.key.code }, id: \.key) { c in Notice(text: "\(c.key.label) is used by \(c.value.joined(separator: " and "))", icon: "exclamationmark.triangle") } } }
            ForEach([("DevTools", [Page.overview]), ("Capture & Tools", [.clipboard, .capture, .ocr, .tools]), ("Passwords & Devices", [.passwords, .bluetooth]), ("Window Layout", [.layout])], id: \.0) { g in
                let l = HotKeys.all.filter { g.1.contains($0.page) && f.has($0.page) }
                if !l.isEmpty {
                    Card(title: g.0) {
                        if g.1 == [.layout] { FeatureToggle(feature: .windowKeys, icon: "rectangle.split.2x1") }
                        ForEach(l) { a in ShortcutRow(action: a) { Image(systemName: a.page.icon).foregroundStyle(.secondary) } }
                    }
                }
            }
            if f.has(.switcher) { Card(title: "Window Switcher") { ChoiceRow("Open with", Switcher.Trigger.allCases.map { ($0, $0.rawValue) }, $sw.options.trigger) } }
            Card(title: "Used by macOS") {
                Notice(text: "These cannot be chosen above. Change them in System Settings, Keyboard, Keyboard Shortcuts. Shortcuts of other apps are not visible to DevTools.")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) { ForEach(system, id: \.self) { Text($0.label).font(.callout.monospaced()).frame(maxWidth: .infinity).padding(.vertical, 5).background(.quinary, in: .rect(cornerRadius: 7)) } }
            }
        }.onAppear { system = HotKeys.system().sorted { ($0.mods, $0.code) < ($1.mods, $1.code) } }
    }
}
struct ShortcutRow<I: View>: View {
    let action: ShortcutAction
    @ViewBuilder var icon: I
    @State private var k = HotKeys.shared
    @State private var recording = false
    @State private var problem: String?
    @State private var monitor: Any?
    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(action.title)
                if let problem { Text(problem).font(.caption).foregroundStyle(.orange) } else if k.active(action), let c = k.combo(action), let o = k.owners(of: c, except: action.id).first { Text("Also used by \(o)").font(.caption).foregroundStyle(.orange) }
                else if k.failed.contains(action.id) { Text("Taken by another app").font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if k.isCustom(action) { Button("Reset") { problem = nil; k.reset(action) }.buttonStyle(.borderless).font(.callout) }
            Button { recording ? stop() : start() } label: { Text(recording ? "Press keys…" : k.combo(action)?.label ?? "None").font(.callout.monospaced()).foregroundStyle(recording ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)).frame(width: 104) }.accessibilityLabel("Shortcut for \(action.title)").help("Click, then press the new keys. Delete removes it")
        }.onDisappear { stop() }
    }
    private func start() {
        // Only one row listens at a time.
        guard !k.recording else { return }
        problem = nil; recording = true; k.recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            var m = 0
            if e.modifierFlags.contains(.command) { m |= Combo.command }; if e.modifierFlags.contains(.shift) { m |= Combo.shift }; if e.modifierFlags.contains(.option) { m |= Combo.option }; if e.modifierFlags.contains(.control) { m |= Combo.control }
            if e.keyCode == 53, m == 0 { stop() } else if e.keyCode == 51, m == 0 { stop(); k.clear(action) } else { let c = Combo(Int(e.keyCode), m); stop(); problem = k.set(action, c) }
            return nil
        }
    }
    private func stop() { guard recording else { return }; recording = false; if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; k.recording = false }
}

struct OCRPage: View {
    @State private var o = OCR.shared
    @State private var over = false
    var body: some View {
        SettingsScroll {
            Card {
                HStack(spacing: 10) {
                    Button("From the screen", systemImage: "text.viewfinder") { o.fromScreen() }.buttonStyle(.borderedProminent); Button("From the clipboard", systemImage: "doc.on.clipboard") { o.fromClipboard() }; Button("From a file…", systemImage: "photo") { o.choose() }
                    Spacer(); if o.working { ProgressView().controlSize(.small) }
                }
                ZStack {
                    if o.text.isEmpty { Notice(text: "Drop an image here. The text is read on this Mac and copied.", icon: "photo.badge.arrow.down") }
                    else { TextEditor(text: $o.text).font(.body).scrollContentBackground(.hidden).padding(8) }
                }.frame(maxWidth: .infinity).frame(height: 190).background(.quinary, in: .rect(cornerRadius: 12)).overlay { if over { RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 2) } }
                .dropDestination(for: URL.self) { u, _ in if let f = u.first { o.fromFile(f) }; return !u.isEmpty } isTargeted: { over = $0 }
                if !o.text.isEmpty { HStack { Button("Copy") { ClipboardStore.shared.write(.text(o.text)); HUD.show("Copied", "checkmark") }; Button("Clear") { o.text = "" } }.controlSize(.small) }
            }
            Card(title: "Reading") {
                ChoiceRow("Language", (["auto"] + OCR.languages).map { ($0, OCR.name($0)) }, $o.options.language)
                SwitchRow("Join lines into one paragraph", on: $o.options.joinLines); SwitchRow("Read QR codes and barcodes", on: $o.options.codes); SwitchRow("Faster, less exact", on: $o.options.fast)
            }
            Card(title: "Shortcut") { if let a = HotKeys.all.first(where: { $0.id == "ocr" }) { ShortcutRow(action: a) { Image(systemName: "text.viewfinder").foregroundStyle(.secondary) } } }
        }
    }
}

struct FeaturesPage: View {
    @Binding var page: Page
    @State private var f = Features.shared
    @State private var removing: Page?
    var body: some View {
        SettingsScroll {
            Card {
                HStack { VStack(alignment: .leading, spacing: 2) { Text("Install only what you use").font(.headline); Text("A removed part disappears from the sidebar, runs nothing and deletes what it stored.").foregroundStyle(.secondary) }; Spacer()
                    Button("Install all") { Page.allCases.forEach(f.install) }.disabled(Page.allCases.allSatisfy(f.has)) }
            }
            ForEach(Page.groups, id: \.0) { g in
                let l = g.1.filter(\.optional)
                if !l.isEmpty {
                    Card(title: g.0) {
                        ForEach(l) { p in
                            HStack(spacing: 12) {
                                Image(systemName: p.icon).font(.title3).frame(width: 28).foregroundStyle(f.has(p) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                VStack(alignment: .leading, spacing: 1) { Text(p.title); Text("\(p.summary). \(p.cost)").font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                                Spacer()
                                if f.has(p) { Button("Open") { page = p }.buttonStyle(.borderless); Button("Remove") { removing = p }.controlSize(.small) } else { Button("Install") { f.install(p) }.buttonStyle(.borderedProminent).controlSize(.small) }
                            }.frame(minHeight: 32)
                        }
                    }
                }
            }
        }
        .confirmationDialog("Remove \(removing?.title ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) { Button("Remove", role: .destructive) { if let r = removing { f.remove(r) } } } message: { Text(removing == .passwords ? "Your saved logins stay on this Mac and come back when you install it again." : "Its data is deleted. You can install it again at any time.") }
    }
}

struct ToolGrid: View {
    var minimum: CGFloat = 150
    @State private var t = Tools.shared
    @State private var cap = Capture.shared
    @State private var f = Features.shared
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 8)], spacing: 8) {
            if f.has(.tools) {
            Menu {
                if t.awake { Button("Turn off") { t.stopAwake() } }
                Button("30 minutes") { t.keepAwake(minutes: 30) }; Button("2 hours") { t.keepAwake(minutes: 120) }; Button("Until I turn it off") { t.keepAwake(minutes: nil) }
            } label: { ToolLabel("Keep awake", "cup.and.saucer", t.awake) }.menuStyle(.button).buttonStyle(.plain)
            tool("Dark mode", "circle.lefthalf.filled", t.dark) { t.toggleDark() }
            tool("Mute mic", "mic.slash", t.micMuted) { t.toggleMic() }
            tool("Pick color", "eyedropper") { t.pickColor() }
            tool("Hide desktop", "menubar.dock.rectangle", !t.desktopIcons) { t.toggleDesktopIcons() }
            tool("Hidden files", "eye", t.hiddenFiles) { t.toggleHiddenFiles() }
            tool("Clean keyboard", "sparkles") { CleaningMode.shared.start() }
            tool("Turn display off", "moon") { t.displayOff() }
            tool("Eject disks", "eject") { t.ejectAll() }
            }
            if f.has(.capture) {
                tool("Screenshot", "camera") { Capture.shared.shoot(.area) }
                tool(cap.recording ? "Stop recording" : "Record screen", "record.circle", cap.recording) { cap.toggleRecording() }
            }
            if f.has(.ocr) { tool("Copy screen text", "text.viewfinder") { OCR.shared.fromScreen() } }
        }.onAppear { t.refresh() }
    }
    private func tool(_ n: String, _ i: String, _ on: Bool = false, _ run: @escaping () -> Void) -> some View { Button(action: run) { ToolLabel(n, i, on) }.buttonStyle(.plain) }
}
private struct ToolLabel: View {
    let name: String, icon: String, on: Bool
    init(_ n: String, _ i: String, _ on: Bool) { name = n; icon = i; self.on = on }
    var body: some View {
        HStack(spacing: 8) { Image(systemName: icon).symbolVariant(on ? .fill : .none).frame(width: 18).foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary)); Text(name).lineLimit(1).minimumScaleFactor(0.85); Spacer(minLength: 0) }
            .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)).padding(.horizontal, 10).frame(height: 38)
            .background(on ? AnyShapeStyle(Color(light: 0x1B64BE, dark: 0x1B64BE)) : AnyShapeStyle(.quinary), in: .rect(cornerRadius: 11)).contentShape(.rect)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct ToolsPage: View {
    var body: some View {
        SettingsScroll {
            ToolGrid(minimum: 180)
            Card(title: "Shortcuts") { ForEach(HotKeys.all.filter { $0.page == .tools }) { a in ShortcutRow(action: a) { Image(systemName: "command").foregroundStyle(.secondary) } } }
        }
    }
}

struct SettingsPage: View {
    @State private var login = SMAppService.mainApp.status
    @State private var loginError: String?
    @State private var trusted = Access.accessibility
    @AppStorage("menubar.temp") private var menuTemp = false
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("glass.window") private var glass = true
    @AppStorage("glass.panel") private var glassPanel = true
    var body: some View {
        SettingsScroll {
            Card(title: "Start") {
                SwitchRow("Open when the Mac starts", note: "Right after you log in, in the menu bar only", on: Binding(get: { login != .notRegistered && login != .notFound }, set: setLogin))
                if login == .requiresApproval { HStack { Notice(text: "macOS is blocking it. Allow DevTools under Login Items.", icon: "hand.raised"); Spacer(); Button("Open Settings") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small) } }
                if let loginError { StatusLine(text: loginError, good: false) }
                SwitchRow("CPU temperature in the menu bar", note: "Reads the sensors every 10 seconds", on: Binding(get: { menuTemp }, set: { menuTemp = $0; AppDelegate.shared.updateMenuTemp() }))
            }
            Card(title: "Appearance") {
                Row("Theme", note: "For DevTools only") { Picker("Theme", selection: Binding(get: { appearance }, set: { appearance = $0; AppDelegate.applyAppearance() })) { Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark") }.pickerStyle(.segmented).labelsHidden().fixedSize() }
                SwitchRow("Liquid Glass in this window", on: Binding(get: { glass }, set: { glass = $0; AppDelegate.shared.styleWindow() })); SwitchRow("Liquid Glass in panels and pop-ups", on: $glassPanel)
            }
            Card(title: "Permissions") {
                access("Accessibility", "Window, keyboard and mouse features, filling passwords", trusted, "Privacy_Accessibility")
                access("Screen Recording", "Text from the screen, previews in the switcher", CGPreflightScreenCaptureAccess(), "Privacy_ScreenCapture")
                access("System Audio Recording", "A volume for every app", Sound.permission == 0, "Privacy_AudioCapture")
                access("Full Disk Access", "A complete storage scan. Optional", nil, "Privacy_AllFiles")
                access("Automation", "Dark mode", nil, "Privacy_Automation")
                access("Calendars", "The next event in the island. Optional", Agenda.allowed, "Privacy_Calendars")
            }
        }.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in trusted = Access.accessibility; login = SMAppService.mainApp.status }
    }
    private func setLogin(_ on: Bool) {
        loginError = nil
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch { if SMAppService.mainApp.status != .requiresApproval { loginError = error.localizedDescription } }
        login = SMAppService.mainApp.status
    }
    private func access(_ t: String, _ d: String, _ ok: Bool?, _ pane: String) -> some View {
        Row(t, note: d) { if ok == true { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout) } else { Button("Open Settings") { Access.openSettings(pane) }.controlSize(.small) } }
    }
}

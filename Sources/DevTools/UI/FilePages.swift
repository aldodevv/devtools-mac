import DevToolsCore
import SwiftUI
import UniformTypeIdentifiers

/// A plain code editor. The normal text field would turn quotes into typographic ones and break the file.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var id: String
    func makeCoordinator() -> C { C(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let s = NSTextView.scrollablePlainDocumentContentTextView(), t = s.documentView as! NSTextView
        t.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular); t.isRichText = false; t.allowsUndo = true; t.delegate = context.coordinator
        t.isAutomaticQuoteSubstitutionEnabled = false; t.isAutomaticDashSubstitutionEnabled = false; t.isAutomaticTextReplacementEnabled = false; t.isAutomaticSpellingCorrectionEnabled = false
        t.isContinuousSpellCheckingEnabled = false; t.isGrammarCheckingEnabled = false; t.isAutomaticLinkDetectionEnabled = false; t.isAutomaticDataDetectionEnabled = false; t.inlinePredictionType = .no; t.writingToolsBehavior = .none
        t.usesFindBar = true; t.isIncrementalSearchingEnabled = true; t.textContainerInset = NSSize(width: 10, height: 12); t.drawsBackground = false; s.drawsBackground = false
        t.string = text; t.setAccessibilityLabel("File contents")
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) {
        let t = s.documentView as! NSTextView, c = context.coordinator
        c.parent = self
        if t.string != text { t.string = text; t.undoManager?.removeAllActions() }
        if c.shown != id { c.shown = id; t.scrollToBeginningOfDocument(nil) }
    }
    final class C: NSObject, NSTextViewDelegate {
        var parent: CodeEditor, shown = ""
        init(_ p: CodeEditor) { parent = p }
        func textDidChange(_ n: Notification) { if let t = n.object as? NSTextView { parent.text = t.string } }
    }
}

struct ConfigPage: View {
    @State private var c = ConfigStore.shared
    @State private var search = ""
    @State private var creating = false
    @State private var name = ""
    @State private var folder = ".claude/agents"
    @State private var deleting = false
    @State private var next: ConfigFile?
    @State private var leaving = false
    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 8) {
                TextField("Search files", text: $search).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(c.groups, id: \.name) { g in
                            let l = g.files.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || g.name.localizedCaseInsensitiveContains(search) }
                            if !l.isEmpty { Text(g.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 10).padding(.leading, 8).padding(.bottom, 2) }
                            ForEach(l) { f in item(f) }
                        }
                    }.padding(6)
                }.card(14)
                HStack { Button("New…", systemImage: "plus") { creating = true }; Button("Add file…") { let p = NSOpenPanel(); p.showsHiddenFiles = true; p.directoryURL = .homeDirectory; if p.runModal() == .OK, let u = p.url { c.add(u) } }; Spacer() }.controlSize(.small)
            }.frame(width: 232)
            VStack(alignment: .leading, spacing: 10) { if let f = c.file { editor(f) } else { empty } }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(20).task { c.load() }.onDisappear { if c.file?.secret == true, !c.dirty { c.open(nil) } }
        .sheet(isPresented: $creating) { newFile }
        .confirmationDialog("Move \(c.file?.name ?? "") to the Trash?", isPresented: $deleting) { Button("Move to Trash", role: .destructive) { if let f = c.file { c.delete(f) } } } message: { Text("You can put it back from the Trash.") }
        .confirmationDialog("Leave without saving \(c.file?.name ?? "")?", isPresented: $leaving) { Button("Leave without saving", role: .destructive) { c.open(next) } }
    }
    private func item(_ f: ConfigFile) -> some View {
        Button { if c.file != f { if c.dirty { next = f; leaving = true } else { c.open(f) } } } label: {
            HStack(spacing: 7) {
                Image(systemName: f.secret ? "lock.doc" : f.kind == .zsh ? "terminal" : "doc.text").foregroundStyle(.secondary).frame(width: 16)
                Text(f.name).lineLimit(1).truncationMode(.middle).foregroundStyle(f.exists ? .primary : .secondary); Spacer(minLength: 0)
                if c.file == f, c.dirty { Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel("Not saved") }
            }.padding(.horizontal, 8).frame(height: 27).background(c.file == f ? AnyShapeStyle(.tint.opacity(0.3)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8)).contentShape(.rect)
        }.buttonStyle(.plain).help(f.path)
    }
    private var empty: some View {
        Card(title: "Choose a file") {
            Notice(text: "Every save is checked first, and the last 10 versions are kept.", icon: "checkmark.shield")
            SwitchRow("Reload open terminals after a save", note: "Adds a short block to .zshrc. Turning it off removes it again", on: Binding(get: { c.hook }, set: { v in Task { await c.setHook(v) } }))
            if let s = c.status { StatusLine(text: s.text, good: s.good) }
        }.frame(maxHeight: .infinity, alignment: .top)
    }
    @ViewBuilder private func editor(_ f: ConfigFile) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) { Text(f.name).font(.headline).lineLimit(1); Text(f.path.replacingOccurrences(of: URL.homeDirectory.path, with: "~")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            Spacer()
            Menu {
                let v = ConfigStore.versions(f.path)
                if v.isEmpty { Text("No older versions yet") }
                ForEach(v, id: \.self) { b in Button(ConfigStore.date(b).formatted(date: .abbreviated, time: .standard)) { c.restore(b) } }
            } label: { Label("Versions", systemImage: "clock.arrow.circlepath") }.fixedSize().disabled(c.locked)
            Menu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: f.path)]) }; Button("Close file") { if c.dirty { next = nil; leaving = true } else { c.open(nil) } }; Button("Move to Trash…", role: .destructive) { deleting = true }.disabled(!f.exists) } label: { Image(systemName: "ellipsis") }.menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
            Button("Undo changes") { c.revert() }.disabled(!c.dirty)
            Button("Save") { Task { await c.save() } }.buttonStyle(.borderedProminent).keyboardShortcut("s").disabled(!c.dirty || c.working)
        }
        if c.locked {
            VStack(spacing: 14) { Image(systemName: "touchid").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary); Text("This file holds passwords"); Button("Unlock") { Task { await c.unlock() } }.buttonStyle(.borderedProminent) }.frame(maxWidth: .infinity, maxHeight: .infinity).card(14)
        } else { CodeEditor(text: $c.text, id: f.path).clipShape(.rect(cornerRadius: 14)).card(14) }
        if let s = c.status { HStack(alignment: .top) { StatusLine(text: s.text, good: s.good); Spacer(); if !s.good, c.dirty { Button("Save anyway") { Task { await c.save(force: true) } }.controlSize(.small) } } }
    }
    private var newFile: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New file").font(.headline)
            Picker("Folder", selection: $folder) { ForEach(ConfigStore.folders, id: \.self) { Text("~/" + $0).tag($0) } }
            TextField("Name", text: $name, prompt: Text(folder.isEmpty ? ".zlogin" : "reviewer.md"))
            HStack { Spacer(); Button("Cancel", role: .cancel) { creating = false }.keyboardShortcut(.cancelAction); Button("Create") { c.create(name, in: folder); name = ""; creating = false }.keyboardShortcut(.defaultAction).disabled(name.isEmpty || c.dirty) }
            if c.dirty { Notice(text: "Save the open file first.") }
        }.padding(20).frame(width: 380)
    }
}
struct StatusLine: View {
    let text: String, good: Bool
    var body: some View { Label(text, systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.callout).foregroundStyle(good ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)).textSelection(.enabled) }
}

struct PasswordsPage: View {
    @State private var p = Passwords.shared
    @State private var search = ""
    @State private var edit: Login?
    @State private var exporting = false
    @State private var deleting: Login?
    var body: some View {
        VStack(spacing: 12) {
            if p.open { list } else {
                VStack(spacing: 14) {
                    Image(systemName: "touchid").font(.system(size: 46, weight: .light)).foregroundStyle(.secondary)
                    Text(Passwords.exists ? "Your passwords are locked" : "Create your password vault").font(.title3.weight(.semibold))
                    Text("Encrypted with a key that only this Mac can use, after Touch ID or your Mac password. It locks after 3 minutes, and when the screen locks.").foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
                    Button(Passwords.exists ? "Unlock" : "Create vault") { Task { _ = await p.unlock() } }.buttonStyle(.borderedProminent).controlSize(.large)
                    if let e = p.error { StatusLine(text: e, good: false) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20).sheet(item: $edit) { LoginEditor(login: $0) }
        .confirmationDialog("Export all passwords as plain text?", isPresented: $exporting) {
            Button("Export…") { let s = NSSavePanel(); s.nameFieldStringValue = "Passwords.csv"; if s.runModal() == .OK, let u = s.url { HUD.show(p.export(to: u) ? "Exported" : "Could not export", "square.and.arrow.up") } }
        } message: { Text("Anyone who can open the file can read them. Delete it when you are done.") }
        .confirmationDialog("Delete the login for \(deleting?.title ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) { Button("Delete", role: .destructive) { if let d = deleting { p.delete(d) } } } message: { Text("This cannot be undone.") }
    }
    @ViewBuilder private var list: some View {
        let l = p.items.filter { search.isEmpty || [$0.title, $0.user, $0.url].contains { $0.localizedCaseInsensitiveContains(search) } }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        HStack {
            TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 220).onChange(of: search) { p.touch() }
            Text("\(p.items.count) logins").foregroundStyle(.secondary).monospacedDigit(); Spacer()
            Menu { Button("Import CSV…") { let o = NSOpenPanel(); o.allowedContentTypes = [.commaSeparatedText, .plainText]; if o.runModal() == .OK, let u = o.url { p.importCSV(u) } }; Button("Export CSV…") { exporting = true }.disabled(p.items.isEmpty) } label: { Image(systemName: "ellipsis") }.menuIndicator(.hidden).fixedSize().accessibilityLabel("Import and export")
            Button("Lock", systemImage: "lock") { p.lock() }; Button("Add login", systemImage: "plus") { edit = Login() }.buttonStyle(.borderedProminent)
        }
        ScrollView {
            LazyVStack(spacing: 0) {
                if l.isEmpty { Notice(text: p.items.isEmpty ? "Add a login, or import the CSV file that Apple Passwords and Chrome can export." : "No match.").padding(30) }
                ForEach(l) { i in
                    HStack(spacing: 10) {
                        Text(i.title.prefix(1).uppercased()).font(.headline).frame(width: 30, height: 30).background(.quaternary, in: .rect(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 1) { Text(i.title.isEmpty ? "Untitled" : i.title).lineLimit(1); Text(i.user).font(.caption).foregroundStyle(.secondary).lineLimit(1) }; Spacer()
                        Button("Copy user name", systemImage: "person") { p.copy(i.user, secret: false) }.help("Copy user name"); Button("Copy password", systemImage: "key") { p.copy(i.password, secret: true) }.help("Copy password for 30 seconds")
                        Button("Edit", systemImage: "pencil") { edit = i }.help("Edit"); Button("Delete", systemImage: "trash") { deleting = i }.help("Delete")
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).padding(.horizontal, 10).frame(height: 46)
                }
            }.padding(6)
        }.card(14)
        HStack { if let e = p.error { StatusLine(text: e, good: false) } else { Notice(text: "Press \(HotKeys.shared.combo("passwords")?.label ?? "the shortcut you set") in any app to fill in a login. The vault works on this Mac only, so export a copy before you erase it.") }; Spacer(minLength: 0) }
    }
}
private struct LoginEditor: View {
    @State var login: Login
    @State private var shown = false
    @State private var length = 20.0
    @State private var symbols = true
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                TextField("Name", text: $login.title); TextField("Website or app", text: $login.url); TextField("User name", text: $login.user)
                HStack { if shown { TextField("Password", text: $login.password).monospaced() } else { SecureField("Password", text: $login.password) }; Button(shown ? "Hide" : "Show", systemImage: shown ? "eye.slash" : "eye") { shown.toggle() }.labelStyle(.iconOnly) }
                HStack { Slider(value: $length, in: 10...40, step: 1) { Text("New password") }; Text("\(Int(length))").monospacedDigit().frame(width: 24); Toggle("Symbols", isOn: $symbols); Button("Create") { login.password = PasswordMaker.make(length: Int(length), symbols: symbols); shown = true } }
                TextField("Notes", text: $login.notes, axis: .vertical).lineLimit(2...5)
            }
            HStack { Spacer(); Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction); Button("Save") { Passwords.shared.save(login); dismiss() }.keyboardShortcut(.defaultAction).disabled(login.title.isEmpty || login.password.isEmpty) }
        }.padding(20).frame(width: 520)
    }
}

/// Fills a login into the app in front: unlock, choose, and the keys are typed there.
@MainActor
enum PasswordPicker {
    private static var panel: KeyPanel?, target: NSRunningApplication?
    static func toggle() {
        if panel != nil { return close() }
        target = NSWorkspace.shared.frontmostApplication
        guard Access.accessibility else { return Access.requestAccessibility() }
        let hint = windowTitle(target)
        Task {
            guard await Passwords.shared.unlock() else { return }
            guard !Passwords.shared.items.isEmpty else { return HUD.show("No logins saved yet", "key") }
            let v = NSHostingView(rootView: PasswordPickerView(hint: hint)), s = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
            let p = KeyPanel(contentRect: CGRect(x: s.midX - 190, y: s.midY - 60, width: 380, height: 340), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .popUpMenu; p.isOpaque = false; p.backgroundColor = .clear; p.isReleasedWhenClosed = false; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            v.sizingOptions = []; p.contentView = v; p.lost = { close() }; panel = p; p.makeKeyAndOrderFront(nil)
        }
    }
    static func close() { let p = panel; panel = nil; p?.lost = {}; p?.orderOut(nil); p?.contentView = nil }
    private static func windowTitle(_ a: NSRunningApplication?) -> String {
        guard let a else { return "" }
        let e = AXUIElementCreateApplication(a.processIdentifier); AXUIElementSetMessagingTimeout(e, 0.3)
        var w: CFTypeRef?, t: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXFocusedWindowAttribute as CFString, &w) == .success, let w else { return a.localizedName ?? "" }
        AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &t)
        return "\(t as? String ?? "") \(a.localizedName ?? "")"
    }
    static func fill(_ l: Login, onlyPassword: Bool) {
        let to = target; close(); Passwords.shared.touch()
        if NSWorkspace.shared.frontmostApplication != to { to?.activate() }
        Task {
            try? await Task.sleep(for: .seconds(0.35))
            // Never type a password into an app that came to the front in the meantime.
            guard let to, NSWorkspace.shared.frontmostApplication == to else { return HUD.show("The app changed. Nothing was typed", "exclamationmark.triangle") }
            if !onlyPassword, !l.user.isEmpty {
                Keys.type(l.user); try? await Task.sleep(for: .seconds(0.1)); Keys.press(48); try? await Task.sleep(for: .seconds(0.25))
                guard NSWorkspace.shared.frontmostApplication == to else { return HUD.show("The app changed. The password was not typed", "exclamationmark.triangle") }
            }
            Keys.type(l.password)
        }
    }
}
struct PasswordPickerView: View {
    let hint: String
    @State private var p = Passwords.shared
    @State private var search = ""
    @State private var index = 0
    @FocusState private var focused: Bool
    private func fits(_ l: Login) -> Bool {
        let h = hint.lowercased(), host = (URL(string: l.url)?.host() ?? l.url).lowercased().replacingOccurrences(of: "www.", with: ""), word = String(host.split(separator: ".").first ?? "")
        return !l.title.isEmpty && h.contains(l.title.lowercased()) || word.count > 2 && h.contains(word)
    }
    var body: some View {
        let l = Array(p.items.filter { search.isEmpty || [$0.title, $0.user, $0.url].contains { $0.localizedCaseInsensitiveContains(search) } }.sorted { (fits($0) ? 0 : 1, $0.title.lowercased()) < (fits($1) ? 0 : 1, $1.title.lowercased()) }.prefix(6))
        VStack(spacing: 6) {
            TextField("Search logins", text: $search).textFieldStyle(.plain).font(.title3).padding(10).focused($focused)
                .onKeyPress(.downArrow) { index = min(l.count - 1, index + 1); return .handled }.onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
                .onKeyPress(.escape) { PasswordPicker.close(); return .handled }
                .onKeyPress(keys: [.return]) { k in if l.indices.contains(index) { PasswordPicker.fill(l[index], onlyPassword: k.modifiers.contains(.option)) }; return .handled }
                .onChange(of: search) { index = 0 }
            ForEach(Array(l.enumerated()), id: \.element.id) { i, x in
                HStack { VStack(alignment: .leading, spacing: 0) { Text(x.title).lineLimit(1); Text(x.user).font(.caption).foregroundStyle(.secondary).lineLimit(1) }; Spacer(); if fits(x) { Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Suggested") } }
                    .padding(.horizontal, 10).frame(height: 38).background(i == index ? AnyShapeStyle(.tint.opacity(0.3)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10)).contentShape(.rect)
                    .onHover { if $0 { index = i } }.onTapGesture { PasswordPicker.fill(x, onlyPassword: NSEvent.modifierFlags.contains(.option)) }
            }
            Text("↩ user name and password   ⌥↩ password only").font(.caption).foregroundStyle(.secondary).padding(6)
        }.padding(8).frame(width: 380).panelGlass(20).frame(maxHeight: .infinity, alignment: .top).onAppear { focused = true }
    }
}

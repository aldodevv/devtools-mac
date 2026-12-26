import DevToolsCore
import SwiftUI

/// One place for "what takes up space" and "remove it": apps with their data, folders and caches.
struct StoragePage: View {
    @Binding var page: Page
    var apps = false
    @State private var s = StorageStore.shared
    @State private var search = ""
    @State private var confirm: Removal?
    var body: some View {
        let rows = s.rows(search: search, apps: apps), biggest = rows.first?.bytes ?? 1
        VStack(alignment: .leading, spacing: 12) {
            if apps { appSummary } else { summary }
            HStack(spacing: 8) {
                Text(title).font(.headline)
                if !apps, s.filter == .safe { Button("Select all") { s.pickAllSafe() }.controlSize(.small) }
                Spacer()
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 180)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { r in StorageLine(row: r, biggest: biggest) }
                    if rows.isEmpty { Notice(text: s.scanning ? "Measuring folders…" : search.isEmpty ? "Nothing here." : "No match for “\(search)”.", icon: "magnifyingglass").padding(30) }
                }.padding(6)
            }.card(14)
            footer
        }
        .padding(20)
        .task { s.refreshVolume(); if !s.scanned, !s.scanning { await s.scan() } }
        .sheet(item: $confirm) { TrashSheet(mode: $0) }
        // Ticks belong to the page where they are visible.
        .onDisappear { s.picked = [] }
    }
    private var title: String { if apps { return "Largest first" }; return switch s.filter { case .all: "Largest first"; case .safe: "Safe to clean"; case .kind(let k): k.rawValue } }

    private var appSummary: some View {
        let l = s.rows(search: "", apps: true)
        return Card {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.bytes(l.reduce(0) { $0 + $1.bytes })).font(.title2.weight(.semibold)).monospacedDigit()
                Text("in \(l.count) apps, with the data that belongs to them").foregroundStyle(.secondary); Spacer()
                if s.scanning { ProgressView().controlSize(.small); Button("Stop") { s.stop() } } else { Button("Scan again") { Task { await s.scan() } } }
            }
            Notice(text: "Tick an app to remove it with its data. Open it to choose what stays.")
        }
    }
    private var summary: some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.bytes(s.used)).font(.title2.weight(.semibold)).monospacedDigit()
                Text("used of \(Fmt.bytes(s.total)), \(Fmt.bytes(s.free)) free").foregroundStyle(.secondary)
                Spacer()
                if s.scanning { ProgressView().controlSize(.small); Button("Stop") { s.stop() } } else { Button("Scan again") { Task { await s.scan() } } }
            }
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(StorageKind.allCases.filter { s.kinds[$0, default: 0] > 0 }) { k in
                        Rectangle().fill(k.color).opacity(dimmed(k) ? 0.3 : 1).frame(width: max(2, (g.size.width - 16) * Double(s.kinds[k]!) / Double(max(1, s.total))))
                            .help("\(k.rawValue): \(Fmt.bytes(s.kinds[k]!))").onTapGesture { choose(k) }
                    }
                    Rectangle().fill(.quaternary).help("Free: \(Fmt.bytes(s.free))")
                }.clipShape(.rect(cornerRadius: 6))
            }.frame(height: 20)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(StorageKind.allCases) { k in
                    chip(k.rawValue, s.kinds[k] ?? 0, on: s.filter == .kind(k)) { RoundedRectangle(cornerRadius: 3).fill(k.color).frame(width: 10, height: 10) } action: { choose(k) }
                }
            }
            let safe = s.safeNodes.reduce(0) { $0 + $1.bytes }
            if safe > 0 {
                HStack {
                    Label("\(Fmt.bytes(safe)) of caches and logs can go. Apps build them again when needed.", systemImage: "sparkles").font(.callout)
                    Spacer()
                    Button(s.filter == .safe ? "Show everything" : "Review") { s.filter = s.filter == .safe ? .all : .safe }.controlSize(.small)
                }
            }
        }
    }
    private func dimmed(_ k: StorageKind) -> Bool { if case .kind(let f) = s.filter { f != k } else { false } }
    private func choose(_ k: StorageKind) { if k == .apps { page = .apps; return }; s.filter = s.filter == .kind(k) ? .all : .kind(k) }
    private func chip<I: View>(_ name: String, _ bytes: UInt64, on: Bool, @ViewBuilder icon: () -> I, action: @escaping () -> Void) -> some View {
        let i = icon()
        return Button(action: action) {
            HStack(spacing: 7) {
                i
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.callout).lineLimit(1)
                    Text(bytes > 0 ? "\(Fmt.bytes(bytes)), \(share(bytes))" : "–").font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 9).padding(.vertical, 6).background(on ? AnyShapeStyle(.tint.opacity(0.28)) : AnyShapeStyle(.quinary), in: .rect(cornerRadius: 9)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func share(_ b: UInt64) -> String { let p = Double(b) / Double(max(1, s.used)) * 100; return p < 1 ? "<1%" : Fmt.pct(p) }

    @ViewBuilder private var footer: some View {
        HStack {
            if !s.picked.isEmpty {
                Text("\(s.pickedRoots.count) selected, \(Fmt.bytes(s.pickedBytes))").fontWeight(.medium).monospacedDigit()
                Button("Clear") { s.picked = [] }.buttonStyle(.link)
                if let m = s.message { Notice(text: m) }
                Spacer()
                if s.moving { ProgressView().controlSize(.small) }
                Button("Delete Now…", role: .destructive) { confirm = .forGood }.disabled(s.moving || s.scanning).help("Skips the Trash. The space is free at once")
                Button("Move to Trash…") { confirm = .trash }.buttonStyle(.borderedProminent).disabled(s.moving || s.scanning)
            } else if !s.failures.isEmpty {
                Notice(text: "\(s.failures.count) \(s.failures.count == 1 ? "item needs" : "items need") an administrator. \(s.failedForGood ? "macOS" : "Finder") will ask for your password.", icon: "lock")
                Button(s.failedForGood ? "Delete as administrator…" : "Continue with Finder…") { Task { if s.failedForGood { await s.deleteAsAdmin() } else { await s.trashWithFinder() } } }.controlSize(.small).disabled(s.moving)
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting(s.failures) }.controlSize(.small)
            } else if let m = s.message { Notice(text: m) }
            else if s.denied > 0 {
                Notice(text: "\(s.denied) protected folders were not read.", icon: "lock")
                Button("Full Disk Access…") { Access.openSettings("Privacy_AllFiles") }.controlSize(.small)
            } else { Notice(text: apps ? "Nothing is removed before you confirm." : "Open a folder to see what is inside.") }
            if s.picked.isEmpty { Spacer(minLength: 0) }
        }.frame(minHeight: 24)
    }
}

private struct StorageLine: View {
    let row: StorageRow
    let biggest: UInt64
    @State private var s = StorageStore.shared
    @State private var hover = false
    @State private var about = false
    var body: some View {
        HStack(spacing: 8) {
            Group {
                if case .locked(let why) = row.rule { Image(systemName: "lock").font(.caption).foregroundStyle(.tertiary).help(why).accessibilityLabel(why) }
                else { Toggle(row.name, isOn: Binding(get: { s.isPicked(row) }, set: { s.pick(row, $0) })).labelsHidden().toggleStyle(.checkbox) }
            }.frame(width: 18)
            Button { s.toggle(row) } label: {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(s.expanded.contains(row.id) ? 90 : 0)).frame(width: 16, height: 24).contentShape(.rect)
            }.buttonStyle(.plain).foregroundStyle(.secondary).opacity(row.expandable ? 1 : 0).disabled(!row.expandable).accessibilityLabel("Show contents of \(row.name)")
            Image(nsImage: Icons.of(row.url.path)).resizable().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.name).lineLimit(1).truncationMode(.middle)
                if !row.detail.isEmpty { Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            if row.rule.isSystem { MacBadge() } else if let w = row.rule.warning { Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).help(w).accessibilityLabel("Warning: \(w)") }
            if let t = row.tag { Text(t).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 7).padding(.vertical, 2).background(.quaternary, in: .capsule).fixedSize() }
            if s.loading.contains(row.id) { ProgressView().controlSize(.mini) }
            Spacer(minLength: 8)
            Button("About \(row.name)", systemImage: "info.circle") { about = true }.labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help("What it is, and what happens without it")
                .popover(isPresented: $about, arrowEdge: .trailing) { StorageAbout(path: row.id) }
            // Every bar uses the same scale, so length means size across the whole list.
            GeometryReader { g in
                Capsule().fill(row.kind.color).frame(width: max(3, g.size.width * min(1, Double(row.bytes) / Double(max(1, biggest)))), height: 8).frame(maxHeight: .infinity)
            }.frame(width: 190).help("\(row.kind.rawValue): \(Fmt.bytes(row.bytes))")
            Text(Fmt.bytes(row.bytes)).monospacedDigit().frame(width: 78, alignment: .trailing)
        }
        .padding(.leading, CGFloat(row.depth) * 22).padding(.horizontal, 6).frame(height: 38)
        .background(hover ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8)).contentShape(.rect)
        .onHover { hover = $0 }.onTapGesture { if row.expandable { s.toggle(row) } }
        .contextMenu { Button("What is this?") { about = true }; Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) } }
    }
}

/// Marks parts of macOS. Its own color and shape, so it never looks like an ordinary warning.
private struct MacBadge: View {
    var body: some View {
        Label("macOS", systemImage: "apple.logo").font(.caption.weight(.medium)).labelStyle(.titleAndIcon).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 2).background(Color.red.opacity(0.75), in: .capsule).fixedSize().help("Part of macOS")
    }
}
private struct OwnerLine: View {
    let info: StorageInfo
    var body: some View {
        HStack(spacing: 6) {
            switch info.owner {
            case .app(let n): Image(nsImage: Icons.of(info.app?.url.path ?? "")).resizable().frame(width: 16, height: 16); Text("Belongs to \(n)"); if info.running { Text("Open now").foregroundStyle(.green) }
            case .macOS: Image(systemName: "apple.logo").foregroundStyle(.red); Text("Part of macOS")
            case .missing: Image(systemName: "questionmark.circle"); Text("No installed app found for it")
            case .none: EmptyView()
            }
        }.font(.callout)
    }
}
private struct RelatedList: View {
    let items: [RelatedItem]
    @State private var s = StorageStore.shared
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { r in
                    let i = s.info(r.id), inside = s.isPicked(r.id) && !s.picked.contains(r.id)
                    HStack(alignment: .top, spacing: 8) {
                        Toggle(i.name, isOn: Binding(get: { s.isPicked(r.id) }, set: { s.set(r.id, $0) })).labelsHidden().toggleStyle(.checkbox).disabled(inside)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) { Text(r.isApp ? "\(i.name), the app itself" : i.name).lineLimit(1).truncationMode(.middle); if i.rule.isSystem { MacBadge() } }
                            Text(r.url.deletingLastPathComponent().path.replacingOccurrences(of: URL.homeDirectory.path, with: "~")).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                            Text(i.facts.effect).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 6); Text(Fmt.bytes(r.bytes)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }.padding(.trailing, 8)
        }.frame(maxHeight: items.count > 3 ? 210 : nil).fixedSize(horizontal: false, vertical: items.count <= 3)
    }
}

/// Answers three questions: whose is it, what happens without it, and what else belongs to it.
struct StorageAbout: View {
    let path: String
    @State private var s = StorageStore.shared
    @State private var related: [RelatedItem]?
    var body: some View {
        let i = s.info(path)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) { Text(i.name).font(.headline).lineLimit(2); if i.rule.isSystem { MacBadge() }; Spacer(minLength: 8); Text(Fmt.bytes(i.bytes)).monospacedDigit().foregroundStyle(.secondary) }
            OwnerLine(info: i)
            part("What it is", i.facts.what)
            if case .locked(let why) = i.rule { part("Why it is locked", why) } else { part("If you delete it", i.facts.effect); if !i.rule.isSystem, let w = i.rule.warning { Label(w, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) } }
            if let related {
                if !related.isEmpty {
                    Divider()
                    Text("Belongs together").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    RelatedList(items: related)
                }
            } else { ProgressView().controlSize(.small) }
        }.padding(16).frame(width: 380).task { related = await s.related(path) }
    }
    private func part(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text(t).font(.caption.weight(.semibold)).foregroundStyle(.secondary); Text(v).fixedSize(horizontal: false, vertical: true) }
    }
}

/// The last question before anything moves. Parts of macOS come first, in red, and need their own yes.
enum Removal: Identifiable { case trash, forGood; var id: Self { self } }
struct TrashSheet: View {
    let mode: Removal
    @State private var s = StorageStore.shared
    @State private var related: [RelatedItem]?
    @State private var understood = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let all = s.pickedRoots.map(s.info).sorted { $0.bytes > $1.bytes }, mac = all.filter(\.rule.isSystem), rest = all.filter { !$0.rule.isSystem }
        let open = Set(all.filter(\.running).compactMap { $0.app?.name }).sorted()
        VStack(alignment: .leading, spacing: 14) {
            Text("\(mode == .trash ? "Move" : "Delete") \(all.count) \(all.count == 1 ? "item" : "items") (\(Fmt.bytes(s.pickedBytes))) \(mode == .trash ? "to the Trash?" : "for good?")").font(.title3.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !mac.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Part of macOS", systemImage: "apple.logo").font(.headline).foregroundStyle(.red)
                            ForEach(mac, id: \.url) { line($0) }
                            Toggle("I understand that macOS may stop working as it should", isOn: $understood).toggleStyle(.checkbox)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.red.opacity(0.14), in: .rect(cornerRadius: 12)).overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.red.opacity(0.5)) }
                    }
                    ForEach(rest.prefix(40), id: \.url) { line($0) }
                    if rest.count > 40 { Notice(text: "And \(rest.count - 40) more.") }
                }
            }.frame(maxHeight: 250).fixedSize(horizontal: false, vertical: all.count <= 2)
            if !open.isEmpty { Label("\(open.joined(separator: ", ")) \(open.count == 1 ? "is" : "are") open. Quit first, or files may come back.", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            if let related {
                if !related.isEmpty { Divider(); Text("Also belongs to it. Tick what should go too").font(.callout.weight(.semibold)); RelatedList(items: related) }
            } else { HStack { ProgressView().controlSize(.small); Text("Looking for related files…").font(.callout).foregroundStyle(.secondary) } }
            HStack {
                if mode == .trash { Text("You can put everything back from the Trash.").font(.callout).foregroundStyle(.secondary) } else { Label("This skips the Trash and cannot be undone.", systemImage: "exclamationmark.octagon.fill").font(.callout).foregroundStyle(.red) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(mode == .trash ? "Move to Trash" : "Delete Now", role: .destructive) { dismiss(); Task { await s.remove(forGood: mode == .forGood) } }.buttonStyle(.borderedProminent).tint(.red).disabled(all.isEmpty || !mac.isEmpty && !understood)
            }
        }.padding(20).frame(width: 520).task { related = await s.suggestions() }
        .onChange(of: mac.count) { understood = false }
    }
    private func line(_ i: StorageInfo) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(nsImage: Icons.of(i.url.path)).resizable().frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(i.name).lineLimit(1).truncationMode(.middle)
                Text(i.facts.effect + ".").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !i.rule.isSystem, let w = i.rule.warning { Text(w + ".").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 6); Text(Fmt.bytes(i.bytes)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

struct BrewView: View {
    @State private var b = Brew.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if b.path == nil { Spacer(); Notice(text: "Homebrew is not installed.", icon: "shippingbox").frame(maxWidth: .infinity); Spacer() } else {
                HStack {
                    Text(b.busy ?? (b.checked == nil ? "Not checked yet" : b.packages.isEmpty ? "Everything is up to date" : "\(b.packages.count) updates")).font(.headline)
                    if b.busy != nil { ProgressView().controlSize(.small) }
                    Spacer()
                    Group { Button("Clean up") { Task { await b.cleanup() } }.help("Remove old versions and downloads"); Button("Check") { Task { await b.check(update: true) } }
                        Button("Update all") { Task { await b.upgrade(b.packages) } }.buttonStyle(.borderedProminent).disabled(b.packages.isEmpty) }.disabled(b.busy != nil)
                }
                if let e = b.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout) }
                List(b.packages) { p in
                    HStack {
                        Image(systemName: p.isCask ? "macwindow" : "terminal").foregroundStyle(.secondary).frame(width: 20); Text(p.name); Spacer()
                        Text("\(p.installed) → \(p.latest)").font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        if p.pinned { Text("Pinned").font(.caption).foregroundStyle(.secondary) } else { Button("Update") { Task { await b.upgrade([p]) } }.controlSize(.small).disabled(b.busy != nil) }
                    }
                }.scrollContentBackground(.hidden).card(14)
                if !b.log.isEmpty {
                    ScrollView { Text(b.log.suffix(200).joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                        .defaultScrollAnchor(.bottom).frame(height: 130).card(14)
                }
            }
        }.padding(20).task { if b.checked == nil { await b.check(update: false) } }
    }
}

import DevToolsCore
import SwiftUI

/// One place for "what takes up space" and "remove it": apps with their data, folders and caches.
struct StoragePage: View {
    @State private var s = StorageStore.shared
    @State private var search = ""
    @State private var confirm = false
    var body: some View {
        let rows = s.rows(search: search), biggest = rows.first?.bytes ?? 1
        VStack(alignment: .leading, spacing: 12) {
            summary
            HStack(spacing: 8) {
                Text(title).font(.headline)
                if s.filter == .safe { Button("Select all") { s.pickAllSafe() }.controlSize(.small) }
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
        .confirmationDialog("Move \(s.pickedRoots.count) items (\(Fmt.bytes(s.pickedBytes))) to the Trash?", isPresented: $confirm) {
            Button(s.warnings.isEmpty ? "Move to Trash" : "Move to Trash anyway", role: .destructive) { Task { await s.trash() } }
        } message: {
            let w = s.warnings
            Text((w.prefix(5) + (w.count > 5 ? ["And \(w.count - 5) more warnings."] : []) + ["You can put them back from the Trash."]).joined(separator: "\n"))
        }
    }
    private var title: String { switch s.filter { case .all: "Largest first"; case .safe: "Safe to clean"; case .kind(let k): k.rawValue } }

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
    private func choose(_ k: StorageKind) { s.filter = s.filter == .kind(k) ? .all : .kind(k) }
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
                Button("Move to Trash…") { confirm = true }.buttonStyle(.borderedProminent).disabled(s.moving || s.scanning)
            } else if !s.failures.isEmpty {
                Notice(text: "\(s.failures.count) items belong to an administrator. Finder will ask for your password.", icon: "lock")
                Button("Continue with Finder…") { Task { await s.trashWithFinder() } }.controlSize(.small).disabled(s.moving)
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting(s.failures) }.controlSize(.small)
            } else if let m = s.message { Notice(text: m) }
            else if s.denied > 0 {
                Notice(text: "\(s.denied) protected folders were not read.", icon: "lock")
                Button("Full Disk Access…") { Access.openSettings("Privacy_AllFiles") }.controlSize(.small)
            } else { Notice(text: "Tick an app to remove it with its data. Open a folder to see what is inside.") }
            if s.picked.isEmpty { Spacer(minLength: 0) }
        }.frame(minHeight: 24)
    }
}

private struct StorageLine: View {
    let row: StorageRow
    let biggest: UInt64
    @State private var s = StorageStore.shared
    @State private var hover = false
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
            if let w = row.rule.warning { Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).help(w).accessibilityLabel("Warning: \(w)") }
            if let t = row.tag { Text(t).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 7).padding(.vertical, 2).background(.quaternary, in: .capsule).fixedSize() }
            if s.loading.contains(row.id) { ProgressView().controlSize(.mini) }
            Spacer(minLength: 8)
            // Every bar uses the same scale, so length means size across the whole list.
            GeometryReader { g in
                Capsule().fill(row.kind.color).frame(width: max(3, g.size.width * min(1, Double(row.bytes) / Double(max(1, biggest)))), height: 8).frame(maxHeight: .infinity)
            }.frame(width: 190).help("\(row.kind.rawValue): \(Fmt.bytes(row.bytes))")
            Text(Fmt.bytes(row.bytes)).monospacedDigit().frame(width: 78, alignment: .trailing)
        }
        .padding(.leading, CGFloat(row.depth) * 22).padding(.horizontal, 6).frame(height: 38)
        .background(hover ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8)).contentShape(.rect)
        .onHover { hover = $0 }.onTapGesture { if row.expandable { s.toggle(row) } }
        .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) } }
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

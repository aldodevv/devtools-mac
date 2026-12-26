import SwiftUI

struct DevCleanupPage: View {
    @State private var d = DevCleanup.shared
    @State private var open: Set<String> = []
    @State private var confirm: Plan?
    struct Plan: Identifiable { let id = UUID(); let items: [DevItem], forGood: Bool }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Fmt.bytes(DevCleanup.total(d.cleanable))).font(.title2.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
                        Text("of builds, packages and caches that your tools make or download again").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if d.scanning { ProgressView().controlSize(.small); Button("Stop") { d.stop() } } else { Button("Scan again") { Task { await d.scan() } }.disabled(d.working) }
                    Button("Clean all…") { confirm = Plan(items: d.cleanable.sorted { $0.bytes > $1.bytes }, forGood: true) }.buttonStyle(.borderedProminent).disabled(d.scanning || d.working || d.cleanable.isEmpty)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !d.projects.isEmpty {
                        Card { header(DevItem.Group.project.rawValue, d.projects.flatMap(\.items)); ForEach(d.projects) { project($0) } }
                    }
                    ForEach([DevItem.Group.cache, .sdk], id: \.self) { g in
                        let l = d.others.filter { $0.group == g }
                        if !l.isEmpty { Card { header(g.rawValue, l); if g == .sdk { Notice(text: "Not part of Clean all, because these can hold data or still be needed.") }; ForEach(l) { line($0, title: $0.title) } } }
                    }
                    if d.items.isEmpty { Notice(text: d.scanning ? "Looking through your projects…" : "Nothing to clean.", icon: d.scanning ? "magnifyingglass" : "checkmark.circle").frame(maxWidth: .infinity).padding(40) }
                }
            }
            HStack {
                if !d.picked.isEmpty {
                    Text("\(d.pickedItems.count) selected, \(Fmt.bytes(DevCleanup.total(d.pickedItems)))").fontWeight(.medium).monospacedDigit(); Button("Clear") { d.picked = [] }.buttonStyle(.link)
                }
                if let m = d.message { Notice(text: m) } else if d.picked.isEmpty { Notice(text: "Tick what should go. Your own code is never listed.") }
                Spacer()
                if d.working { ProgressView().controlSize(.small) }
                if !d.picked.isEmpty {
                    Button("Delete Now…", role: .destructive) { confirm = Plan(items: d.pickedItems, forGood: true) }.disabled(d.working || d.scanning)
                    Button("Move to Trash…") { confirm = Plan(items: d.pickedItems, forGood: false) }.buttonStyle(.borderedProminent).disabled(d.working || d.scanning)
                }
            }.frame(minHeight: 24)
        }.padding(20).task { if !d.scanned { await d.scan() } }.sheet(item: $confirm) { p in sheet(p) }
    }
    private func header(_ t: String, _ l: [DevItem]) -> some View {
        let all = l.allSatisfy { d.picked.contains($0.id) }
        return HStack { Text(t).font(.headline); Text(Fmt.bytes(DevCleanup.total(l))).foregroundStyle(.secondary).monospacedDigit(); Spacer(); Button(all ? "Select none" : "Select all") { d.pick(l, !all) }.controlSize(.small) }
    }
    private func project(_ p: DevProject) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Toggle(p.name, isOn: Binding(get: { d.isPicked(p) }, set: { d.pick(p.items, $0) })).labelsHidden().toggleStyle(.checkbox)
                Button { if open.remove(p.id) == nil { open.insert(p.id) } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(open.contains(p.id) ? 90 : 0)).frame(width: 14)
                        VStack(alignment: .leading, spacing: 0) { Text(p.name).lineLimit(1); Text(p.path.replacingOccurrences(of: URL.homeDirectory.path, with: "~")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                        Spacer()
                        if let c = p.changed, c > .distantPast { Text("Changed \(c.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary) }
                        Text(Fmt.bytes(p.bytes)).monospacedDigit().frame(width: 80, alignment: .trailing)
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
            }.frame(minHeight: 34)
            if open.contains(p.id) { ForEach(p.items) { i in line(i, title: String(i.id.dropFirst(p.path.count + 1))).padding(.leading, 30) } }
        }
    }
    private func line(_ i: DevItem, title: String) -> some View {
        HStack(spacing: 8) {
            Toggle(title, isOn: Binding(get: { d.picked.contains(i.id) }, set: { d.pick([i], $0) })).labelsHidden().toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(i.group == .project ? "\(i.title). \(i.note)" : i.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let w = i.warning { Text(w).font(.caption).foregroundStyle(.orange).lineLimit(1) }
            }
            Spacer(); Text(Fmt.bytes(i.bytes)).monospacedDigit().foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
            if i.simulator == nil { Button("Show in Finder", systemImage: "magnifyingglass") { NSWorkspace.shared.activateFileViewerSelecting([i.url]) }.labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary) }
        }.frame(minHeight: 34)
    }
    private func sheet(_ p: Plan) -> some View {
        let sims = p.items.filter { $0.simulator != nil }, risky = p.items.filter { $0.warning != nil }
        return VStack(alignment: .leading, spacing: 14) {
            Text("\(p.forGood ? "Delete" : "Move") \(p.items.count) \(p.items.count == 1 ? "item" : "items") (\(Fmt.bytes(DevCleanup.total(p.items))))\(p.forGood ? " for good?" : " to the Trash?")").font(.title3.weight(.semibold))
            ScrollView { VStack(alignment: .leading, spacing: 6) { ForEach(p.items.prefix(80)) { i in HStack { Text(i.owner).lineLimit(1); Text(i.title).foregroundStyle(.secondary).lineLimit(1); Spacer(); Text(Fmt.bytes(i.bytes)).monospacedDigit().foregroundStyle(.secondary) }.font(.callout) }; if p.items.count > 80 { Notice(text: "And \(p.items.count - 80) more.") } } }.frame(maxHeight: 240)
            ForEach(risky.prefix(5)) { i in Label("\(i.title): \(i.warning ?? "")", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            if !p.forGood, !sims.isEmpty { Label("Simulators have no Trash. They are erased at once.", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            Notice(text: "Stop running builds and dev servers first. The next build takes longer and needs internet.")
            HStack {
                Text(p.forGood ? "This cannot be undone." : "You can put folders back from the Trash.").font(.callout).foregroundStyle(p.forGood ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)); Spacer()
                Button("Cancel", role: .cancel) { confirm = nil }.keyboardShortcut(.cancelAction)
                Button(p.forGood ? "Delete Now" : "Move to Trash", role: .destructive) { confirm = nil; Task { await d.clean(p.items, forGood: p.forGood) } }.buttonStyle(.borderedProminent).tint(.red)
            }
        }.padding(20).frame(width: 540)
    }
}

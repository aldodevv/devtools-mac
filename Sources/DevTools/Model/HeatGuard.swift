import AppKit
import DevToolsCore
import Observation

/// Says when the Mac is hot and which app causes it. It only warns and never touches an app.
@MainActor @Observable
final class HeatGuard {
    static let shared = HeatGuard()
    struct Culprit: Equatable, Sendable { let app: String, share: Double }
    struct Alert: Equatable { let temp: Double, apps: [Culprit]; var rpm: Double? = nil }
    var limit: Double = UserDefaults.standard.object(forKey: "heat.limit") as? Double ?? 85 { didSet { UserDefaults.standard.set(limit, forKey: "heat.limit") } }
    private(set) var alert: Alert?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var quietUntil = Date.distantPast
    @ObservationIgnored private var measuring = false

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { HeatGuard.shared.check() } }
        t.tolerance = 8; RunLoop.main.add(t, forMode: .common); timer = t
    }
    func stop() { timer?.invalidate(); timer = nil; close() }

    /// Reading the temperature is cheap. Apps are only measured once it is really hot.
    private func check() {
        guard !measuring else { return }
        measuring = true
        Task {
            defer { measuring = false }
            guard let t = await Sampler.shared.reader.temperature() else { return }
            // Also while the warning is quiet: the fan must do its work either way.
            if Features.shared.has(.fans), t >= FanController.shared.above { FanController.shared.ensure(cpu: t, fan: await Sampler.shared.reader.fans().first) }
            guard t >= limit, alert == nil, .now > quietUntil else { return }
            let apps = await Self.culprits(seconds: 10)
            guard timer != nil, let again = await Sampler.shared.reader.temperature(), again >= limit - 2 else { return }
            alert = Alert(temp: max(t, again), apps: apps, rpm: await Sampler.shared.reader.fans().first?.rpm); quietUntil = .now.addingTimeInterval(900)
            HeatPanel.show()
        }
    }
    /// The apps that used the most energy in the next few seconds, with their part of the total.
    nonisolated static func culprits(seconds: Double) async -> [Culprit] {
        await Task.detached(priority: .utility) {
            let r = ProcReader(); _ = r.sample(); try? await Task.sleep(for: .seconds(seconds))
            let j = r.sample().joules, all = j.values.reduce(0, +)
            guard all > 0 else { return [] }
            return j.sorted { $0.value > $1.value }.prefix(3).map { Culprit(app: $0.key, share: $0.value / all * 100) }.filter { $0.share >= 8 }
        }.value
    }
    func close(quiet hours: Double = 0) { if hours > 0 { quietUntil = .now.addingTimeInterval(hours * 3600) }; alert = nil; HeatPanel.close() }
    #if DEBUG
    func debugAlert(_ a: Alert) { alert = a }
    #endif
}

@MainActor
enum HeatPanel {
    private static var panel: NSPanel?, hide: DispatchWorkItem?
    static func show() {
        close()
        let v = NSHostingView(rootView: HeatView()), z = v.fittingSize, s = NSScreen.main?.visibleFrame ?? .zero
        let p = NSPanel(contentRect: CGRect(x: s.midX - z.width / 2, y: s.maxY - z.height - (BatteryGuard.shared.alert == nil ? 14 : 210), width: z.width, height: z.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.isReleasedWhenClosed = false; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.contentView = v
        p.orderFrontRegardless(); panel = p
        let w = DispatchWorkItem { MainActor.assumeIsolated { HeatGuard.shared.close() } }
        hide = w; DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: w)
    }
    static func close() { hide?.cancel(); hide = nil; let p = panel; panel = nil; p?.orderOut(nil); p?.contentView = nil }
}

import SwiftUI
struct HeatView: View {
    @State private var g = HeatGuard.shared
    var body: some View {
        if let a = g.alert {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "thermometer.high").font(.system(size: 28)).foregroundStyle(.orange).frame(width: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your Mac is hot, \(Int(a.temp))°").font(.headline)
                        Text(a.apps.first.map { "Mostly from \(EnergyTracker.name($0.app))." } ?? "No single app stands out.").foregroundStyle(.secondary)
                    }
                }
                ForEach(a.apps, id: \.app) { c in
                    HStack(spacing: 10) { Image(nsImage: Icons.of(c.app)).resizable().frame(width: 22, height: 22); Text(EnergyTracker.name(c.app)).lineLimit(1).frame(width: 150, alignment: .leading); Meter(value: c.share / 100, height: 6); Text(Fmt.pct(c.share)).monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing) }
                }
                HStack {
                    Text(a.rpm.map { $0 < 1 ? "Fan off. No app is stopped." : "Fan at \(Int($0)) rpm. No app is stopped." } ?? "No app is stopped.").font(.callout).foregroundStyle(.secondary); Spacer()
                    Button("Quiet for 1 hour") { g.close(quiet: 1) }; Button("OK") { g.close() }.buttonStyle(.borderedProminent)
                }
            }.padding(18).frame(width: 450).panelGlass(24).fixedSize().padding(10)
        }
    }
}

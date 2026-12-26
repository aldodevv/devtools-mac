import AppKit
import Observation
import SwiftUI

/// Screenshots and recordings made by macOS's own screencapture tool, so nothing heavy is part of DevTools.
@MainActor @Observable
final class Capture {
    static let shared = Capture()
    struct Options: Codable, Equatable { var folder = URL.homeDirectory.appending(path: "Pictures/DevTools").path, copy = true, save = true, shadow = true, mic = false, system = false, clicks = false }
    enum Shot { case area, window, screen }
    var options: Options = UserDefaults.standard.json("capture", Options.self) ?? Options() { didSet { UserDefaults.standard.setJSON(options, "capture") } }
    private(set) var started: Date?
    private(set) var files: [URL] = []
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var item: NSStatusItem?
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private let handler = Handler()
    var recording: Bool { started != nil }

    private func allowed() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess(); HUD.show("Allow Screen Recording for DevTools", "lock"); return false
    }
    private func target(_ kind: String, _ ext: String) -> URL? {
        let d = URL(filePath: options.folder)
        do { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) } catch { HUD.show("Cannot save to that folder", "folder.badge.questionmark"); return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return d.appending(path: "\(kind) \(f.string(from: .now)).\(ext)")
    }

    func shoot(_ s: Shot) {
        guard allowed() else { return }
        // The panel or window that was clicked should not be in the picture.
        MenuPanel.close()
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            let tmp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png"); defer { try? FileManager.default.removeItem(at: tmp) }
            var a: [String] = switch s { case .area: ["-i"]; case .window: ["-i", "-w"]; case .screen: ["-m"] }
            if !options.shadow { a.append("-o") }
            await Shell.run("/usr/sbin/screencapture", a + [tmp.path])
            guard let d = try? Data(contentsOf: tmp), !d.isEmpty else { return } // cancelled with Esc
            var saved = false
            if options.save, let u = target("Screenshot", "png") { saved = (try? d.write(to: u)) != nil }
            if options.copy || !options.save { NSPasteboard.general.clearContents(); NSPasteboard.general.setData(d, forType: .png) }
            HUD.show(saved ? options.copy ? "Saved and copied" : "Saved" : "Copied", "camera"); refresh()
        }
    }
    func toggleRecording(area: Bool = false) { recording ? stop() : area ? RegionPicker.show { Capture.shared.record($0) } : record(nil) }
    /// `region` is measured from the top left of the main display.
    func record(_ region: CGRect?) {
        guard !recording, allowed(), let u = target("Recording", "mov") else { return }
        MenuPanel.close()
        var a = ["-v", "-x"]
        if let r = region { a.append("-R\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))") }
        if options.mic { a.append("-g") }; if options.system { a.append("-A") }; if options.clicks { a.append("-k") }
        let p = Process(); p.executableURL = URL(filePath: "/usr/sbin/screencapture"); p.arguments = a + [u.path]
        p.standardInput = Pipe(); p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { _ in DispatchQueue.main.async { MainActor.assumeIsolated { Capture.shared.ended(u) } } }
        do { try p.run() } catch { return HUD.show("Could not start recording", "exclamationmark.triangle") }
        process = p; started = .now; showItem()
    }
    func stop() { process?.interrupt() }
    /// Used when DevTools quits, so the file is still finished.
    func finish() { if let p = process, p.isRunning { p.interrupt(); p.waitUntilExit() } }
    private func ended(_ u: URL) {
        process = nil; started = nil; tick?.invalidate(); tick = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }; item = nil
        FileManager.default.fileExists(atPath: u.path) ? HUD.show("Recording saved", "record.circle") : HUD.show("Nothing was recorded. Check Screen Recording access", "exclamationmark.triangle")
        refresh()
    }
    private func showItem() {
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength); item = i
        i.button?.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording"); i.button?.imagePosition = .imageLeading; i.button?.contentTintColor = .systemRed
        i.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium); i.button?.toolTip = "Stop recording"
        i.button?.target = handler; i.button?.action = #selector(Handler.stop); i.button?.title = " 0:00"
        let t = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { let c = Capture.shared; if let s = c.started { let n = Int(Date.now.timeIntervalSince(s)); c.item?.button?.title = String(format: " %d:%02d", n / 60, n % 60) } } }
        RunLoop.main.add(t, forMode: .common); tick = t
    }
    @MainActor final class Handler: NSObject { @objc func stop() { Capture.shared.stop() } }

    func refresh() {
        let l = (try? FileManager.default.contentsOfDirectory(at: URL(filePath: options.folder), includingPropertiesForKeys: [.creationDateKey])) ?? []
        files = l.filter { ["png", "mov"].contains($0.pathExtension) && ($0.lastPathComponent.hasPrefix("Screenshot ") || $0.lastPathComponent.hasPrefix("Recording ")) }
            .sorted { $0.lastPathComponent.split(separator: " ", maxSplits: 1).last! > $1.lastPathComponent.split(separator: " ", maxSplits: 1).last! }.prefix(8).map { $0 }
    }
    func chooseFolder() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        if p.runModal() == .OK, let u = p.url { options.folder = u.path; refresh() }
    }
}

/// Drag to choose what to record. Esc cancels.
@MainActor
enum RegionPicker {
    private static var window: NSWindow?
    static func show(_ done: @escaping (CGRect) -> Void) {
        guard let s = NSScreen.screens.first else { return }
        close()
        MenuPanel.close()
        let w = PickerWindow(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .screenSaver; w.isOpaque = false; w.backgroundColor = .clear; w.isReleasedWhenClosed = false; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.cancel = { close() }
        w.contentView = NSHostingView(rootView: RegionView { r in close(); if r.width > 20, r.height > 20 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { done(r) } } })
        window = w; NSApp.activate(); w.orderFrontRegardless(); w.makeKey()
    }
    #if DEBUG
    static func debugState() -> String { "window \(window != nil) visible \(window?.isVisible ?? false) frame \(window?.frame ?? .zero) alpha \(window?.alphaValue ?? -1) onActive \(NSApp.isActive)" }
    static func debugClose() { close() }
    #endif
    private static func close() { let w = window; window = nil; w?.orderOut(nil); w?.contentView = nil }
    private final class PickerWindow: NSWindow { var cancel: () -> Void = {}; override var canBecomeKey: Bool { true }; override func cancelOperation(_ s: Any?) { cancel() }; override func keyDown(with e: NSEvent) { if e.keyCode == 53 { cancel() } } }
}
private struct RegionView: View {
    let done: (CGRect) -> Void
    @State private var rect: CGRect?
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.35).overlay(alignment: .topLeading) { if let r = rect { Rectangle().frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).blendMode(.destinationOut) } }.compositingGroup()
            if let r = rect { Rectangle().strokeBorder(.white, lineWidth: 1.5).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY); Text(verbatim: "\(Int(r.width)) × \(Int(r.height))").font(.callout.monospacedDigit()).padding(6).background(.black.opacity(0.7), in: .rect(cornerRadius: 6)).foregroundStyle(.white).offset(x: r.minX, y: max(0, r.minY - 34)) }
            else { Text("Drag over the part to record. Esc cancels.").font(.title3).foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }.contentShape(.rect).ignoresSafeArea()
        .gesture(DragGesture(minimumDistance: 1).onChanged { v in rect = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y), width: abs(v.translation.width), height: abs(v.translation.height)) }.onEnded { _ in done(rect ?? .zero) })
    }
}

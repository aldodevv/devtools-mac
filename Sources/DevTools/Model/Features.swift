import AppKit
import Observation

enum Feature: String, CaseIterable, Identifiable {
    case island, clipboard, cleanLinks, energy, batteryGuard
    case invertScroll, sideButtons, debounce, quitGuard, snippets
    case windowKeys, switcher, bluetooth, heatGuard
    var id: String { rawValue }

    var title: String {
        switch self {
        case .island: "Dynamic Island"
        case .clipboard: "Clipboard history"
        case .cleanLinks: "Clean copied links"
        case .energy: "Battery use by app"
        case .batteryGuard: "Warn about apps that drain the battery"
        case .invertScroll: "Invert mouse wheel"
        case .sideButtons: "Side buttons go back and forward"
        case .debounce: "Ignore double key presses"
        case .quitGuard: "Press ⌘Q twice to quit"
        case .snippets: "Text snippets"
        case .windowKeys: "Window shortcuts"
        case .switcher: "Window switcher"
        case .bluetooth: "Turn Bluetooth off automatically"
        case .heatGuard: "Warn when the Mac gets hot"
        }
    }
    /// The page it belongs to. Removing that page also stops the feature.
    var page: Page {
        switch self {
        case .island: .island
        case .clipboard, .cleanLinks: .clipboard
        case .energy, .batteryGuard: .battery
        case .invertScroll, .sideButtons: .mouse
        case .debounce, .quitGuard, .snippets: .keyboard
        case .windowKeys: .layout
        case .switcher: .switcher
        case .bluetooth: .bluetooth
        case .heatGuard: .fans
        }
    }
    /// Features that change what the mouse and keyboard do stay off until asked for.
    var defaultOn: Bool { [.island, .clipboard, .energy, .batteryGuard, .switcher, .heatGuard].contains(self) }
    var needsAccessibility: Bool {
        [.invertScroll, .sideButtons, .debounce, .quitGuard, .snippets, .windowKeys, .switcher].contains(self)
    }
}

/// Which parts are installed, and which switches inside them are on. Nothing outside this list starts any work.
@MainActor @Observable
final class Features {
    static let shared = Features()
    private(set) var installed: Set<Page>
    private var on: Set<Feature> = []
    @ObservationIgnored var changed: (Feature) -> Void = { _ in }
    static let starter: Set<Page> = [.battery, .storage, .apps, .clipboard, .tools]

    private init() {
        let d = UserDefaults.standard
        if let saved = d.stringArray(forKey: "installed") { installed = Set(saved.compactMap(Page.init)) }
        // Before parts could be installed one by one, all of these were there.
        else if d.bool(forKey: "launched") { installed = [.fans, .battery, .processes, .island, .layout, .keyboard, .mouse, .clipboard, .ocr, .tools, .storage, .homebrew] }
        else { installed = Self.starter }
        for f in Feature.allCases {
            let saved = d.object(forKey: "feature.\(f.rawValue)") as? Bool
            var initial = f.defaultOn
            // Two apps drawing over the same notch, or answering the same keys, would fight.
            if [.island, .switcher].contains(f), saved == nil, Self.vorssaintRunning { initial = false }
            if saved ?? initial { on.insert(f) }
        }
        // Parts that were split off, or came with 0.3, follow the part they grew out of.
        if !d.bool(forKey: "parts.3") {
            d.set(true, forKey: "parts.3")
            if d.bool(forKey: "launched") {
                for (old, new) in [(Page.storage, [Page.apps, .devclean]), (.processes, [.ports]), (.tools, [.capture, .modes])] where installed.contains(old) { installed.formUnion(new) }
                store()
            }
        }
    }
    static var vorssaintRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.vorssaint.utils").isEmpty }

    func has(_ p: Page) -> Bool { !p.optional || installed.contains(p) }

    subscript(_ f: Feature) -> Bool {
        get { on.contains(f) && has(f.page) }
        set {
            guard newValue != on.contains(f) else { return }
            if newValue { on.insert(f) } else { on.remove(f) }
            UserDefaults.standard.set(newValue, forKey: "feature.\(f.rawValue)")
            if newValue, f.needsAccessibility { Access.requestAccessibility() }
            changed(f)
        }
    }

    #if DEBUG
    /// For renders only: shows a page without starting or saving anything.
    func debugShow(_ p: Page) { installed.insert(p) }
    #endif
    func install(_ p: Page) {
        guard p.optional, installed.insert(p).inserted else { return }
        store()
        Feature.allCases.filter { $0.page == p && on.contains($0) }.forEach { if $0.needsAccessibility { Access.requestAccessibility() }; changed($0) }
        HotKeys.shared.update(); if p == .modes { Modes.shared.updateMenu() }; if p == .fans { FanController.shared.resume() }
    }
    func remove(_ p: Page) {
        guard installed.contains(p) else { return }
        installed.remove(p); store()
        Feature.allCases.filter { $0.page == p }.forEach(changed)
        HotKeys.shared.update()
        p.cleanUp()
    }
    private func store() { UserDefaults.standard.set(installed.map(\.rawValue).sorted(), forKey: "installed") }
}

@MainActor
enum Access {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static func requestAccessibility() {
        guard !accessibility else { return }
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    static func openSettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

extension UserDefaults {
    func json<T: Decodable>(_ key: String, _ type: T.Type) -> T? { data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    func setJSON<T: Encodable>(_ value: T, _ key: String) { set(try? JSONEncoder().encode(value), forKey: key) }
}

enum Fmt {
    static func bytes(_ n: some BinaryInteger) -> String { Int64(clamping: n).formatted(.byteCount(style: .file)) }
    static func num(_ n: Double, _ digits: Int = 0) -> String { n.formatted(.number.precision(.fractionLength(digits))) }
    static func rate(_ n: Double) -> String { Fmt.bytes(Int64(n)) + "/s" }
    static func pct(_ n: Double) -> String { "\(Int(n.rounded()))%" }
}

enum Shell {
    struct Result: Sendable { let status: Int32, output: String; var ok: Bool { status == 0 } }

    /// Runs a tool without a shell. `onLine` receives output while it runs.
    @discardableResult
    static func run(_ path: String, _ args: [String], env: [String: String] = [:], mergeErrors: Bool = false, timeout: Double? = nil,
                    onLine: (@Sendable (String) -> Void)? = nil) async -> Result {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(filePath: path); p.arguments = args
                p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
                p.standardInput = FileHandle.nullDevice
                p.standardOutput = pipe; p.standardError = mergeErrors ? pipe : FileHandle.nullDevice
                do { try p.run() } catch { return cont.resume(returning: Result(status: -1, output: error.localizedDescription)) }
                if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } } }
                var all = Data(), pending = Data()
                while case let d = pipe.fileHandleForReading.availableData, !d.isEmpty {
                    all.append(d)
                    guard let onLine else { continue }
                    pending.append(d)
                    while let nl = pending.firstIndex(of: 10) {
                        onLine(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
                        pending.removeSubrange(pending.startIndex...nl)
                    }
                }
                p.waitUntilExit()
                cont.resume(returning: Result(status: p.terminationStatus, output: String(decoding: all, as: UTF8.self)))
            }
        }
    }
    @discardableResult
    static func script(_ source: String) async -> Result { await run("/usr/bin/osascript", ["-e", source], mergeErrors: true) }
}

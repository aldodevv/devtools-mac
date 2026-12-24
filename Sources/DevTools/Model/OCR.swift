import AppKit
import Observation
import UniformTypeIdentifiers
import Vision

@MainActor @Observable
final class OCR {
    static let shared = OCR()
    struct Options: Codable, Equatable, Sendable { var language = "auto", fast = false, joinLines = false, codes = true }
    var options: Options = UserDefaults.standard.json("ocr", Options.self) ?? Options() { didSet { UserDefaults.standard.setJSON(options, "ocr") } }
    /// Kept in memory only.
    var text = ""
    private(set) var working = false
    static let languages: [String] = { let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; return (try? r.supportedRecognitionLanguages()) ?? ["en-US"] }()
    static func name(_ code: String) -> String { code == "auto" ? "Automatic" : Locale.current.localizedString(forIdentifier: code) ?? code }

    nonisolated static func read(_ image: CGImage, _ o: Options) -> String {
        let t = VNRecognizeTextRequest(), q = VNDetectBarcodesRequest()
        t.recognitionLevel = o.fast ? .fast : .accurate
        if o.language == "auto" { t.automaticallyDetectsLanguage = true } else { t.recognitionLanguages = [o.language, "en-US"] }
        try? VNImageRequestHandler(cgImage: image).perform(o.codes ? [t, q] : [t])
        let codes = o.codes ? (q.results ?? []).compactMap(\.payloadStringValue) : []
        let lines = (t.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return codes.isEmpty ? lines.joined(separator: o.joinLines ? " " : "\n") : codes.joined(separator: "\n")
    }
    nonisolated static func load(_ url: URL) -> CGImage? { CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }

    private func run(_ make: @escaping @Sendable () -> CGImage?) async {
        working = true; defer { working = false }
        let o = options
        let r = await Task.detached { make().map { Self.read($0, o) } }.value
        guard let r else { return HUD.show("This is not an image", "photo") }
        guard !r.isEmpty else { return HUD.show("No text found", "text.viewfinder") }
        text = r
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r, forType: .string)
        HUD.show("Text copied", "text.viewfinder")
    }
    func fromScreen() {
        guard !working else { return }
        Task {
            let f = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: f) }
            await Shell.run("/usr/sbin/screencapture", ["-i", "-x", f.path])
            guard FileManager.default.fileExists(atPath: f.path) else { return } // cancelled with Esc
            await run { Self.load(f) }
        }
    }
    func fromClipboard() {
        let pb = NSPasteboard.general
        if let u = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first { return fromFile(u) }
        guard let d = pb.data(forType: .png) ?? pb.data(forType: .tiff) else { return HUD.show("No image on the clipboard", "photo") }
        Task { await run { CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } } }
    }
    func fromFile(_ u: URL) { Task { await run { Self.load(u) } } }
    func choose() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.image]
        if p.runModal() == .OK, let u = p.url { fromFile(u) }
    }
}

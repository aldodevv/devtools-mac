// Runs together with ToolMark.swift, see build.sh.
import AppKit
let out = URL(filePath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (pt, scale) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let px = pt * scale, s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); let c = NSGraphicsContext(bitmapImageRep: rep)!; NSGraphicsContext.current = c
    let box = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8), shape = NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(starting: NSColor(srgbRed: 0.24, green: 0.27, blue: 0.33, alpha: 1), ending: NSColor(srgbRed: 0.07, green: 0.08, blue: 0.11, alpha: 1))!.draw(in: shape, angle: -90)
    let k: CGFloat = px <= 32 ? 0.62 : 0.54, m = ToolMark.outline(in: NSRect(x: s * (1 - k) / 2, y: s * (1 - k) / 2, width: s * k, height: s * k)), g = c.cgContext
    g.addPath(m.path); g.setStrokeColor(.white); g.setLineWidth(m.width * (px <= 32 ? 1.15 : 1)); g.setLineJoin(.round); g.setLineCap(.round); g.strokePath()
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appending(path: "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
}

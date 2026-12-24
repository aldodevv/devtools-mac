import CoreGraphics

/// The DevTools mark: two crossed open wrenches, drawn as outlines. Used for the app icon and the menu bar.
public enum ToolMark {
    /// Center lines of the outline inside `rect`, and the line width that belongs to that size.
    public static func outline(in rect: CGRect) -> (path: CGPath, width: CGFloat) {
        let u = min(rect.width, rect.height) / 24, line: CGFloat = 1.45
        func wrench(_ angle: CGFloat) -> CGPath {
            var p: CGPath = CGPath(rect: CGRect(x: -1.8, y: -10, width: 3.6, height: 20), transform: nil)
            for side in [CGFloat(1), -1] {
                p = p.union(CGPath(ellipseIn: CGRect(x: -4.7, y: side * 10.6 - 4.7, width: 9.4, height: 9.4), transform: nil))
                // The jaw: pointed at the bottom, then straight to the outside.
                let jaw = CGMutablePath(), w: CGFloat = 2.1
                jaw.addLines(between: [CGPoint(x: 0, y: 8.9), CGPoint(x: w, y: 8.9 + w), CGPoint(x: w, y: 20), CGPoint(x: -w, y: 20), CGPoint(x: -w, y: 8.9 + w)].map { CGPoint(x: $0.x, y: $0.y * side) })
                jaw.closeSubpath()
                p = p.subtracting(jaw)
            }
            var t = CGAffineTransform(rotationAngle: angle)
            return p.copy(using: &t)!
        }
        let front = wrench(-.pi / 4)
        // The back wrench stops at the front one, so the crossing stays readable at small sizes.
        let back = wrench(.pi / 4).subtracting(front)
        let both = CGMutablePath(); both.addPath(front); both.addPath(back)
        var t = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: u * 0.9, y: u * 0.9)
        return (both.copy(using: &t)!, line * u)
    }
}

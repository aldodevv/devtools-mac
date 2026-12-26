import Foundation

public enum AppID {
    public static let app = "com.aldodevv.devtools"
    public static let fanHelper = "com.aldodevv.devtools.fan"
}

public struct FanPoint: Codable, Equatable, Sendable {
    public var temp: Double, percent: Double
    public init(_ temp: Double, _ percent: Double) { self.temp = temp; self.percent = percent }
}

public enum FanMode: Codable, Equatable, Sendable {
    case automatic
    case manual(percent: Double)
    case curve([FanPoint])
    /// macOS decides until the CPU reaches `above`. Then the fan runs at `percent` or faster until it is cool again.
    case cool(above: Double, percent: Double)
}

/// Decides when "cool" takes over. Two warm readings start it, so a short spike does not. It ends well below the start, so it does not flutter.
public struct CoolGate: Sendable {
    public static let drop = 8.0, minimum = 60.0
    public private(set) var on = false
    private var warm = 0, since = 0.0
    public init() {}
    public mutating func update(average: Double, smooth: Double, hottest: Double, above: Double, now: Double) -> Bool {
        if on {
            if smooth <= above - Self.drop, hottest < FanPolicy.emergency, now - since >= Self.minimum { on = false; warm = 0 }
        } else {
            warm = average >= above ? warm + 1 : 0
            if warm >= 2 || hottest >= FanPolicy.emergency { on = true; since = now }
        }
        return on
    }
}

public enum FanPolicy {
    /// At or above this hottest-sensor reading the fan always goes to full speed.
    public static let emergency = 100.0
    public static let defaultCurve = [FanPoint(50, 0), FanPoint(65, 25), FanPoint(78, 60), FanPoint(90, 100)]

    /// nil means "leave it to macOS". The result never leaves the hardware's own range.
    public static func targetRPM(mode: FanMode, average: Double, hottest: Double, min: Double, max: Double) -> Double? {
        guard max > min, min > 0 else { return nil }
        let percent: Double
        switch mode {
        case .automatic: return nil
        case .manual(let p): percent = p
        case .curve(let points):
            guard !points.isEmpty else { return nil }
            percent = interpolate(points, at: average)
        case .cool(let above, let p):
            // Still climbing: go up to full speed within the next 12 degrees.
            percent = interpolate([FanPoint(above, p), FanPoint(above + 12, 100)], at: average)
        }
        if hottest >= emergency { return max }
        guard percent.isFinite else { return nil }
        return min + (max - min) * Swift.min(100, Swift.max(0, percent)) / 100
    }

    public static func interpolate(_ points: [FanPoint], at t: Double) -> Double {
        let p = points.sorted { $0.temp < $1.temp }
        guard let first = p.first, let last = p.last else { return 0 }
        if t <= first.temp { return first.percent }
        if t >= last.temp { return last.percent }
        for (a, b) in zip(p, p.dropFirst()) where t <= b.temp {
            let span = b.temp - a.temp
            return span <= 0 ? b.percent : a.percent + (b.percent - a.percent) * (t - a.temp) / span
        }
        return last.percent
    }
}

@objc public protocol FanHelperProtocol {
    /// JSON-encoded FanMode. Replies nil on success, otherwise a message.
    func apply(_ mode: Data, reply: @escaping (String?) -> Void)
}

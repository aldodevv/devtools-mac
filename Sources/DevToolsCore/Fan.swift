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

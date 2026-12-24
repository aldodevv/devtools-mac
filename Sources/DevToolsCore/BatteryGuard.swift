import Foundation

/// Decides which app deserves a warning. It only looks at numbers, so it can be tested without a battery.
public struct BatteryGuardPolicy: Sendable {
    public enum Verdict: Equatable, Sendable { case fine, warn(app: String, percentPerHour: Double) }
    /// Percent of a full battery per hour that one app may use.
    public var limit: Double
    /// A short peak is normal. Only this many passes in a row count.
    public var passes: Int
    private var streak: [String: (count: Int, sum: Double)] = [:]
    /// Apps the user accepted, until the next charge.
    public private(set) var accepted: Set<String> = []
    public var always: Set<String> = []

    public init(limit: Double = 4, passes: Int = 3) { self.limit = limit; self.passes = passes }

    public mutating func accept(_ app: String) { accepted.insert(app); streak[app] = nil }
    /// Plugging in starts a clean slate.
    public mutating func charged() { accepted = []; streak = [:] }
    public mutating func forget(_ app: String) { streak[app] = nil }

    public mutating func check(joules: [String: Double], seconds: Double, capacityJoules: Double) -> Verdict {
        guard seconds > 0, capacityJoules > 0 else { return .fine }
        var next: [String: (count: Int, sum: Double)] = [:], worst: (String, Double)?
        for (app, j) in joules where !accepted.contains(app) && !always.contains(app) {
            let rate = j / seconds * 3600 / capacityJoules * 100
            guard rate >= limit else { continue }
            let old = streak[app] ?? (0, 0), now = (count: old.count + 1, sum: old.sum + rate)
            next[app] = now
            let mean = now.sum / Double(now.count)
            if now.count >= passes, mean > worst?.1 ?? 0 { worst = (app, mean) }
        }
        streak = next
        return worst.map { .warn(app: $0.0, percentPerHour: $0.1) } ?? .fine
    }
}

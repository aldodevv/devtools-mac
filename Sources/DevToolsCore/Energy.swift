import Foundation

public struct EnergyShare: Identifiable, Equatable, Sendable {
    public var id: String { key }
    public let key: String, joules: Double, percent: Double
}

public enum EnergyScope {
    public static let macOS = "macOS"
    /// Background parts of macOS are one row. Apps like Safari or Mail stay separate.
    public static func isSystem(_ path: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/usr/lib/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) } && !path.contains("/System/Applications/")
    }
}

/// Energy per app in hourly buckets, kept for a day.
public struct EnergyLedger: Codable, Sendable {
    struct Bucket: Codable, Sendable { var hour: Int; var onBattery: [String: Double] = [:]; var onPower: [String: Double] = [:] }
    var buckets: [Bucket] = []
    public init() {}

    public mutating func add(_ joules: [String: Double], onBattery: Bool, at date: Date = .now) {
        let hour = Int(date.timeIntervalSince1970 / 3600)
        if buckets.last?.hour != hour { buckets.append(Bucket(hour: hour)) }
        buckets.removeAll { $0.hour <= hour - 24 }
        let i = buckets.count - 1
        for (k, v) in joules where v > 0 {
            if onBattery { buckets[i].onBattery[k, default: 0] += v } else { buckets[i].onPower[k, default: 0] += v }
        }
    }

    /// `system` picks one side: only macOS services (true), or apps with all services as one row (false).
    public func shares(hours: Int, batteryOnly: Bool, system: Bool = false, now: Date = .now) -> [EnergyShare] {
        let first = Int(now.timeIntervalSince1970 / 3600) - hours + 1
        var sum: [String: Double] = [:]
        for b in buckets where b.hour >= first {
            sum.merge(b.onBattery, uniquingKeysWith: +)
            if !batteryOnly { sum.merge(b.onPower, uniquingKeysWith: +) }
        }
        let total = sum.values.reduce(0, +)
        guard total > 0 else { return [] }
        var rows: [String: Double] = [:]
        for (k, v) in sum {
            if system { if EnergyScope.isSystem(k) { rows[k] = v } }
            else { rows[EnergyScope.isSystem(k) ? EnergyScope.macOS : k, default: 0] += v }
        }
        return rows.map { EnergyShare(key: $0.key, joules: $0.value, percent: $0.value / total * 100) }
            .sorted { ($0.joules, $1.key) > ($1.joules, $0.key) }
    }
}

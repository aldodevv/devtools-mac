import Foundation

/// Recognises what build tools leave behind. A folder only counts when the file that makes it again sits beside it.
public enum DevRules {
    public struct Artifact: Equatable, Sendable {
        public let title: String, again: String
        public init(_ title: String, _ again: String) { self.title = title; self.again = again }
    }
    static let markers: Set<String> = ["package.json", "pubspec.yaml", "Podfile", "Cargo.toml", "pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "Package.swift", "go.mod", "pyproject.toml", "requirements.txt", "composer.json", "Gemfile"]

    public static func isProject(_ names: Set<String>) -> Bool { names.contains(".git") || !names.isDisjoint(with: markers) }

    /// `siblings` are the names next to the folder, `inside` tells whether the folder contains a file.
    public static func artifact(_ name: String, siblings s: Set<String>, inside: (String) -> Bool) -> Artifact? {
        let gradle = !s.isDisjoint(with: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"])
        switch name {
        case "node_modules" where s.contains("package.json"): return .init("Node packages", "Comes back with npm, pnpm or yarn install")
        case ".next", ".nuxt", ".turbo", ".svelte-kit", ".parcel-cache", ".angular": return s.contains("package.json") ? .init("Web build cache", "Comes back with the next build") : nil
        case "Pods" where s.contains("Podfile"): return .init("CocoaPods packages", "Comes back with pod install")
        case ".dart_tool" where s.contains("pubspec.yaml"): return .init("Dart tool cache", "Comes back with flutter pub get")
        case "build" where s.contains("pubspec.yaml"): return .init("Flutter build", "Comes back with the next build")
        case "build" where gradle: return .init("Gradle build", "Comes back with the next build")
        case "build" where s.contains("Podfile"): return .init("iOS build", "Comes back with the next build")
        case ".gradle" where gradle: return .init("Gradle project cache", "Comes back with the next build")
        case "target" where s.contains("Cargo.toml") || s.contains("pom.xml"): return .init("Build output", "Comes back with the next build")
        case ".build" where s.contains("Package.swift"): return .init("Swift build", "Comes back with the next build")
        case "DerivedData": return inside("info.plist") || inside("Build") ? .init("Xcode build", "Comes back with the next build") : nil
        case ".venv", "venv": return inside("pyvenv.cfg") ? .init("Python environment", "Install its packages again to use it") : nil
        default: return nil
        }
    }
    /// The version a project asks for in .fvmrc or fvm_config.json.
    public static func flutterVersion(_ json: Data) -> String? {
        guard let d = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return nil }
        return d["flutter"] as? String ?? d["flutterSdkVersion"] as? String
    }
}

public struct SimulatorInfo: Equatable, Sendable {
    public let udid: String, name: String, runtime: String, bytes: UInt64, available: Bool, booted: Bool
    /// Parses `xcrun simctl list devices -j`.
    public static func parse(_ data: Data) -> [SimulatorInfo] {
        guard let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let all = d["devices"] as? [String: [[String: Any]]] else { return [] }
        return all.flatMap { runtime, list in
            list.compactMap { x -> SimulatorInfo? in
                guard let id = x["udid"] as? String, UUID(uuidString: id) != nil, let name = x["name"] as? String else { return nil }
                let r = (runtime.split(separator: ".").last.map(String.init) ?? "").split(separator: "-")
                return SimulatorInfo(udid: id, name: name, runtime: r.count >= 3 ? "\(r[0]) \(r[1]).\(r[2])" : r.joined(separator: " "), bytes: (x["dataPathSize"] as? NSNumber)?.uint64Value ?? 0,
                                     available: x["isAvailable"] as? Bool ?? true, booted: (x["state"] as? String) != "Shutdown")
            }
        }.sorted { ($0.bytes, $1.udid) > ($1.bytes, $0.udid) }
    }
}

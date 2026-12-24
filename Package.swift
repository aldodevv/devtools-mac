// swift-tools-version:6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "DevTools",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "CShim", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "DevToolsCore", swiftSettings: v5),
        .executableTarget(name: "DevTools", dependencies: ["CShim", "DevToolsCore"], swiftSettings: v5),
        .executableTarget(name: "FanHelper", dependencies: ["CShim", "DevToolsCore"], swiftSettings: v5),
        .testTarget(name: "DevToolsCoreTests", dependencies: ["DevToolsCore", "CShim"], swiftSettings: v5),
    ]
)

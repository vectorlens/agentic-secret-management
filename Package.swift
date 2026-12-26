// swift-tools-version: 6.0
import PackageDescription

let settings: [SwiftSetting] = [.enableUpcomingFeature("BareSlashRegexLiterals")]

let package = Package(
    name: "agentic-secret-management",
    platforms: [.macOS(.v14)],
    targets: [
        // What the command line and the app agree on.
        .target(name: "Shared", swiftSettings: settings),
        // Rules, journal and access to secrets, without any windows.
        .target(name: "Broker", dependencies: ["Shared"], swiftSettings: settings),
        .executableTarget(name: "App", dependencies: ["Broker"], swiftSettings: settings),
        .executableTarget(name: "CLI", dependencies: ["Shared"], swiftSettings: settings),
        // Between the browser and the app.
        .executableTarget(name: "Relay", dependencies: ["Broker"], swiftSettings: settings),
        // The app without windows, for Tests/EndToEnd.
        .executableTarget(name: "TestApp", dependencies: ["Broker"], swiftSettings: settings),
        .testTarget(name: "BrokerTests", dependencies: ["Broker"], swiftSettings: settings),
    ],
    swiftLanguageModes: [.v5]
)

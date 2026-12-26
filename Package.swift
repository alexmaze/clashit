// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Some standalone CLT releases omit the Testing plug-in from incremental builds.
let plugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let selectedDeveloperDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
    ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
let usingCLT = selectedDeveloperDir.map { $0.contains("/CommandLineTools") }
    ?? !FileManager.default.fileExists(atPath: "/Applications/Xcode.app")
let testSettings: [SwiftSetting] =
    FileManager.default.fileExists(atPath: plugins + "/libTestingMacros.dylib")
        && usingCLT
    ? [.unsafeFlags(["-plugin-path", plugins])] : []

let package = Package(
    name: "Clashit",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.4.1")
    ],
    targets: [
        .target(name: "ProcessSupport"),
        .target(name: "ClashCore", dependencies: ["Yams", "ProcessSupport"]),
        .target(name: "TunnelKit"),
        .target(name: "TunDevice"),
        .executableTarget(name: "ClashitTunnel", dependencies: ["TunnelKit", "TunDevice", "ProcessSupport"]),
        .executableTarget(name: "Clashit", dependencies: ["ClashCore", "TunnelKit", "ProcessSupport"]),
        .testTarget(name: "ClashCoreTests", dependencies: ["ClashCore", "ProcessSupport"], swiftSettings: testSettings),
        .testTarget(
            name: "ClashitTests", dependencies: ["Clashit", "ClashCore", "TunnelKit"], swiftSettings: testSettings),
    ],
    swiftLanguageModes: [.v6]
)

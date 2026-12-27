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
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.4.1")
    ],
    targets: [
        .target(name: "ClashL10n", resources: [.process("Resources")]),
        .target(name: "ProcessSupport"),
        .target(name: "ClashCore", dependencies: ["Yams", "ProcessSupport", "ClashL10n"]),
        .target(name: "TunnelKit", dependencies: ["ClashL10n"]),
        .target(name: "TunDevice"),
        .executableTarget(
            name: "ClashitTunnel", dependencies: ["TunnelKit", "TunDevice", "ProcessSupport", "ClashL10n"]),
        .executableTarget(
            name: "Clashit", dependencies: ["ClashCore", "TunnelKit", "ProcessSupport", "ClashL10n"]),
        .testTarget(
            name: "ClashCoreTests", dependencies: ["ClashCore", "ProcessSupport", "ClashL10n"],
            swiftSettings: testSettings),
        .testTarget(
            name: "ClashitTests", dependencies: ["Clashit", "ClashCore", "TunnelKit", "ClashL10n"],
            swiftSettings: testSettings),
    ],
    swiftLanguageModes: [.v6]
)

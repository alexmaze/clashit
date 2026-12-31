import ClashL10n
import CryptoKit
import Foundation
import SwiftUI
import Testing

@testable import ClashCore
@testable import Clashit

@MainActor private func makeClient(
    _ dir: URL, binary: URL, version: String, updater: KernelUpdater = KernelUpdater()
) throws -> Client {
    let key = SymmetricKey(size: .bits256)
    let vault = ProfileStore(directory: dir, key: { _ in key })
    let store = KernelStore(directory: dir, bundledURL: binary, version: KernelVersion(version)!)
    return Client(
        directory: dir, storage: vault, localPort: try Engine.freePort(), kernelStore: store, updater: updater)
}

@MainActor @Test func kernelPreferencesAndSchedule() throws {
    _ = NSApplication.shared
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = try makeClient(dir, binary: URL(fileURLWithPath: "/usr/bin/true"), version: "1.0.0")
    let kernel = client.kernel
    let now = Date()
    let release = KernelRelease(
        version: KernelVersion("1.1.0")!, url: URL(fileURLWithPath: "/"), digest: "", size: 0)
    try kernel.checked(release, force: false, now: now)
    #expect(!kernel.state.due(at: now.addingTimeInterval(86399)))
    #expect(kernel.state.due(at: now.addingTimeInterval(86400)))
    #expect(kernel.release == release)
    let reopened = KernelManager(store: kernel.store)
    #expect(reopened.offered == release.version && reopened.release == nil)
    try reopened.checked(nil, force: true)
    #expect(reopened.offered == nil && reopened.state.lastOffered == nil)
    try kernel.setAutoCheck(false)
    #expect(!kernel.state.due(at: .distantFuture))
    for source in [KernelState.Source.managed, .external] {
        try kernel.select(source, externalPath: "/tmp/missing-kernel")
        let view = NSHostingView(rootView: Preferences(client: client, initialTab: .network))
        view.frame = NSRect(x: 0, y: 0, width: 560, height: 640)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width == 560)
        #expect(client.kernelTask == nil)
    }
    #expect(client.path == "/tmp/missing-kernel")
}

private let oldBinary = ProcessInfo.processInfo.environment["CLASHIT_TEST_OLD_MIHOMO"]
private let realCore = FileManager.default.isExecutableFile(atPath: Engine.defaultPath)

@MainActor @Test(.enabled(if: realCore)) func kernelCrashRestoresOldProcess() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = try makeClient(dir, binary: URL(fileURLWithPath: Engine.defaultPath), version: "1.0.0")
    defer { client.forceStop() }
    let manager = client.kernel
    let script = Data("#!/bin/sh\nfor arg in \"$@\"; do if [ \"$arg\" = -t ]; then exit 0; fi; done\nexit 1\n".utf8)
    let fake = KernelArtifact(
        downloadID: UUID(), version: KernelVersion("2.0.0")!,
        digest: KernelUpdater.hash(script), arch: KernelUpdater.arch)
    let path = manager.store.url(for: fake)
    try Engine.directory(path.deletingLastPathComponent())
    try script.write(to: path)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    try await client.start()
    let old = try #require(client.launch)
    try manager.stage(fake)
    await #expect(throws: Problem.self) { try await client.applyPendingKernel(observation: .zero) }
    #expect(!old.process.isRunning)
    #expect(manager.state.current == manager.store.bundled && manager.state.trial == nil)
    #expect(!manager.store.available(fake))
    #expect(client.running && client.launch?.process.isRunning == true && client.monitor != nil)
    #expect(try await Loopback.run(port: client.port, rounds: 2).bytes > 0)
}

private let testArchive = ProcessInfo.processInfo.environment["CLASHIT_TEST_ARCHIVE"]

// Replay GitHub's response shape from the build lock. The digest is independent
// of the file being tested. Do not allow a network fallback in replay mode.
private final class OfficialArchiveReplay: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let archive = URL(fileURLWithPath: testArchive!)
            let data = try Data(contentsOf: archive)
            let url = request.url!
            let lock = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/Mihomo.lock.json")
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: lock)) as? [String: Any]
            let arch = KernelUpdater.arch == "arm64" ? "arm64" : "x86_64"
            guard url.host == "github.com", let tag = json?["tag"] as? String, let info = json?[arch] as? [String: String],
                let name = info["file"], let hash = info["sha256"]
            else { throw Problem("缺少内核锁定版本或请求来源不符。") }
            let base = "/MetaCubeX/mihomo/releases"
            let asset = "\(base)/download/\(tag)/\(name)"
            var status = 200
            var headers: [String: String] = [:]
            var response = Data()
            switch (request.httpMethod, url.path) {
            case ("HEAD", "\(base)/latest"):
                status = 302
                headers["Location"] = "https://github.com\(base)/tag/\(tag)"
            case ("GET", "\(base)/expanded_assets/\(tag)"):
                response = Data("<ul><li><a href=\"\(asset)\">\(name)</a><span>sha256:\(hash)</span></li></ul>".utf8)
            case ("HEAD", asset):
                headers["Content-Length"] = String(data.count)
            case ("GET", asset):
                response = data
            default:
                throw URLError(.badURL)
            }
            client?.urlProtocol(
                self,
                didReceive: HTTPURLResponse(
                    url: url, statusCode: status,
                    httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            if !response.isEmpty { client?.urlProtocol(self, didLoad: response) }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

@MainActor @Test(.enabled(if: oldBinary != nil && testArchive == nil))
func kernelLiveOfficialUpdate() async throws {
    try await exerciseOfficialUpdate(updater: KernelUpdater())
}

@MainActor @Test(.enabled(if: oldBinary != nil && testArchive != nil))
func kernelReplayOfficialUpdate() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [OfficialArchiveReplay.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    try await exerciseOfficialUpdate(updater: KernelUpdater(session: session))
}

// Opt in with a verified v1.19.35 executable. No system proxy or routes.
@MainActor private func exerciseOfficialUpdate(updater: KernelUpdater) async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = try makeClient(
        dir, binary: URL(fileURLWithPath: try #require(oldBinary)), version: "1.19.35", updater: updater)
    defer { client.forceStop() }
    let manager = client.kernel
    try await client.start()
    let first = try #require(client.launch)
    let previous = manager.selected
    #expect(KernelVersion(client.version) == previous.version)
    client.checkKernel(force: true)
    await client.kernelTask?.value
    guard let latest = manager.release else { throw Problem(manager.notice ?? "没有找到新版。") }
    // The restart choice is presented only while Settings is visible.
    client.markSettingsOpened()
    client.downloadKernel()
    await client.kernelTask?.value
    guard let pending = manager.state.pending else { throw Problem(manager.notice ?? "没有待应用内核。") }
    #expect(pending.version == latest.version && first.process.isRunning)
    #expect(client.kernelChoice && manager.selected == previous)
    client.markSettingsClosed()
    #expect(!client.kernelChoice && manager.state.pending == pending)
    try client.stop()
    try await client.start()
    #expect(KernelVersion(client.version) == previous.version && manager.state.pending == pending)
    try client.stop()
    try await client.startRequested()
    #expect(manager.selected == pending && manager.state.previous == previous)
    #expect(try await Loopback.run(port: client.port, rounds: 3).bytes > 0)
    client.chooseRollback(previous)
    try await client.applyPendingKernel()
    #expect(manager.selected == previous && manager.state.mutedThrough == latest.version)
    try manager.checked(latest, force: false)
    #expect(manager.release == nil)
    try manager.checked(latest, force: true)
    #expect(manager.release == latest)
    #expect(try await Loopback.run(port: client.port, rounds: 3).bytes > 0)
    print("Live kernel \(previous.version) → \(pending.version) → \(manager.selected.version)")
}

private let packagedApp = ProcessInfo.processInfo.environment["CLASHIT_TEST_APP"]

@MainActor @Test(.enabled(if: packagedApp != nil)) func kernelPackagedOfflineStartup() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let packagePath = try #require(packagedApp)
    let app = try #require(Bundle(path: packagePath))
    let store = KernelStore.application(directory: dir, app: app)
    let client = Client(directory: dir, localPort: try Engine.freePort(), kernelStore: store)
    defer { client.forceStop() }
    #expect(client.kernel.managed && client.kernel.selected.bundled)
    #expect(client.path == app.bundleURL.appendingPathComponent("Contents/MacOS/mihomo").path)
    try await client.startRequested()
    #expect(KernelVersion(client.version) == store.bundled.version)
    #expect(try await Loopback.run(port: client.port, rounds: 3).bytes > 0)
}

@MainActor @Test(.enabled(if: realCore)) func kernelNetworkFailureIsAdvisory() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = try makeClient(dir, binary: URL(fileURLWithPath: Engine.defaultPath), version: "1.0.0")
    defer { client.forceStop() }
    try await client.start()
    let original = try #require(client.launch)
    client.probeTarget = try ProbeTarget("https://127.0.0.1:1", seconds: 1)
    client.checkKernelExit(original)
    for _ in 0..<80 where client.kernel.notice == nil {
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(client.kernel.notice == L10n.t("kernel.notice.exitUnconfirmed"))
    #expect(client.launch?.process === original.process && original.process.isRunning)
}

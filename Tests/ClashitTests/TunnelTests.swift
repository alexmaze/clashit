import ClashCore
import ClashL10n
import SwiftUI
import Testing
import TunnelKit

@testable import Clashit

@Test func routesExcludeLocalAndCustomNetworks() throws {
    let routes = try NetworkPrefix.routes(excluding: ["203.0.113.9/24", "2001:db8::/32"])
    func usesTunnel(_ cidr: String) throws -> Bool {
        let ip = try NetworkPrefix(cidr)
        return routes.contains { $0.contains(ip) }
    }
    for lan in [
        "127.0.0.1/32", "10.1.1.10/32", "192.168.8.1/32", "172.20.0.2/32", "169.254.11.2/32", "::1/128",
        "fdfe::20/128", "fe80::1/128", "203.0.113.45/32", "2001:db8::1/128",
    ] {
        #expect(try !usesTunnel(lan))
    }
    #expect(try usesTunnel("8.8.8.8/32"))
    #expect(try usesTunnel("2606:4700:4700::1111/128"))
    #expect(try usesTunnel("203.0.114.1/32"))
    #expect(throws: TunnelError.self) { try NetworkPrefix.routes(excluding: ["bad/32"]) }
    #expect(throws: TunnelError.self) { try NetworkPrefix("192.168.3.2/33") }

    let defaultProbe = try NetworkPrefix.samplePublicHost(excluding: [])
    #expect(defaultProbe.host == "8.8.8.8" && !defaultProbe.ipv6)
    let customProbe = try NetworkPrefix.samplePublicHost(excluding: ["8.8.8.0/24"])
    #expect(customProbe.host != "8.8.8.8" && !customProbe.ipv6)
    let v6Probe = try NetworkPrefix.samplePublicHost(excluding: ["0.0.0.0/0"])
    #expect(v6Probe.ipv6 && v6Probe.host.contains(":"))
}

@MainActor @Test func previewSwitchAndLatencyReset() async throws {
    _ = NSApplication.shared
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    client.record(.failure(.timeout), for: "A")
    #expect(client.delays["A"] == nil && client.failures["A"] == .timeout)
    client.record(.success(23), for: "A")
    #expect(client.delays["A"] == 23 && client.failures.isEmpty)
    try client.preview([Profile(name: "Next", yaml: Profile.example)])
    #expect(client.delays.isEmpty)
    for _ in 0..<60 where client.offline == nil { try await Task.sleep(for: .milliseconds(30)) }
    #expect(client.offline?.groups.first?.name == "Default")
    for page in [Page.nodes, .rules, .usage, .connections] {
        client.page = page
        let view = NSHostingView(rootView: MainView(client: client))
        view.frame = NSRect(x: 0, y: 0, width: 980, height: 680)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width >= 900)
    }
    let prefs = NSHostingView(rootView: Preferences(client: client))
    prefs.frame = NSRect(x: 0, y: 0, width: 540, height: 720)
    prefs.layoutSubtreeIfNeeded()
    #expect(prefs.fittingSize.width >= 520)

    #expect(LogEntry("level=debug msg=\"probe\"").kind == .debug)
    #expect(LogEntry("level=warning msg=\"warn\"").kind == .warning)
    #expect(LogEntry("level=error msg=\"err\"").kind == .error)
    #expect(LogEntry("level=debug msg=\"probe\"").level == L10n.t("logLevel.debug"))
    #expect(LogEntry("level=warning msg=\"warn\"").level == L10n.t("logLevel.warning"))
    #expect(LogEntry("level=error msg=\"err\"").level == L10n.t("logLevel.error"))

    #expect(!AppUpdateState.canReplaceBundle(at: URL(fileURLWithPath: "/Volumes/Clashit/Clashit.app")))
    #expect(!AppUpdateState.canReplaceBundle(at: URL(fileURLWithPath: "/private/var/folders/AppTranslocation/abc/d/Clashit.app")))
    #expect(!AppUpdateState.canReplaceBundle(at: URL(fileURLWithPath: "/tmp/not-an-app")))
    let writableApp = dir.appendingPathComponent("Clashit.app", isDirectory: true)
    try FileManager.default.createDirectory(at: writableApp, withIntermediateDirectories: true)
    #expect(AppUpdateState.canReplaceBundle(at: writableApp))
}

private final class TestTunnelPeer: NSObject, NSXPCListenerDelegate, TunnelProtocol, @unchecked Sendable {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: TunnelProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }
    func prepare(reply: @escaping @Sendable (FileHandle?, String?) -> Void) {
        let sample = Pipe()
        sample.fileHandleForWriting.write(Data([1, 2, 3]))
        try? sample.fileHandleForWriting.close()
        reply(sample.fileHandleForReading, nil)
    }
    func activate(exclusions: [String], reply: @escaping @Sendable (String?) -> Void) { reply(nil) }
    func releaseRoutes(reply: @escaping @Sendable () -> Void) { reply() }
}

@MainActor @Test func receivesTunnelFileHandleOverXPC() async throws {
    let listener = NSXPCListener.anonymous()
    let peer = TestTunnelPeer()
    listener.delegate = peer
    listener.resume()
    let channel = NSXPCConnection(listenerEndpoint: listener.endpoint)
    channel.remoteObjectInterface = NSXPCInterface(with: TunnelProtocol.self)
    channel.resume()
    defer {
        channel.invalidate()
        listener.invalidate()
        withExtendedLifetime(peer) {}
    }
    let handle = try await TunnelCoordinator().prepare(channel)
    let bytes = try handle.readToEnd()
    #expect(bytes == Data([1, 2, 3]))
}

extension Client {
    func preview(_ list: [Profile]) throws {
        var db = ProfileLibrary()
        for var profile in list.reversed() {
            let id = try #require(try db.stage(profile))
            profile.revision = id
            try db.begin(
                .init(
                    revision: id, previous: db.current?.revision, running: false, mode: "rule", selections: [:],
                    network: "test", proxy: false, tunnel: false, exclusions: [], version: "test", baseline: false))
            try db.commit(profile, verification: .init(checks: ["test"], network: "test"))
        }
        library = db
    }
}

private final class UnavailableReleases: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

@MainActor @Test func appUpdateFailureDelaysOnlyAutomaticChecks() async {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [UnavailableReleases.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let state = AppUpdateState(updater: AppUpdater(session: session))
    let now = Date()
    state.lastCheckedAt = nil
    state.check(force: true, now: now)
    while state.checking { await Task.yield() }
    #expect(state.notice != nil)
    #expect(state.lastCheckedAt == nil)
    #expect(!state.due(at: now.addingTimeInterval(60)))
    #expect(state.due(at: now.addingTimeInterval(3600)) == state.autoCheck)
    state.check(force: true, now: now.addingTimeInterval(60))
    #expect(state.checking)
    while state.checking { await Task.yield() }
}

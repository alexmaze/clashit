import ClashL10n
import CryptoKit
import Darwin
import Foundation
import Testing

@testable import ClashCore
@testable import Clashit

@MainActor private func isolatedClient(_ dir: URL) throws -> (ProfileStore, Client) {
    let key = SymmetricKey(size: .bits256)
    let store = ProfileStore(directory: dir, key: { _ in key })
    let client = Client(directory: dir, storage: store, localPort: try Engine.freePort())
    return (store, client)
}

@MainActor @Test func pendingCannotStartOrBypassReview() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let (store, client) = try isolatedClient(dir)
    let profile = Profile(name: "Blocked", yaml: Profile.example + "\nunknown-authority: true")
    try await client.stage(profile, downloaded: true, manual: false)
    #expect(client.library.current == nil && client.profiles.isEmpty && client.review == nil)
    await #expect(throws: Problem.self) { try await client.start() }
    let id = try #require(client.library.pending.first?.id)
    await #expect(throws: Problem.self) {
        try await client.applyVersion(id, consent: nil, desired: .rule, globalNode: nil)
    }
    #expect(!client.running && client.launch == nil)
    var db = try store.library()
    try db.begin(
        .init(
            revision: id, previous: nil, running: false, mode: "global", selections: [:], network: "test",
            proxy: false, tunnel: false, exclusions: [], version: "test", baseline: false))
    try store.saveLibrary(db)
    let restarted = Client(directory: dir, storage: store)
    #expect(restarted.library.trial == nil && restarted.library.warning != nil)
    #expect(restarted.library.current == nil && restarted.library.pending.count == 1)
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CLASHIT_NETWORK_TEST"] == "1"))
func trialCommitRefreshAndRollback() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let (store, client) = try isolatedClient(dir)
    defer { client.forceStop() }
    let innerPort = try Engine.freePort()
    let inner = try await Engine.prepare(profile: .local, path: Engine.defaultPath, directory: dir, port: innerPort)
    { _ in }
    defer { inner.stop() }
    _ = try await inner.start()
    let dns = try Engine.freePort()
    var profile = Profile(
        name: "Integration",
        yaml: """
            dns:
              enable: true
              listen: 127.0.0.1:\(dns)
              enhanced-mode: fake-ip
              fake-ip-filter: ["localhost"]
              nameserver: [system]
              proxy-server-nameserver: [127.0.0.1:\(dns)]
            proxies:
              - {name: Local, type: http, server: localhost., port: \(innerPort)}
            proxy-groups:
              - {name: Proxy, type: select, proxies: [Local]}
            rules:
              - MATCH,Proxy
            """)
    try await client.stage(profile, downloaded: true, manual: false)
    let first = try #require(client.library.pending.first?.id)
    await #expect(throws: Problem.self) {
        try await client.applyVersion(first, consent: nil, desired: .rule, globalNode: nil)
    }
    #expect(!client.running && client.library.current == nil)
    let grant = try #require(try Configuration.audit(profile, port: client.port).listener)
    try await client.applyVersion(first, consent: grant, desired: .rule, globalNode: nil)
    #expect(client.running && client.library.current?.revision == first)
    #expect(client.library.evidence[first]?.checks.contains(L10n.t("activation.check.dnsPeerMatch")) == true)
    let original = try #require(client.launch)
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    defer { close(socket) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_port = UInt16(client.port).bigEndian
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    try #require(connected == 0)
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var noPipe: Int32 = 1
    setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout<Int32>.size))
    let greeting: [UInt8] = [5, 1, 0]
    try #require(send(socket, greeting, 1, 0) == 1)
    try await client.stage(profile, downloaded: true, manual: false)
    profile.yaml = profile.yaml.replacingOccurrences(of: "port: \(innerPort)", with: "port: 1")
    try await client.stage(profile, downloaded: true, manual: false)
    try await client.stage(profile, downloaded: true, manual: false)
    #expect(client.launch?.process === original.process && original.process.isRunning)
    #expect(client.library.pending.count == 1 && client.library.current?.revision == first)
    try #require(send(socket, Array(greeting.dropFirst()), 2, 0) == 2)
    var bytes = [UInt8](repeating: 0, count: 2)
    try #require(recv(socket, &bytes, 2, MSG_WAITALL) == 2)
    #expect(bytes == [5, 0])
    let broken = try #require(client.library.pending.first?.id)
    await #expect(throws: Problem.self) {
        try await client.applyVersion(broken, consent: nil, desired: .rule, globalNode: nil)
    }
    let db = try store.library()
    #expect(db.current?.revision == first && db.pending.first?.id == broken && db.trial == nil)
    #expect(db.warning == nil && client.running && client.active.revision == first)
    #expect(client.launch?.process !== original.process)
    try await client.applyVersion(first, consent: nil, desired: .global, globalNode: "Local")
    #expect(client.mode == .global && client.proxies["GLOBAL"]?.now == "Local")
    try client.stop()
    let restarted = Client(directory: dir, storage: store, localPort: try Engine.freePort())
    defer { restarted.forceStop() }
    #expect(restarted.library.pending.count == 1 && restarted.library.current?.revision == first)
    try await restarted.start()
    try await restarted.launch?.checkListener()
    #expect(restarted.mode == .global && restarted.proxies["GLOBAL"]?.now == "Local")
}

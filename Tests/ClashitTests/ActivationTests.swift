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

private let activationCore = ProcessInfo.processInfo.environment["CLASHIT_TEST_MIHOMO"] ?? Engine.defaultPath

@MainActor @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: activationCore)))
func exitFailuresDoNotBlockReviewedProfilesOrLoseSelections() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let (store, client) = try isolatedClient(dir)
    defer { client.forceStop() }
    try client.kernel.select(.external, externalPath: activationCore)
    client.probeTarget = try ProbeTarget("http://127.0.0.1:1", seconds: 1)
    try await client.stage(Profile(name: "First", yaml: Profile.example), downloaded: false, manual: true)
    let first = try #require(client.review)
    client.apply(first, consent: nil, mode: .rule, globalNode: nil)
    for _ in 0..<500 where client.busy { try await Task.sleep(for: .milliseconds(20)) }
    await client.exitCheck?.value
    try #require(client.running && !client.busy && client.library.current == first)
    #expect(client.exitIssue == L10n.t("error.exit.httpsRequired"))
    #expect(client.message == nil && client.library.evidence.isEmpty)

    client.probeTarget = try ProbeTarget("https://127.0.0.1:1", seconds: 1)
    let second = Profile(
        name: "Second",
        yaml: """
            dns:
              enable: true
              nameserver: [system]
              proxy-server-nameserver: [127.0.0.1:1]
            proxies:
              - {name: Offline, type: http, server: 127.0.0.1, port: 1}
            rules: ["MATCH,Offline"]
            """)
    try await client.stage(second, downloaded: false, manual: false)
    let id = try #require(client.library.pending.first?.id)
    try await client.applyVersion(id, consent: nil, desired: .global, globalNode: "Offline")
    let check = try #require(client.exitCheck)
    let process = try #require(client.launch?.process)
    let saved = try store.library()
    #expect(!client.busy && saved.current?.revision == id && saved.pending.isEmpty)
    #expect(saved.trial == nil && saved.warning == nil && saved.evidence[id] == nil)
    await check.value
    #expect(client.exitIssue != nil && client.exitCheck == nil && client.message == nil)
    #expect(client.running && client.launch?.process === process && process.isRunning)
    #expect(try store.library() == saved)
    client.recheck()
    await client.exitCheck?.value
    #expect(client.exitIssue != nil && client.library == saved && client.running)
    client.recheck()
    let stale = try #require(client.exitCheck)
    try client.stop()
    await stale.value
    #expect(client.exitIssue == nil && client.exitCheck == nil)

    let restarted = Client(directory: dir, storage: store, localPort: try Engine.freePort())
    defer { restarted.forceStop() }
    try restarted.kernel.select(.external, externalPath: activationCore)
    try await restarted.start()
    #expect(restarted.active.revision == id && restarted.mode == .global)
    #expect(restarted.proxies["GLOBAL"]?.now == "Offline")
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CLASHIT_NETWORK_TEST"] == "1"))
func trialCommitRefreshAndManualRestore() async throws {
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
    await client.exitCheck?.value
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
    try await client.applyVersion(broken, consent: nil, desired: .rule, globalNode: nil)
    await client.exitCheck?.value
    let db = try store.library()
    #expect(db.current?.revision == broken && db.history.first?.revision == first && db.trial == nil)
    #expect(db.warning == nil && client.running && client.exitIssue != nil && db.evidence[broken] == nil)
    #expect(client.launch?.process !== original.process)
    try await client.applyVersion(first, consent: nil, desired: .global, globalNode: "Local")
    #expect(client.mode == .global && client.proxies["GLOBAL"]?.now == "Local")
    try client.stop()
    let restarted = Client(directory: dir, storage: store, localPort: try Engine.freePort())
    defer { restarted.forceStop() }
    #expect(restarted.library.pending.isEmpty && restarted.library.current?.revision == first)
    try await restarted.start()
    try await restarted.launch?.checkListener()
    #expect(restarted.mode == .global && restarted.proxies["GLOBAL"]?.now == "Local")
}

@MainActor @Test func preflightUsesOnlyIsolatedGeoDataAndKeepsSuccessfulDownloads() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    defer { try? fm.removeItem(at: dir) }
    let (_, client) = try isolatedClient(dir)
    try await client.stage(Profile(name: "Geo", yaml: Profile.example), downloaded: true, manual: false)
    let candidate = try #require(client.library.pending.first)
    let home = dir.appendingPathComponent("revisions/\(candidate.id)")
    try Engine.directory(home)
    for name in ["geoip.metadb", "cache.db", "providers.yaml"] {
        try Data("original".utf8).write(to: home.appendingPathComponent(name))
    }
    try fm.createSymbolicLink(
        at: home.appendingPathComponent("GeoIP.dat"), withDestinationURL: home.appendingPathComponent("cache.db"))
    let binary = dir.appendingPathComponent("test-core")
    let script = """
        #!/bin/sh
        set -eu
        test "$5" = -t
        test "$(cat geoip.metadb)" = original
        test ! -e cache.db && test ! -e providers.yaml && test ! -e GeoIP.dat || exit 1
        echo modified > geoip.metadb
        echo downloaded > GeoSite.dat
        echo private > cache.db
        """
    try Data(script.utf8).write(to: binary)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
    try client.kernel.select(.external, externalPath: binary.path)
    try await client.preflight(candidate.profile)
    #expect(try String(contentsOf: home.appendingPathComponent("geoip.metadb"), encoding: .utf8) == "original")
    #expect(try String(contentsOf: home.appendingPathComponent("cache.db"), encoding: .utf8) == "original")
    #expect(try String(contentsOf: home.appendingPathComponent("GeoSite.dat"), encoding: .utf8) == "downloaded\n")
    #expect(client.library.pending == [candidate])
}

@MainActor @Test func failedPreflightUpdatesOnlyTheLatestPendingReason() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    defer { try? fm.removeItem(at: dir) }
    let (store, client) = try isolatedClient(dir)
    try await client.stage(Profile(name: "First", yaml: Profile.example), downloaded: true, manual: false)
    let prior = try #require(client.library.pending.first)
    try await client.stage(Profile(name: "Second", yaml: Profile.example), downloaded: true, manual: false)
    let id = try #require(client.library.pending.first?.id)
    var state = client.library
    state.recordPreflightFailure(id, reason: "previous HTTPS failure")
    try client.persist(state)
    let binary = dir.appendingPathComponent("test-core")
    let script = """
        #!/bin/sh
        echo partial > geoip.metadb
        echo "can't download MMDB: https://example.org/secret" >&2
        exit 1
        """
    try Data(script.utf8).write(to: binary)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
    try client.kernel.select(.external, externalPath: binary.path)
    await #expect(throws: Problem.self) {
        try await client.applyVersion(id, consent: nil, desired: .rule, globalNode: nil)
    }
    let saved = try store.library()
    #expect(saved.pending.first?.reason == L10n.t("error.engine.geoDownloadFailed"))
    #expect(saved.pending.last == prior)
    #expect(saved.trial == nil && saved.warning == nil && !client.running)
    #expect(!fm.fileExists(atPath: dir.appendingPathComponent("revisions/\(id)/geoip.metadb").path))
    #expect(!client.logs.contains { $0.text.contains("secret") })
}

private let testGeoDatabase = ProcessInfo.processInfo.environment["CLASHIT_TEST_MMDB"]

@MainActor @Test(.enabled(if: testGeoDatabase != nil))
func offlineGeoPreflightWithMihomo() async throws {
    let fm = FileManager.default
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: dir) }
    let (_, client) = try isolatedClient(dir)
    let binary = dir.appendingPathComponent("offline-core")
    let path = ProcessInfo.processInfo.environment["CLASHIT_TEST_MIHOMO"] ?? Engine.defaultPath
    try fm.createSymbolicLink(atPath: dir.appendingPathComponent("core").path, withDestinationPath: path)
    let wrapped = """
        #!/bin/sh
        exec /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)' "${0%/*}/core" "$@"
        """
    try Data(wrapped.utf8).write(to: binary)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
    try client.kernel.select(.external, externalPath: binary.path)
    let profile = Profile(
        name: "Offline GeoIP",
        yaml: """
            rule-providers:
              local-test: {type: http, behavior: domain, url: "https://example.org/unused"}
            rules:
              - RULE-SET,local-test,DIRECT
              - GEOIP,CN,DIRECT,no-resolve
              - MATCH,DIRECT
            """)
    try await client.stage(profile, downloaded: true, manual: false)
    let pending = try #require(client.library.pending.first)
    do {
        try await client.preflight(pending.profile)
        Issue.record("GeoIP validation should require a database")
    } catch let problem as Problem {
        #expect(problem.message == L10n.t("error.engine.geoDownloadFailed"))
    }
    let home = dir.appendingPathComponent("revisions/\(pending.id)")
    try Engine.directory(home)
    let source = URL(fileURLWithPath: try #require(testGeoDatabase))
    try fm.copyItem(at: source, to: home.appendingPathComponent("geoip.metadb"))
    try await client.preflight(pending.profile)
    #expect(try fm.contentsOfDirectory(atPath: home.path) == ["geoip.metadb"])
    #expect(client.library.pending == [pending] && client.launch == nil)
}

@MainActor @Test func realityHintIsScopedToCurrentVerificationAndServer() throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let (_, client) = try isolatedClient(dir)
    let profile = try OfflineProfile(
        Profile(
            name: "Single",
            yaml: """
                proxies: [{name: Test, type: http, server: 192.0.2.1, port: 443}]
                rules: ["MATCH,Test"]
                """))
    let start = Date()
    client.append("[TCP] dial error: 192.0.2.10:443 connect error: REALITY authentication failed")
    #expect(!client.sawRealityFailure(since: start, profile: profile))
    client.append("[TCP] dial error: 192.0.2.1:443 connect error: REALITY authentication failed")
    #expect(client.sawRealityFailure(since: start, profile: profile))
    #expect(!client.sawRealityFailure(since: .distantFuture, profile: profile))
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CLASHIT_NETWORK_TEST"] == "1"))
func providerStartupFailureRestoresVerifiedProfile() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let (store, client) = try isolatedClient(dir)
    defer { client.forceStop() }
    let baseline = Profile(name: "Baseline", yaml: Profile.local.yaml)
    try await client.stage(baseline, downloaded: true, manual: false)
    let first = try #require(client.library.pending.first?.id)
    try await client.applyVersion(first, consent: nil, desired: .rule, globalNode: nil)
    let original = try #require(client.launch)
    let candidate = Profile(
        name: "Unavailable",
        yaml: """
            rule-providers:
              Feed: {type: http, behavior: domain, url: http://127.0.0.1:1/secret-feed, interval: 3600}
            rules: ["RULE-SET,Feed,DIRECT", "MATCH,DIRECT"]
            """)
    try await client.stage(candidate, downloaded: true, manual: false)
    let pending = try #require(client.library.pending.first?.id)
    do {
        try await client.applyVersion(pending, consent: nil, desired: .rule, globalNode: nil)
        Issue.record("A configuration with a failed rule provider was activated")
    } catch let error as Problem {
        #expect(error.message.contains(L10n.t("error.engine.ruleProvidersFailed")))
        #expect(error.message.contains(L10n.t("activation.status.restoredPrevious")))
        #expect(!error.message.contains("secret-feed"))
    }
    let db = try store.library()
    #expect(db.current?.revision == first && db.pending.first?.id == pending && db.trial == nil)
    #expect(db.warning == nil && client.running && client.active.revision == first)
    #expect(!original.process.isRunning && client.launch?.process.isRunning == true)
}

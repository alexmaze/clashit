import CryptoKit
import Darwin
import ClashL10n
import Foundation
import Testing
import Yams

@testable import ClashCore

private let localDNS = """
    dns:
      enable: true
      listen: 127.0.0.1:7874
      nameserver: [system]
      proxy-server-nameserver: [127.0.0.1:7874]
    proxies:
      - {name: Local, type: http, server: node.example.org, port: 5000}
    proxy-groups:
      - {name: Proxy, type: select, proxies: [Local]}
    rules:
      - MATCH,Proxy
    """

@Test func rejectsDanglingNodeDNSBeforeLaunch() throws {
    for tunnel in [false, true] {
        #expect(throws: Problem.self) {
            try Configuration.render(localDNS, port: 17890, controller: 19099, secret: "fixture", tunnel: tunnel)
        }
    }
}

private func authorize(_ yaml: String = localDNS) throws -> Profile {
    var p = Profile(name: "Test", subscription: URL(string: "https://example.test/key"), yaml: yaml)
    let audit = try Configuration.audit(p, port: 17890)
    #expect(audit.needsConsent && !audit.blocked)
    try #require(audit.listener != nil)
    p.dnsAuthorization = audit.listener
    return p
}

@Test func listenerRetainsReferencesAndScope() throws {
    var p = try authorize(localDNS.replacingOccurrences(of: "listen: 127.0.0.1", with: "listen: 0.0.0.0"))
    for tun in [false, true] {
        let output = try Configuration.render(p, port: 17890, controller: 19099, secret: "private", tunnel: tun)
        let dns = try #require(try compose(yaml: output)?["dns"])
        #expect(dns["listen"]?.string == "127.0.0.1:7874")
        #expect(dns["proxy-server-nameserver"]?.sequence?.first?.string == "127.0.0.1:7874")
        #expect(p.yaml.contains("0.0.0.0"))
    }
    p.yaml = p.yaml.replacingOccurrences(of: "Local", with: "NewName")
    #expect(try !Configuration.audit(p, port: 17890).needsConsent)
    p.subscription = URL(string: "https://example.test/another")
    #expect(try Configuration.audit(p, port: 17890).needsConsent)
    p.subscription = URL(string: "https://example.test/key")
    p.yaml = p.yaml.replacingOccurrences(of: "system", with: "192.0.2.1")
    #expect(try Configuration.audit(p, port: 17890).needsConsent)
    var copy = Profile(name: "copy", yaml: localDNS)
    copy.dnsAuthorization = try authorize().dnsAuthorization
    #expect(try Configuration.audit(copy, port: 17890).needsConsent)
}

@Test func refuseAmbiguousAndRecursiveDNS() throws {
    for yaml in [
        localDNS.replacingOccurrences(of: "[system]", with: "[127.0.0.1:7874]"),
        localDNS.replacingOccurrences(of: "listen: 127.0.0.1", with: "listen: [::1]").replacingOccurrences(
            of: "[::1]:7874", with: "'[::1]:7874'"),
        localDNS.replacingOccurrences(of: "listen: 127.0.0.1", with: "listen: 192.168.1.1"),
        localDNS.replacingOccurrences(of: "enable: true", with: "enable: true\n  respect-rules: true"),
        localDNS + "\nunknown-action: true",
        localDNS + "\nproxy-providers: {x: {type: file, path: ../secret}}",
        localDNS.replacingOccurrences(of: "enable: true", with: "enable: true\n  other-action: true"),
    ] {
        #expect(try Configuration.audit(Profile(name: "X", yaml: yaml), port: 17890).blocked)
    }
    let external = try Configuration.audit(
        Profile(name: "X", yaml: localDNS.replacingOccurrences(of: "  listen: 127.0.0.1:7874\n", with: "")),
        port: 17890)
    #expect(external.listener == nil && external.externalResolvers == ["127.0.0.1:7874"])
    #expect(try Configuration.audit(authorize(), port: 7874).blocked)
    #expect(throws: Problem.self) { try Configuration.parsed(localDNS + "\ndns: {}") }
    for yaml in ["", "error: forbidden", "<html>login</html>", "<!DOCTYPE html>"] {
        #expect(throws: Problem.self) { try Configuration.checkSource(yaml) }
    }
}

@Test func mergeKeysAndRuleOrderSurvive() throws {
    var p = Profile(
        name: "Merged",
        yaml: """
            proxies:
              - &base {name: A, type: http, server: node.example, port: 1000}
              - {<<: *base, name: B, port: 2000}
            rules: ["DOMAIN,example.test,A", "MATCH,B"]
            """)
    p.overrides = ["DOMAIN,foo.test,DIRECT"]
    let result = try Configuration.render(p, port: 17890, controller: 19099, secret: "private")
    let doc = try #require(try compose(yaml: result))
    #expect(doc["proxies"]?.sequence?.last?["server"]?.string == "node.example")
    #expect(doc["proxies"]?.sequence?.last?["port"]?.int == 2000)
    #expect(
        doc["rules"]?.sequence?.compactMap(\.string) == [
            "DOMAIN,foo.test,DIRECT", "DOMAIN,example.test,A", "MATCH,B",
        ])
}

@Test func unavailableUDPAndTCPDoNotGrantOrFallback() throws {
    for kind in [SOCK_DGRAM, SOCK_STREAM] {
        let port = try Engine.freePort()
        let p = try authorize(localDNS.replacingOccurrences(of: "7874", with: String(port)))
        let fd = socket(AF_INET, kind, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("0.0.0.0")
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(bound == 0)
        #expect(throws: Problem.self) { try p.dnsAuthorization?.checkVacant() }
    }
}

private func journal(_ id: UUID, _ previous: UUID? = nil) -> Activation {
    .init(
        revision: id, previous: previous, running: false, mode: "rule", selections: [:], network: "fixture",
        proxy: false, tunnel: false, exclusions: [], version: "fixture", baseline: false)
}

@Test func vaultRecoveryHasNoLegacyActivationOrAuthorization() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Engine.directory(dir)
    defer { try? FileManager.default.removeItem(at: dir) }
    let key = SymmetricKey(size: .bits256)
    let store = ProfileStore(directory: dir, key: { _ in key })
    let original = try authorize()
    try store.save([original])
    let archive = dir.appendingPathComponent("profiles.sealed")
    let old = try Data(contentsOf: archive)
    var db = try store.library()
    #expect(db.current == nil && db.verified.isEmpty)
    let pending = try #require(db.pending.first)
    #expect(pending.needsSource && pending.profile.dnsAuthorization == nil)
    #expect(throws: Problem.self) { try db.begin(journal(pending.id)) }
    let id = try #require(try db.stage(original, downloadedAt: .now))
    try db.begin(journal(id))
    try store.saveLibrary(db)
    let after = try store.library()
    #expect(after.current == nil && after.trial?.revision == id && after.pending.count == 1)
    #expect(try after.proposed(id).dnsAuthorization == nil)
    #expect(try Data(contentsOf: archive) == old)
    let sealed = try Data(contentsOf: dir.appendingPathComponent("library.sealed"))
    #expect(sealed.range(of: Data("example.test".utf8)) == nil)
    let locked = ProfileStore(directory: dir, key: { _ in throw Problem("locked") })
    #expect(throws: Problem.self) { try locked.saveLibrary(ProfileLibrary()) }
    #expect(try store.library() == after)
}

@Test func reviewedActivationKeepsSettingsSeparateFromExitEvidence() throws {
    var db = ProfileLibrary()
    let id = try #require(try db.stage(Profile(name: "Reviewed", yaml: Profile.example)))
    let profile = try db.proposed(id)
    let choices = ["GLOBAL": "Default"]
    #expect(throws: Problem.self) { try db.commit(profile, mode: "global", selections: choices) }
    try db.begin(journal(id))
    var changed = profile
    changed.yaml += "\n# changed"
    #expect(throws: Problem.self) { try db.commit(changed, mode: "global", selections: choices) }
    try db.commit(profile, mode: "global", selections: choices)
    db = try ProfileLibrary.openArchive(db.archiveData())
    #expect(db.current == profile && db.pending.isEmpty && db.trial == nil)
    #expect(db.mode(for: id) == "global" && db.selections(for: id) == choices)
    #expect(db.remembered(profile) == choices && db.evidence.isEmpty)
    let proof = Verification(checks: ["HTTPS"], network: "test")
    #expect(throws: Problem.self) { try db.rechecked(UUID(), proof: proof) }
    try db.rechecked(id, proof: proof)
    #expect(db.evidence[id] == proof)
    try db.begin(journal(id, id))
    try db.commit(profile, mode: "rule", selections: [:])
    #expect(db.evidence[id] == nil && db.mode(for: id) == "rule")
    db.remove(profile.id)
    #expect(db.mode(for: id) == nil && db.selections(for: id) == nil)
}

@Test func boundedVersionsAndRevocation() throws {
    var db = ProfileLibrary()
    var sample = try authorize()
    for n in 0..<6 {
        sample.name = "rev\(n)"
        let id = try #require(try db.stage(sample))
        let duplicate = try db.stage(sample)
        #expect(id == duplicate)
        try db.begin(journal(id, db.current?.revision))
        sample.revision = id
        try db.commit(sample, verification: .init(checks: ["fixture"], network: "fixture"))
    }
    #expect(db.history.count == 3 && db.evidence.count == 4)
    let same = try db.stage(sample, downloadedAt: .now)
    #expect(same == nil && db.pending.isEmpty)
    for n in 0..<3 {
        sample.name = "next\(n)"
        try db.stage(sample)
    }
    #expect(db.full(sample.id))
    sample.name = "overflow"
    #expect(throws: Problem.self) { try db.stage(sample) }
    let old = db.current
    let id = try #require(db.pending.first?.id)
    try db.begin(journal(id, old?.revision))
    db.remove(sample.id)
    db.abort("unverified")
    #expect(db.current == old && db.pending.count == 3)
    db.revoke(sample.id)
    #expect(db.current == nil && db.history.allSatisfy { $0.dnsAuthorization == nil })
    #expect(try db.proposed(id).dnsAuthorization == nil)
}
@Test func rejectGeneratedSourceAndCleanOwnedRuntimeOnly() throws {
    let copy = try Configuration.render(Profile.local, port: 17890, controller: 19099, secret: UUID().uuidString)
    #expect(throws: Problem.self) { try Configuration.checkSource(copy) }
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let id = UUID()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("revisions").appendingPathComponent(id.uuidString)
    try Engine.directory(home)
    let generated = home.appendingPathComponent("runtime-\(UUID().uuidString).yaml")
    let untouched = home.appendingPathComponent("runtime-provider.yaml")
    try Data().write(to: generated)
    try Data().write(to: untouched)
    Engine.removeAbandonedRuntimeFiles(in: root, known: [id])
    #expect(!FileManager.default.fileExists(atPath: generated.path))
    #expect(FileManager.default.fileExists(atPath: untouched.path))
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: Engine.defaultPath)))
func ipv6LoopbackListenerOwnedByRunningCore() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let port = try Engine.freePort()
    let yaml = localDNS.replacingOccurrences(of: "127.0.0.1:7874", with: "'[::1]:\(port)'")
    let p = try authorize(yaml)
    #expect(p.dnsAuthorization?.address == "[::1]:\(port)")
    let item = try await Engine.prepare(
        profile: p, path: Engine.defaultPath, directory: dir, port: Engine.freePort()
    ) { _ in }
    defer { item.stop() }
    _ = try await item.start()
    try await item.checkListener()
    await #expect(throws: Problem.self) { try await p.dnsAuthorization?.verifyOwner(getpid()) }
    var denied = p
    denied.dnsAuthorization = nil
    await #expect(throws: Problem.self) { try await item.reload(denied) }
    try await item.checkListener()
}

@Test func fakeIPNeedsCorroboratingPeerEvidence() throws {
    let input = localDNS.replacingOccurrences(
        of: "  enable: true", with: "  enable: true\n  enhanced-mode: fake-ip\n  fake-ip-range: 198.18.0.1/16")
    let audit = try Configuration.audit(authorize(input), port: 17890)
    try audit.verifyAnswers(["203.0.113.1"], peers: ["203.0.113.1"])
    #expect(throws: Problem.self) { try audit.verifyAnswers(["198.18.5.6"], peers: ["198.18.5.6"]) }
    #expect(throws: Problem.self) { try audit.verifyAnswers(["198.18.5.6"], peers: ["203.0.113.1"]) }
    #expect(throws: Problem.self) { try audit.verifyAnswers(["203.0.113.1"], peers: []) }
}

@Test func invalidOverridesAndUnknownKeysNeverRenderSecrets() throws {
    let secret = "secret-value-do-not-print"
    let old = Profile(name: "Sample", yaml: localDNS)
    let new = Profile(name: "Sample", yaml: localDNS + "\nsecret: " + secret + "\nunsupported: " + secret)
    let audit = try Configuration.audit(new, port: 17890)
    #expect(audit.blocked)
    #expect(!(audit.rows + audit.sourceRows).contains { $0.detail.contains(secret) })
    #expect(try !Configuration.changes(new, comparedTo: old).joined().contains(secret))
    let runtime = try Configuration.render(Profile.local, port: 17890, controller: 19099, secret: UUID().uuidString)
    #expect(throws: Problem.self) {
        try Configuration.render(runtime, port: 17890, controller: 19099, secret: secret)
    }
}

@Test func legacyOverrideIsNeverDecodedOrRestored() throws {
    let sample = Profile(name: "Synthetic", yaml: localDNS)
    var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any])
    raw["useSystemNodeDNS"] = true
    let decoded = try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: raw))
    #expect(decoded == sample)
    #expect(try Configuration.audit(decoded, port: 17890).needsConsent)
    #expect(try !String(decoding: JSONEncoder().encode(decoded), as: UTF8.self).contains("useSystemNodeDNS"))
}

@Test func windowsBypassIsDisclosedAndNeverChangesMacSettings() throws {
    let raw = Profile.example + "\ncfw-bypass: [localhost, '127.*', '<local>']"
    let p = Profile(name: "Windows", yaml: raw)
    let audit = try Configuration.audit(p, port: 17890)
    try audit.requireReady()
    #expect(audit.rows.contains { $0.key == "cfw-bypass" && $0.kind == .managed && $0.detail == L10n.t("count.cfwBypass", 3) })
    let rendered = try Configuration.render(p, port: 17890, controller: 19099, secret: "fixture")
    #expect(!rendered.contains("cfw-bypass") && p.yaml == raw)
    for key in ["cfw-bypass: {unknown: true}", "cfw-other: true"] {
        #expect(
            try Configuration.audit(Profile(name: "X", yaml: Profile.example + "\n" + key), port: 17890).blocked)
    }
}

@Test func subscriptionResponseRequiresActualYAML() throws {
    let raw = Data(localDNS.utf8)
    for type in ["text/html", "text/plain", "application/yaml"] {
        #expect(try SubscriptionLoader.validatedBody(raw, mimeType: type) == localDNS)
        for body in ["<html>\nrules: [MATCH]\n</html>", "<!doctype html>", "", "error: login", "unauthorized"] {
            #expect(throws: Problem.self) {
                try SubscriptionLoader.validatedBody(Data(body.utf8), mimeType: type)
            }
        }
    }
    let withBOM = Data("\u{FEFF}".utf8) + raw
    #expect(try SubscriptionLoader.validatedBody(withBOM, mimeType: "text/plain") == localDNS)
}

@Test func safeMihomoFieldsCaseInsensitivePathsAndUDPPeers() throws {
    let extra = Profile(
        name: "Extended",
        yaml: Profile.example + """
            
            ntp: {enable: true, server: time.apple.com}
            tls: {enable: false}
            experimental: {quic-go-disable-gso: true}
            """)
    let okAudit = try Configuration.audit(extra, port: 17890)
    try okAudit.requireReady()

    for badPath in ["./Cache.db", "sub/RUNTIME-123.yaml", "CACHE.DB"] {
        let yaml = Profile.example + "\nrule-providers: {r: {type: http, url: https://example.test/r, path: \(badPath)}}"
        #expect(try Configuration.audit(Profile(name: "Bad", yaml: yaml), port: 17890).blocked)
    }

    let udpFakeIP = """
        dns:
          enable: true
          listen: 127.0.0.1:7874
          enhanced-mode: fake-ip
          nameserver: [system]
          proxy-server-nameserver: [127.0.0.1:7874]
        proxies:
          - {name: H2, type: hysteria2, server: h2.example.org, port: 443}
          - {name: TCPNode, type: trojan, server: t.example.org, port: 8443}
        proxy-groups:
          - {name: Proxy, type: select, proxies: [H2, TCPNode]}
        rules:
          - MATCH,Proxy
        """
    let udpAudit = try Configuration.audit(try authorize(udpFakeIP), port: 17890)
    #expect(udpAudit.serverPeers["H2"] == PeerExpectation(port: 443, udp: true))
    #expect(udpAudit.serverPeers["TCPNode"] == PeerExpectation(port: 8443, udp: false))
}

@Test func subscriptionHeadersPlaintextCleanupAndRename() throws {
    #expect(SubscriptionLoader.filename(from: "attachment; filename*=UTF-8''%E6%B5%8B%E8%AF%95%E8%AE%A2%E9%98%85.yaml") == "测试订阅")
    #expect(SubscriptionLoader.filename(from: "attachment; filename=\"MyAirport.yml\"") == "MyAirport")
    #expect(SubscriptionLoader.filename(from: "attachment; filename=\"..\"") == nil)
    #expect(SubscriptionLoader.refreshInterval(from: "4") == 6)
    #expect(SubscriptionLoader.refreshInterval(from: "48") == 24)
    #expect(SubscriptionLoader.refreshInterval(from: "invalid") == nil)

    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Engine.directory(dir)
    defer { try? FileManager.default.removeItem(at: dir) }
    let key = SymmetricKey(size: .bits256)
    let store = ProfileStore(directory: dir) { _ in key }
    let legacy = dir.appendingPathComponent("profiles.json")
    let sample = Profile(name: "Old", subscription: URL(string: "https://example.test/sub"), yaml: Profile.example)
    try JSONEncoder().encode([sample]).write(to: legacy)
    let migrated = try store.library()
    #expect(migrated.pending.count == 1)
    #expect(!FileManager.default.fileExists(atPath: legacy.path))

    var lib = ProfileLibrary()
    var p = try authorize(localDNS)
    let rev = try #require(try lib.stage(p))
    p.revision = rev
    try lib.begin(
        .init(
            revision: rev, previous: nil, running: false, mode: "rule", selections: [:],
            network: "n", proxy: false, tunnel: false, exclusions: [], version: "v", baseline: false))
    try lib.commit(p, verification: .init(checks: ["ok"], network: "n"))
    try lib.rename(p.id, to: "新名字")
    #expect(lib.current?.name == "新名字")
    #expect(lib.current?.revision == rev)
    #expect(lib.current?.dnsAuthorization == p.dnsAuthorization)

    let api = Controller(port: 19090, secret: "s")
    defer { api.invalidate() }
    #expect(throws: Problem.self) { _ = try api.validatedSegment("..") }
    #expect(throws: Problem.self) { _ = try api.validatedSegment(".") }
    #expect(throws: Problem.self) { _ = try api.validatedSegment("") }
    #expect(try api.validatedSegment("香港 01") == "%E9%A6%99%E6%B8%AF%2001")

    var meter = Meter()
    let t = Date()
    meter.record(time: t, down: 100, up: 50, interface: "en0")
    meter.record(time: t.addingTimeInterval(1), down: 200, up: 100, interface: "en0")
    #expect(meter.download == 100)
    meter.record(time: t.addingTimeInterval(2), down: 9_000_000, up: 9_000_000, interface: "en5")
    #expect(meter.download == 0 && meter.points.isEmpty)
}

@Test func appUpdaterAndProxyBypassSettings() throws {
    #expect(AppVersion("0.5.0")! < AppVersion("0.5.1")!)
    #expect(AppVersion("v0.5.1")! < AppVersion("0.6.0")!)
    #expect(AppVersion("0.6.0-beta.1") == nil)
    #expect(AppUpdater.validatedRepository("alex/clashit") == "alex/clashit")
    #expect(AppUpdater.validatedRepository("https://github.com/alex/clashit") == nil)
    #expect(AppUpdater.validatedRepository("../evil") == nil)

    let releaseJSON = Data(
        """
        {
          "tag_name": "v0.6.0",
          "html_url": "https://github.com/alexmaze/clashit/releases/tag/v0.6.0",
          "body": "Release notes here",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-26T10:00:00Z",
          "assets": [
            {
              "name": "Clashit-v0.6.0-arm64.zip",
              "browser_download_url": "https://github.com/alexmaze/clashit/releases/download/v0.6.0/Clashit-v0.6.0-arm64.zip",
              "size": 1024,
              "digest": "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/alexmaze/clashit/releases/download/v0.6.0/SHA256SUMS.txt",
              "size": 128
            }
          ]
        }
        """.utf8)
    let release = try AppUpdater.parseRelease(releaseJSON, repository: "alexmaze/clashit", arch: "arm64")
    #expect(release.version == AppVersion("0.6.0"))
    #expect(release.notes == "Release notes here")
    #expect(release.asset?.name == "Clashit-v0.6.0-arm64.zip")
    #expect(release.asset?.digest == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
    #expect(release.checksumsURL?.lastPathComponent == "SHA256SUMS.txt")

    let sums = Data(
        """
        # comment
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  Clashit-v0.6.0-arm64.zip
        bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb *dist/Clashit-v0.6.0-x86_64.zip
        not-a-hash  broken.zip
        """.utf8)
    let parsedSums = AppUpdater.parseChecksums(sums)
    #expect(parsedSums["Clashit-v0.6.0-arm64.zip"] == String(repeating: "a", count: 64))
    #expect(parsedSums["Clashit-v0.6.0-x86_64.zip"] == String(repeating: "b", count: 64))
    #expect(parsedSums["broken.zip"] == nil)

    let badHostJSON = Data(
        """
        {
          "tag_name": "v0.6.0",
          "html_url": "https://evil.example/alex/clashit/releases/tag/v0.6.0",
          "draft": false,
          "prerelease": false
        }
        """.utf8)
    #expect(throws: Problem.self) { _ = try AppUpdater.parseRelease(badHostJSON, repository: "alex/clashit") }

    let prereleaseJSON = Data(
        """
        {
          "tag_name": "v0.6.0",
          "html_url": "https://github.com/alex/clashit/releases/tag/v0.6.0",
          "draft": false,
          "prerelease": true
        }
        """.utf8)
    #expect(throws: Problem.self) { _ = try AppUpdater.parseRelease(prereleaseJSON, repository: "alex/clashit") }

    let parsed = SystemProxy.parseBypassList("127.0.0.1, localhost，*.local; 127.0.0.1")
    #expect(parsed == ["127.0.0.1", "localhost", "*.local"])
    let prior: [String: Any] = ["ExceptionsList": ["corp.internal"]]
    let enabled = try ProxySettings.enabled(prior, port: 7890, bypass: parsed)
    #expect(enabled["ExceptionsList"] as? [String] == parsed)
    let restored = ProxySettings.restore(enabled, previous: prior, port: 7890)
    #expect(restored["ExceptionsList"] as? [String] == ["corp.internal"])
    var hijacked = enabled
    hijacked["HTTPPort"] = 9999
    let partial = ProxySettings.restore(hijacked, previous: prior, port: 7890)
    #expect(partial["ExceptionsList"] as? [String] == parsed)
}

private final class AppUpdateMockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responses: [String: (Int, Data)] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let (status, data) = Self.responses[url.absoluteString],
            let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func appUpdaterRejectsTamperedArchiveAndResolvesChecksums() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [AppUpdateMockProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let updater = AppUpdater(session: session)

    let archiveURL = URL(string: "https://github.com/alexmaze/clashit/releases/download/v0.6.0/Clashit-v0.6.0-arm64.zip")!
    let sumsURL = URL(string: "https://github.com/alexmaze/clashit/releases/download/v0.6.0/SHA256SUMS.txt")!
    let expectedHash = String(repeating: "a", count: 64)
    AppUpdateMockProtocol.responses = [
        sumsURL.absoluteString: (200, Data("\(expectedHash)  Clashit-v0.6.0-arm64.zip\n".utf8)),
        archiveURL.absoluteString: (200, Data("tampered-bytes".utf8)),
    ]
    let release = AppRelease(
        version: AppVersion("0.6.0")!,
        tag: "v0.6.0",
        pageURL: URL(string: "https://github.com/alexmaze/clashit/releases/tag/v0.6.0")!,
        notes: "",
        publishedAt: nil,
        asset: AppAsset(name: "Clashit-v0.6.0-arm64.zip", url: archiveURL, size: 14, digest: nil),
        checksumsURL: sumsURL
    )
    let resolved = try await updater.resolveDigest(for: release)
    #expect(resolved == expectedHash)

    let staging = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: staging) }
    await #expect(throws: Problem.self) {
        _ = try await updater.downloadAndVerify(release, stagingRoot: staging, expectedTeamID: nil) { _ in }
    }
    let leftover = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
    #expect(leftover.isEmpty)
}

@Test func processLookupRespectsProfileAndTunnel() throws {
    for tunnel in [false, true] {
        for enabled in [false, true] {
            for explicit in [nil, "strict", "off", "always"] as [String?] {
                var profile = Profile.local
                if let explicit { profile.yaml += "\nfind-process-mode: \(explicit)" }
                let plan = try Configuration.compile(
                    profile, port: 7890, controller: 9090, secret: "test", tunnel: tunnel,
                    alwaysFindProcess: enabled)
                let root = try #require(try compose(yaml: plan.yaml))
                #expect(root["find-process-mode"]?.string == (explicit ?? (enabled ? "always" : nil)))
                #expect(plan.audit.profileProcessMode == explicit)
                let rows = plan.audit.rows.filter { $0.key == "find-process-mode" }
                #expect(rows.map(\.kind) == (explicit != nil ? [.original] : enabled ? [.user] : []))
            }
        }
    }
}

@Test func validationErrorsAreClassifiedWithoutExposingParserOutput() async throws {
    for (line, stalls, key) in [
        ("Can't find MMDB, start download", true, "error.engine.geoTimeout"),
        ("start configuration", true, "error.engine.validationTimeout"),
        ("can't download GeoSite.dat: Get https://example.org/secret", false, "error.engine.geoDownloadFailed"),
        ("Can't find MMDB, start download\ninvalid proxy: password", false, "error.engine.validationFailed"),
    ] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "echo \"$1\" >&2; " + (stalls ? "exec sleep 5" : "exit 1"), "test", line]
        do {
            try await Engine.validate(task, timeout: 0.4)
            Issue.record("Invalid configuration passed validation")
        } catch let failure as Problem {
            #expect(failure.message == L10n.t(key))
        }
        #expect(!task.isRunning)
    }
}

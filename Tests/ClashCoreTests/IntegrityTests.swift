import CryptoKit
import Darwin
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
    #expect(audit.rows.contains { $0.key == "cfw-bypass" && $0.kind == .managed && $0.detail.contains("3 项") })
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
}

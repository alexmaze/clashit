import ClashL10n
import CryptoKit
import Foundation
import Testing
import Yams

@testable import ClashCore

private let testKernel =
    (ProcessInfo.processInfo.environment["CLASHIT_TEST_APP"] ?? "/Applications/Clashit.app")
    + "/Contents/MacOS/mihomo"
private let single = """
    proxies:
      - {name: One, type: ss, server: 192.0.2.1, port: 444, cipher: aes-128-gcm, password: private-credential}
    rules: [ "MATCH,One" ]
    """
private let inline = """
    proxy-providers:
      Feed:
        type: inline
        payload:
          - {name: Pool, type: ss, server: pool.test, port: 555, cipher: aes-128-gcm, password: hidden-pass}
    """
private let remote = """
    proxy-providers:
      Remote:
        type: http
        url: https://example.invalid/secret-subscription
        header: { Authorization: [top-secret] }
        interval: 3600
    """
private func sample(_ yaml: String = single) -> Profile {
    var p = Profile(name: "Test", yaml: yaml)
    p.template = .balanced
    return p
}

@Test func customProjectionAndPrivacy() throws {
    for yaml in [single, inline, remote, single + "\n" + remote] {
        let p = sample(yaml)
        let snapshot = try OfflineProfile(p)
        #expect(snapshot.groups.count == 10)
        for tun in [false, true] {
            let text = try Configuration.render(p, port: 7890, controller: 9090, secret: "secret", tunnel: tun)
            let root = try #require(try compose(yaml: text))
            #expect(root["dns"]?["enable"]?.bool == true)
            #expect(root["dns"]?["listen"] == nil)
            #expect(root["tun"]?["dns-hijack"]?.sequence?.count == (tun ? 2 : nil))
            #expect(root["rules"]?.sequence?.compactMap(\.string) == snapshot.rules)
            let preview = try Configuration.preview(p, tunnel: tun)
            for secret in ["private-credential", "hidden-pass", "secret-subscription", "top-secret", "192.0.2.1"] {
                #expect(!preview.contains(secret))
            }
        }
    }
}
@Test func inheritedHostsAreScopedToNodeSources() throws {
    let mappings = (0..<30).map { "  entry\($0).test: 192.0.2.\($0 + 1)" }.joined(separator: "\n")
    var p = sample(
        """
        hosts:
        \(mappings)
        proxies:
          - {name: First, server: entry0.test}
          - {name: Second, server: entry1.test, dialer-proxy: First}
        dns: {enable: true, listen: "0.0.0.0:5388"}
        \(inline.replacingOccurrences(of:"pool.test",with:"entry2.test"))
        """)
    #expect(try Configuration.effectiveRoot(p)["hosts"]?.mapping?.count == 3)
    p.inheritHosts = true
    #expect(try Configuration.effectiveRoot(p)["hosts"]?.mapping?.count == 30)
    #expect(try Configuration.effectiveRoot(p)["dns"]?["listen"] == nil)
    #expect(try Configuration.audit(p, port: 7890, tunnel: true).listener == nil)
    for invalid in [
        "rules: []", "proxies: [{name: A, dialer-proxy: B}]",
        "proxies: [{name: A, dialer-proxy: B}, {name: B, dialer-proxy: A}]",
        "proxy-providers: {A: {type: file, path: foo}}",
    ] {
        #expect(throws: Problem.self) { try OfflineProfile(sample(invalid)) }
    }
}

@Test func templatePackValidation() throws {
    for bad in ["", "<html>", "*.com", "+.com", "+.safe.test\nMATCH,DIRECT", "1.2.3.4/0"] {
        #expect(throws: Problem.self) { try RulePack(key: "geosite/github", data: Data(bad.utf8)) }
    }
    #expect(throws: Problem.self) { try RulePack(key: "geoip/cn", data: Data("0.0.0.0/0".utf8)) }
    #expect(throws: Problem.self) { try RulePack.source("../unsafe") }
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: testKernel))) func templateMihomoPreflight()
    async throws
{
    let path = testKernel
    let home = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    for yaml in [single, inline, single + "\n" + inline, remote] {
        var p = sample(yaml)
        try p.template?.update(
            "geosite/github", with: RulePack(key: "geosite/github", data: Data("+.github.com\n".utf8)))
        try p.template?.update("geoip/cn", with: RulePack(key: "geoip/cn", data: Data("192.0.2.0/24\n".utf8)))
        for tun in [false, true] {
            let item = try await Engine.prepare(
                profile: p, path: path, directory: home, port: 7890,
                tunnelHandle: tun ? FileHandle.nullDevice : nil
            ) { _ in }
            item.stop()
        }
    }
}

private func accept(_ profile: Profile, in db: inout ProfileLibrary, choice: String = "One") throws {
    let id = try #require(profile.revision)
    try db.begin(
        Activation(
            revision: id, previous: db.current?.revision, running: false, mode: "rule", selections: [:],
            network: "test", proxy: false, tunnel: false, exclusions: [], version: "test", baseline: false))
    try db.commit(
        profile, verification: .init(checks: ["ok"], network: "test", mode: "rule", selections: ["Group": choice]))
}

@Test func templateMigrationAndModeRoundtrip() throws {
    let home = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    try Engine.directory(home)
    let key = SymmetricKey(size: .bits256)
    let store = ProfileStore(directory: home) { _ in key }
    var original = ProfileLibrary()
    var input = Profile(name: "Old", subscription: URL(string: "https://example.org"), yaml: single)
    input.overrides = ["DOMAIN,old.test,DIRECT"]
    let first = try #require(try original.stage(input))
    var p = try original.proposed(first)
    p.dnsAuthorization = DNSAuthorization(
        profileID: p.id, requested: "local", host: "127.0.0.1", port: 5300, scope: Data())
    try accept(p, in: &original, choice: "Full")
    original.schemaVersion = nil
    let sealed = try #require(try AES.GCM.seal(JSONEncoder().encode(original), using: key).combined)
    try sealed.write(to: home.appendingPathComponent("library.sealed"))
    var db = try store.library()
    #expect(try Data(contentsOf: home.appendingPathComponent("library-before-templates.sealed")) == sealed)
    #expect(try store.library() == db)
    #expect(db.current == p)
    let template = db.suggested(for: p)
    let custom = try db.stageMode(p, template: template, inheritHosts: true)
    #expect(custom.overrides == nil && custom.dnsAuthorization == p.dnsAuthorization)
    try accept(custom, in: &db, choice: "Custom")
    var fresh = custom
    fresh.yaml += "\ndns: {enable: false}\n"
    let change = try db.stage(fresh, downloadedAt: .now)
    #expect(change == nil && db.current?.yaml == fresh.yaml)
    let full = try db.stageMode(fresh, template: nil, inheritHosts: false)
    #expect(full.overrides == p.overrides)
    #expect(db.remembered(full)["Group"] == "Full")
    try accept(full, in: &db, choice: "Full")
    try store.saveLibrary(db)
    db = try store.library()
    #expect(db.trusts(full))
    let revoked = try db.stageMode(full, template: template, inheritHosts: false)
    #expect(db.remembered(revoked)["Group"] == "Custom")
    try accept(revoked, in: &db)
    #expect(!db.trusts(revoked))
    #expect(try db.proposed(#require(custom.revision)).inheritHosts == nil)
    #expect(db.templates.count == 1)
    #expect(throws: Problem.self) { try db.removeTemplate(template.id) }
}

@Test func sharedTemplatePinsEachProfileIndependently() throws {
    var db = ProfileLibrary()
    let first = try db.publish(RuleTemplate.balanced.copy(personal: true))
    var members = [Profile]()
    for name in ["A", "B"] {
        var p = Profile(name: name, yaml: single)
        p.template = first
        let id = try #require(try db.stage(p))
        let candidate = try db.proposed(id)
        try accept(candidate, in: &db)
        members.append(candidate)
    }
    var second = first
    second.rules = [.init(expression: "DOMAIN,example.org", target: "DIRECT")]
    second = try db.publish(second)
    #expect(second.version == 2)
    #expect(db.current?.template?.version == 1)
    db.skip(second, for: members[0])
    db = try JSONDecoder().decode(ProfileLibrary.self, from: JSONEncoder().encode(db))
    #expect(db.following(members[0]) == members[0])
    #expect(db.following(members[1]).template == second)
    var third = second
    third.ipv6 = true
    third = try db.publish(third)
    let next = db.following(members[0])
    #expect(next.template?.version == 3)
    let revision = try #require(try db.stage(next))
    let candidate = try db.proposed(revision)
    try accept(candidate, in: &db)
    #expect(db.current?.template == third)
    #expect(!db.isSkipped(candidate))
    #expect(throws: Problem.self) { try db.publish(second) }
    var bad = third
    bad.rules[0].target = "Unknown"
    #expect(throws: Problem.self) { try db.publish(bad) }
    bad = third
    bad.groups[0].target = bad.groups[2].name
    #expect(throws: Problem.self) { try db.publish(bad) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CLASHIT_TEST_RULE_PACKS"] == "1"))
func communityRulePackPreflight() async throws {
    var p = sample(single.replacingOccurrences(of: "192.0.2.1", with: "127.0.0.1"))
    var t = RuleTemplate.balanced
    for key in t.feeds {
        do { try await t.update(key, with: RulePack.download(key)) } catch {
            Issue.record("Failed rule list \(key)")
            continue
        }
    }
    p.template = t
    let home = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let item = try await Engine.prepare(
        profile: p, path: testKernel, directory: home,
        port: Engine.freePort()
    ) { _ in }
    defer { item.stop() }
    _ = try await item.start()
    let rules = try await item.api.rules()
    #expect(rules.filter { $0.payload.hasPrefix("clashit-") }.count == t.feeds.count)
}

// No external requests. The only node terminates CONNECT on this loopback
// fixture so that we can inspect the selected chain before closing the socket.
private func loopbackSocket(port: Int, listener: Bool) throws -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(port).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let status = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            listener
                ? bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                : connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard status == 0, !listener || listen(fd, 16) == 0 else {
        close(fd)
        throw POSIXError(.EIO)
    }
    return fd
}
private func readable(_ fd: Int32) -> Bool {
    var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    return poll(&event, 1, 2500) == 1
}
private func sendBytes(_ data: [UInt8], to fd: Int32) throws {
    guard data.withUnsafeBytes({ Darwin.send(fd, $0.baseAddress, $0.count, 0) }) == data.count else {
        throw POSIXError(.EIO)
    }
}
@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: testKernel))) func templateLoopbackRoutes()
    async throws
{
    let path = testKernel
    let home = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let port = try Engine.freePort()
    let listener = try loopbackSocket(port: port, listener: true)
    defer { close(listener) }
    var p = sample(
        """
        hosts: {entry.test: 127.0.0.1}
        proxies: [{name: Single, type: http, server: entry.test, port: \(port)}]
        """)
    var t = RuleTemplate.balanced
    let main = try #require(t.groups.first { $0.kind == .main }?.name)
    t.rules = [.init(expression: "DOMAIN,shared.test", target: main)]
    p.overrides = ["DOMAIN,shared.test," + (try #require(t.groups.first { $0.kind == .ai }?.name))]
    p.template = t
    let local = try Engine.freePort()
    let item = try await Engine.prepare(profile: p, path: path, directory: home, port: local) { _ in }
    defer { item.stop() }
    _ = try await item.start()
    let proxies = try await item.api.proxies()
    #expect(proxies[main]?.now == "Single")
    #expect(item.audit.mappedPeers["Single"] == ["127.0.0.1"])
    let examples: [(String, RouteKind)] = [
        ("github.com", .development), ("chatgpt.com", .ai), ("shared.test", .ai), ("www.youtube.com", .media),
        ("t.me", .telegram), ("other.test", .final),
    ]
    for (host, kind) in examples {
        let group = try #require(t.groups.first { $0.kind == kind }?.name)
        let client = try loopbackSocket(port: local, listener: false)
        defer { close(client) }
        var bytes = [UInt8](repeating: 0, count: 2048)
        if kind == .media {
            try sendBytes([5, 1, 0], to: client)
            try #require(readable(client))
            try #require(recv(client, &bytes, 2, 0) == 2)
            try sendBytes([5, 1, 0, 3, UInt8(host.utf8.count)] + Array(host.utf8) + [1, 187], to: client)
        } else {
            try sendBytes(Array("CONNECT \(host):443 HTTP/1.1\r\nHost: \(host):443\r\n\r\n".utf8), to: client)
        }
        var upstream: Int32 = -1
        defer { if upstream >= 0 { close(upstream) } }
        for _ in 0..<5 {
            try #require(readable(listener))
            upstream = Darwin.accept(listener, nil, nil)
            try #require(upstream >= 0)
            try #require(readable(upstream))
            let size = recv(upstream, &bytes, bytes.count, 0)
            try #require(size > 0)
            let request = String(decoding: bytes.prefix(size), as: UTF8.self)
            if request.contains(host) { break }
            // The URL-test group can race the first client request.
            #expect(request.contains("www.gstatic.com"))
            close(upstream)
            upstream = -1
        }
        try #require(upstream >= 0)
        try sendBytes(Array("HTTP/1.1 200 OK\r\n\r\n".utf8), to: upstream)
        try #require(readable(client))
        let sample = try await item.api.statistics()
        let match = try #require(sample.connections?.first { $0.metadata.host == host })
        #expect(match.chains?.first == "Single")
        #expect(match.chains?.contains(group) == true)
    }
}

@Test func sharedPacksSurviveArchivingAndRollback() throws {
    var db = ProfileLibrary()
    var template = RuleTemplate.balanced.copy()
    let pack = try RulePack(key: "geosite/github", data: Data("+.github.com\n".utf8))
    try template.update(pack.key, with: pack)
    try db.publish(template)
    var p = sample()
    p.template = template
    let id = try #require(try db.stage(p))
    let first = try db.proposed(id)
    try accept(first, in: &db)
    for i in 2...6 {
        template.summary = "v\(i)"
        template = try db.publish(template)
        _ = try db.stageUpdate(db.following(first))
        #expect(db.pending.count == 1)
    }
    let encoded = try db.archiveData()
    let root = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect((root["packData"] as? [String: Any])?.count == 1)
    #expect(try ProfileLibrary.openArchive(encoded) == db)
    let pending = try #require(db.pending.first?.profile)
    try accept(pending, in: &db)
    try accept(first, in: &db)
    #expect(db.isSkipped(first))
    #expect(db.following(first) == first)
    #expect(db.following(first, retry: true).template == template)
    #expect(try ProfileLibrary.openArchive(db.archiveData()) == db)
}

private func remoteLaunch(home: URL, source: Int, proxy: Bool = false) async throws -> Engine.Launch {
    let feed = "type: http, url: http://127.0.0.1:\(source)/feed, path: ./feed.yaml, interval: 3600"
    let yaml =
        proxy
        ? """
        proxy-providers:
          Slow: {\(feed)}
        proxy-groups: [{name: Test, type: select, proxies: [DIRECT], use: [Slow]}]
        rules: ["MATCH,DIRECT"]
        """
        : """
        rule-providers:
          Slow: {\(feed), behavior: domain}
        rules: ["RULE-SET,Slow,DIRECT", "MATCH,DIRECT"]
        """
    return try await Engine.prepare(
        profile: Profile(name: "Remote", yaml: "log-level: silent\n" + yaml),
        path: testKernel, directory: home, port: Engine.freePort()
    ) { _ in }
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: testKernel)), arguments: [false, true])
func providerStartupWaitsForForwarding(proxy: Bool) async throws {
    let home = URL.temporaryDirectory.appendingPathComponent("Remote feeds \(UUID())")
    defer { try? FileManager.default.removeItem(at: home) }
    let source = try Engine.freePort()
    let listener = try loopbackSocket(port: source, listener: true)
    defer { close(listener) }
    let item = try await remoteLaunch(home: home, source: source, proxy: proxy)
    defer { item.stop() }
    let feed = Task.detached {
        try #require(readable(listener))
        let fd = accept(listener, nil, nil)
        try #require(fd >= 0)
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
        var buffer = [UInt8](repeating: 0, count: 4096)
        try #require(readable(fd) && recv(fd, &buffer, buffer.count, 0) > 0)
        try await Task.sleep(for: .milliseconds(1200))
        let body =
            proxy
            ? "proxies:\n  - {name: Local, type: http, server: 127.0.0.1, port: 1}\n"
            : "payload:\n  - '+.example.org'\n"
        let response = "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        try sendBytes(Array(response.utf8), to: fd)
    }
    _ = try await item.start()
    let provider = try await item.api.providers(proxy ? .proxies : .rules).first { $0.name == "Slow" }
    #expect((proxy ? provider?.proxies?.count : provider?.ruleCount) == 1)
    try await feed.value
    #expect(try await Loopback.run(port: item.port, rounds: 1).bytes > 0)
    if !proxy && ProcessInfo.processInfo.environment["CLASHIT_NETWORK_TEST"] == "1" {
        for path in [ExitProof.Path.http, .socks] {
            let sample = try await ExitProof.verify(
                path, item: item, target: .standard, mode: .rule,
                proxies: item.api.proxies(), requireProxy: false)
            #expect(sample.node == "DIRECT")
        }
    }
}

private func checkProviderCleanup(_ item: Engine.Launch) throws {
    #expect(!item.process.isRunning)
    #expect(!FileManager.default.fileExists(atPath: item.directory.appendingPathComponent("core.pid").path))
    let names = try FileManager.default.contentsOfDirectory(atPath: item.file.deletingLastPathComponent().path)
    #expect(!names.contains { $0.hasPrefix(".clashit-ready-") || $0.hasPrefix("runtime-") })
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: testKernel)), arguments: [false, true])
func providerStartupFailedDownload(proxy: Bool) async throws {
    let home = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let item = try await remoteLaunch(home: home, source: 1, proxy: proxy)
    defer { item.stop() }
    do {
        _ = try await item.start(providerTimeout: .seconds(10))
        Issue.record("An unavailable provider was accepted")
    } catch let error as Problem {
        #expect(
            error.message
                == L10n.t(proxy ? "error.engine.proxyProvidersFailed" : "error.engine.ruleProvidersFailed"))
    }
    try checkProviderCleanup(item)
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: testKernel)), arguments: [false, true])
func providerStartupInterrupted(cancel: Bool) async throws {
    let home = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let source = try Engine.freePort()
    let listener = try loopbackSocket(port: source, listener: true)
    defer { close(listener) }
    let item = try await remoteLaunch(home: home, source: source)
    defer { item.stop() }
    let start = Task { try await item.start(providerTimeout: cancel ? .seconds(5) : .milliseconds(350)) }
    if cancel {
        for _ in 0..<100 where FileManager.default.fileExists(atPath: item.file.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(item.process.isRunning)
        #expect(!FileManager.default.fileExists(atPath: item.file.path))
        start.cancel()
    }
    do {
        _ = try await start.value
        Issue.record("A hung provider was accepted")
    } catch is CancellationError {
        #expect(cancel)
    } catch let error as Problem {
        #expect(!cancel && error.message == L10n.t("error.engine.providerTimeout"))
    }
    try checkProviderCleanup(item)
}

import ClashL10n
import CryptoKit
import Darwin
import Foundation
import SwiftUI
import Testing

@testable import ClashCore
@testable import Clashit

private func sampleProvider(count: Int, time: String = "2026-12-31T11:12:13.123456789+08:00") throws -> Provider {
    let json = """
        {"name":"Google","ruleCount":\(count),"updatedAt":"\(time)","vehicleType":"HTTP","url":"https://example.invalid/secret"}
        """
    return try JSONDecoder().decode(Provider.self, from: Data(json.utf8))
}

@Test func ruleSnapshotIsolationAndRecovery() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let a = UUID()
    let b = UUID()
    let store = RuleResourceStore(directory: root)
    try await store.save(RuleSnapshot(revision: a, providers: [try sampleProvider(count: 2)]))
    try await store.save(
        RuleSnapshot(revision: b, providers: [try sampleProvider(count: 3, time: "0001-01-01T00:00:00Z")]))
    let reopened = RuleResourceStore(directory: root)
    let first = try #require(await reopened.read(a)?.records["Google"])
    let second = try #require(await reopened.read(b)?.records["Google"])
    #expect(first.count == 2 && first.updated != nil)
    #expect(second.count == 3 && second.updated == nil)
    let url = root.appendingPathComponent("RuleSnapshots/\(a.uuidString).json")
    let saved = try Data(contentsOf: url)
    #expect(!String(decoding: saved, as: UTF8.self).contains("secret"))
    try saved.write(to: root.appendingPathComponent("RuleSnapshots/\(b.uuidString).json"))
    #expect(await reopened.read(b) == nil)
    try Data("bad".utf8).write(to: url)
    #expect(await reopened.read(a) == nil)
    try await reopened.remove([a, b])
    #expect(!FileManager.default.fileExists(atPath: url.path))
}

@Test func ruleSourceCacheOwnership() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID()
    var p = Profile(
        name: "Test",
        yaml: """
            proxy-providers:
              nodes: {type: http, path: ./shared}
            rule-providers:
              Google: {type: http, format: mrs, behavior: domain, path: ./d/google.mrs}
              Bad: {type: http, path: ../bad}
              Collision: {type: http, path: SHARED}
              Unknown: {type: http}
              Missing: {type: http, path: missing}
              Reserved: {type: http, path: GeoSite.dat}
              Redirect: {type: http, path: redirect/google.mrs}
              Local: {type: inline, behavior: domain, payload: [example.org]}
            rules: ["MATCH,DIRECT"]
            """)
    p.revision = id
    let home = root.appendingPathComponent("revisions/\(id.uuidString)")
    let d = home.appendingPathComponent("d")
    try Engine.directory(d)
    try Data([1, 2]).write(to: d.appendingPathComponent("google.mrs"))
    try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("redirect"), withDestinationURL: d)
    let store = RuleResourceStore(directory: root)
    let data = try await store.inventory(p, revision: id)
    #expect(data.sources.first(where: { $0.id == "Google" })?.format == "mrs")
    #expect(data.snapshot == nil)
    guard case .file(let info) = data.caches["Google"] else {
        Issue.record("Missing valid cache")
        return
    }
    #expect(info.size == 2)
    for key in ["Bad", "Collision", "Unknown", "Reserved", "Redirect"] {
        #expect(data.caches[key] == .unknown)
    }
    #expect(data.caches["Missing"] == .missing)
    #expect(data.caches["Local"] == RuleCache.none)
    await #expect(throws: Problem.self) { _ = try await store.inventory(p, revision: UUID()) }
}

@Test func templateInventoryUsesPinnedPackCounts() throws {
    var p = Profile(name: "Template", yaml: "proxies: [{name: Test, type: http, server: 127.0.0.1, port: 1}]")
    var template = RuleTemplate.balanced.copy()
    let key = "geosite/github"
    try template.update(key, with: RulePack(key: key, data: Data("+.github.com\n".utf8)))
    p.template = template
    let source = try #require(try OfflineProfile(p).ruleSources.first(where: { $0.id == RuleTemplate.key(key) }))
    #expect(source.packCount == 1 && source.type == "file")
    #expect(source.cachePath == template.packs[key]?.file)
}

@MainActor @Test func resourceTabRoutesAndLanguage() async throws {
    _ = NSApplication.shared
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let client = Client(directory: root)
    try client.preview([Profile(name: "First", yaml: Profile.example)])
    let active = client.active
    let pending = try #require(try client.library.stage(Profile(name: "Second", yaml: Profile.example)))
    client.showRuleResources()
    #expect(client.page == .geo && client.resourceTab == .rules && client.geoRevision == active.revision)
    for language in [AppLanguage.en, .zhHans] {
        await Localization.shared.withMainLanguage(language) {
            #expect(Page.geo.title == (language == .en ? "Rule Resources" : "规则资源"))
            let view = NSHostingView(rootView: GeoPage(client: client).frame(width: 640))
            #expect(view.fittingSize.width == 640)
            let request = ResourceRequest(
                revision: pending, target: .geo([.site], live: false),
                title: L10n.t("geo.download"), message: L10n.t("geo.replaceNote", "Second", "GeoSite.dat"),
                standard: {})
            let sheet = NSHostingView(rootView: ResourceUpdateSheet(client: client, request: request))
            #expect(sheet.fittingSize.width == 490 && sheet.fittingSize.height > 100)
            #expect(L10n.t("updateProxy.pin") == (language == .en ? "Choose node for this update" : "指定节点（仅本次）"))
        }
    }
    client.showGeo(pending)
    #expect(client.resourceTab == .geo && client.geoRevision == pending && client.active == active)
}

private let resourceCore = ProcessInfo.processInfo.environment["CLASHIT_TEST_MIHOMO"] ?? Engine.defaultPath

private func localFeed() throws -> (Int32, Int) {
    let port = try Engine.freePort()
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(port).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard result == 0, listen(fd, 8) == 0 else {
        close(fd)
        throw POSIXError(.EIO)
    }
    return (fd, port)
}

private func serveFeed(_ fd: Int32, fail: Bool = false, count: Int = 1) throws -> String {
    var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard poll(&event, 1, 8000) == 1 else { throw POSIXError(.ETIMEDOUT) }
    let peer = accept(fd, nil, nil)
    guard peer >= 0 else { throw POSIXError(.EIO) }
    defer { close(peer) }
    var on: Int32 = 1
    setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on)))
    var bytes = [UInt8](repeating: 0, count: 4096)
    event = pollfd(fd: peer, events: Int16(POLLIN), revents: 0)
    guard poll(&event, 1, 4000) == 1 else { throw POSIXError(.ETIMEDOUT) }
    let n = recv(peer, &bytes, bytes.count, 0)
    guard n > 0 else { throw POSIXError(.EIO) }
    let body = "payload:\n" + (0..<count).map { "  - '+.a\($0).test'\n" }.joined()
    let status = fail ? "503 Unavailable" : "200 OK"
    let response = "HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    _ = Array(response.utf8).withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) }
    return String(decoding: bytes.prefix(n), as: UTF8.self)
}

@MainActor @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: resourceCore)))
func resourceUpdateWithRealCore() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (fd, port) = try localFeed()
    defer { close(fd) }
    let client = Client(directory: root, localPort: try Engine.freePort())
    defer { client.forceStop() }
    try client.kernel.select(.external, externalPath: resourceCore)
    let p = Profile(
        name: "Local",
        yaml: """
            rule-providers:
              A: {type: http, path: ./a.yaml, url: http://127.0.0.1:\(port)/a, behavior: domain, interval: 3600}
              B: {type: http, path: ./b.yaml, url: http://127.0.0.1:\(port)/b, behavior: domain, interval: 3600}
              Local: {type: inline, behavior: domain, payload: ['+.inline.test']}
            rules: ["RULE-SET,A,DIRECT","RULE-SET,B,DIRECT","RULE-SET,Local,DIRECT","MATCH,DIRECT"]
            """)
    try client.preview([p, Profile(name: "Other", yaml: Profile.example)])
    let initial = Task.detached { for _ in 0..<2 { _ = try serveFeed(fd) } }
    try await client.start()
    try await initial.value
    let id = try #require(client.active.revision)
    let other = try #require(client.profiles.first(where: { $0.revision != id })?.revision)
    let process = try #require(client.launch?.process)
    let state = client.ruleResources
    await state.refresh(client)?.value
    #expect(state.live?.records["A"]?.count == 1)
    #expect(state.update(client, revision: id, names: ["Local"], process: process) == nil)
    #expect(state.update(client, revision: other, names: ["A"], process: process) == nil)
    let batch = Task.detached { [try serveFeed(fd, fail: true), try serveFeed(fd, count: 2)] }
    let job = try #require(state.update(client, revision: id, names: ["A", "B"], process: process))
    client.showGeo(other)
    await job.value
    let requests = try await batch.value
    #expect(requests[0].hasPrefix("GET /a ") && requests[1].hasPrefix("GET /b "))
    #expect(state.failures["A"] != nil && state.submitted == ["B"])
    #expect(state.live?.records["B"]?.count == 2)
    #expect(await state.store.read(other) == nil)
    let retry = Task.detached { try serveFeed(fd, count: 3) }
    await state.update(client, revision: id, names: ["A"], process: process)?.value
    #expect(try await retry.value.hasPrefix("GET /a "))
    #expect(state.failures.isEmpty && state.live?.records["A"]?.count == 3)
    try await client.stopAsync()
    #expect(state.live == nil)
    let history = await RuleResourceStore(directory: root).read(id)
    #expect(history?.records["A"]?.count == 3 && history?.records["B"]?.count == 2)
    #expect(history?.records["A"]?.updated != nil)

    // A new process may run exactly the same revision. An old confirmation must still expire.
    try await client.start()
    await state.refresh(client)?.value
    let replacement = try #require(client.launch?.process)
    #expect(state.update(client, revision: id, names: ["A"], process: process) == nil)
    let interrupted = try #require(state.update(client, revision: id, names: ["A", "B"], process: replacement))
    let pending = await Task.detached {
        var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&event, 1, 4000) == 1 ? accept(fd, nil, nil) : -1
    }.value
    defer { if pending >= 0 { close(pending) } }
    try #require(pending >= 0)
    client.forceStop()
    await interrupted.value
    #expect(!state.isUpdating && state.interrupted == id && state.live == nil)
    var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    #expect(poll(&event, 1, 0) == 0)
    #expect(await state.store.read(id)?.records["A"]?.count == 3)
}

@MainActor @Test func resourceTemplateGroupKeepsPriorVersionOnPartialFailure() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let key = SymmetricKey(size: .bits256)
    let store = ProfileStore(directory: dir) { _ in key }
    let client = Client(directory: dir, storage: store)
    let good = "geosite/github"
    let failed = "geosite/apple"
    var draft = RuleTemplate.balanced.copy()
    draft.disabled = Set(draft.feeds).subtracting([good, failed])
    let old = try RulePack(key: failed, data: Data("+.apple.com\n".utf8))
    try draft.update(failed, with: old)
    var first = Profile(name: "One", yaml: "proxies: [{name: Test, type: http, server: 127.0.0.1, port: 1}]")
    first.template = draft
    var second = Profile(name: "Two", yaml: first.yaml)
    second.template = draft
    try client.preview([first, second])
    try client.publish(draft, apply: false)
    let pinned = client.active
    func finish() async throws {
        for _ in 0..<200 where client.refreshingTemplate != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(client.refreshingTemplate == nil)
    }
    let pack = try RulePack(key: good, data: Data("+.github.com\n".utf8))
    client.refreshPacks(draft) { name in
        if name == good { return pack }
        throw URLError(.timedOut)
    }
    try await finish()
    let saved = try store.library()
    let latest = try #require(saved.templates.first(where: { $0.id == draft.id }))
    #expect(latest.version == draft.version + 1)
    #expect(latest.packs[good] == pack && latest.packs[failed] == old)
    #expect(saved.feedFailures?[draft.id] == [failed])
    #expect(saved.linked(draft.id).count == 2)
    #expect(client.active == pinned && saved.verified.allSatisfy { $0.template == draft })
    client.refreshPacks(latest) { name in name == good ? pack : old }
    try await finish()
    #expect(client.library.latestVersion(pinned) == latest.version)
    #expect(client.library.feedFailures?[draft.id] == [])
    client.refreshPacks(latest) { _ in throw URLError(.cannotConnectToHost) }
    try await finish()
    #expect(client.library.latestVersion(pinned) == latest.version)
    #expect(client.library.feedFailures?[draft.id] == [failed, good])
    #expect(client.active == pinned)
}

@Test func updateNodeSelectionAndCacheIsolation() throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID()
    var p = Profile(
        name: "Source",
        yaml: """
            proxies:
              - {name: Example, type: http, server: 127.0.0.1, port: 8080}
              - {name: Chain, type: http, server: 127.0.0.1, port: 8081, dialer-proxy: Example}
            proxy-providers:
              remote: {type: http, path: ./nodes.yaml, url: https://example.invalid/nodes}
            rules: ["MATCH,DIRECT"]
            """)
    p.revision = id
    let home = root.appendingPathComponent("revisions/\(id.uuidString)")
    try Engine.directory(home)
    let cache = home.appendingPathComponent("nodes.yaml")
    let body = "proxies: [{name: Example, type: http, server: 127.0.0.1, port: 8082}]"
    try Data(body.utf8).write(to: cache)
    let nodes = try ResourceNode.list(p, directory: root, port: 7890)
    #expect(nodes.count == 3)
    #expect(nodes.filter { $0.issue == nil }.count == 2)
    #expect(nodes.first(where: { $0.id.name == "Chain" })?.issue != nil)
    let cached = try #require(nodes.first(where: { $0.cached }))
    #expect(cached.id.provider == "remote" && cached.id.name == "Example")
    let rendered = String(decoding: try cached.configuration(port: 7891, password: "sample"), as: UTF8.self)
    #expect(rendered.contains("8082") && !rendered.contains("8081") && !rendered.contains("example.invalid"))
    try FileManager.default.removeItem(at: cache)
    try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: root)
    #expect(try !ResourceNode.list(p, directory: root, port: 7890).contains(cached))
}

@Test func updateJournalRestoresOldFilesAndRejectsConflicts() throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID()
    var profile = Profile(name: "Geo", yaml: Profile.example)
    profile.revision = id
    let store = GeoStore(directory: root, revision: id)
    let update = ResourceStaging(directory: root, revision: id)
    try store.install(Data("old".utf8), database: .site, replacing: nil)
    for db in [GeoDatabase.site, .ip] {
        try update.stage(Data("next".utf8), key: db.rawValue, path: db.rawValue, old: store.info(db), count: nil)
    }
    let entries = try update.entries()
    try update.install(entries, profile: profile)
    try update.checkInstalled(entries, providers: [])
    #expect(try ResourceStaging(directory: root, revision: id).recover())
    #expect(try Data(contentsOf: store.file(.site)) == Data("old".utf8))
    #expect(try store.info(.ip) == nil)
    #expect(try update.entries().isEmpty)
    try update.stage(
        Data("next".utf8), key: GeoDatabase.site.rawValue, path: GeoDatabase.site.rawValue, old: store.info(.site),
        count: nil)
    try store.install(Data("newer".utf8), database: .site, replacing: store.info(.site))
    #expect(throws: Problem.self) { try update.install(update.entries(), profile: profile) }
    #expect(try Data(contentsOf: store.file(.site)) == Data("newer".utf8))
}

private func proxyFeed(_ fd: Int32, count: Int) throws -> String {
    var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard poll(&event, 1, 12000) == 1 else { throw POSIXError(.ETIMEDOUT) }
    let peer = accept(fd, nil, nil)
    guard peer >= 0 else { throw POSIXError(.EIO) }
    defer { close(peer) }
    var yes: Int32 = 1
    setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
    func readHeader() throws -> String {
        var buffer = [UInt8](repeating: 0, count: 4096)
        event = pollfd(fd: peer, events: Int16(POLLIN), revents: 0)
        guard poll(&event, 1, 6000) == 1 else { throw POSIXError(.ETIMEDOUT) }
        let n = recv(peer, &buffer, buffer.count, 0)
        guard n > 0 else { throw POSIXError(.EIO) }
        return String(decoding: buffer.prefix(n), as: UTF8.self)
    }
    let connect = try readHeader()
    guard connect.hasPrefix("CONNECT ") else { throw POSIXError(.EIO) }
    func write(_ value: String) {
        _ = Array(value.utf8).withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) }
    }
    write("HTTP/1.1 200 Connection established\r\n\r\n")
    let request = try readHeader()
    let content = "payload:\n" + (0..<count).map { "  - '+.via\($0).test'\n" }.joined()
    write("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: \(content.utf8.count)\r\n\r\n\(content)")
    return request
}

@MainActor @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: resourceCore)))
func updatePinnedRouteAndRestart() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (origin, port) = try localFeed()
    let (proxy, proxyPort) = try localFeed()
    defer {
        close(origin)
        close(proxy)
    }
    let client = Client(directory: root, localPort: try Engine.freePort())
    defer { client.forceStop() }
    try client.kernel.select(.external, externalPath: resourceCore)
    let target = Profile(
        name: "Target",
        yaml: """
            rule-providers:
              A: {type: http, path: ./a.yaml, url: http://127.0.0.1:\(port)/a, behavior: domain, proxy: DIRECT, interval: 3600}
            rules: ["RULE-SET,A,REJECT","MATCH,DIRECT"]
            """)
    let source = Profile(
        name: "Source",
        yaml: """
            proxies: [{name: Test, type: http, server: 127.0.0.1, port: \(proxyPort)}]
            rules: ["MATCH,DIRECT"]
            """)
    try client.preview([target, source])
    let first = Task.detached { try serveFeed(origin) }
    try await client.start()
    _ = try await first.value
    let id = try #require(client.active.revision)
    let previous = client.launch?.process
    let other = try #require(client.profiles.first(where: { $0.revision != id }))
    let node = try #require(try ResourceNode.list(other, directory: root, port: client.port).first)
    let request = ResourceRequest(revision: id, target: .rules(["A"]), title: "", message: "", standard: nil)
    let server = Task.detached { try proxyFeed(proxy, count: 3) }
    let updates = client.resourceUpdates
    updates.start(client, request, node: node)
    await updates.task?.value
    #expect(updates.status == nil)
    try #require(updates.pending[id] == 1)
    #expect(try await server.value.hasPrefix("GET /a "))
    #expect(client.launch?.process === previous && updates.restart == id)
    try await client.applyResources(id)
    #expect(client.launch?.process !== previous && client.active.revision == id)
    #expect(try await client.launch?.api.providers(.rules).first?.ruleCount == 3)
    #expect(updates.pending[id] == nil)
    let staging = ResourceStaging(directory: root, revision: id)
    let payload = Data("payload:\n  - '+.next.test'\n".utf8)
    // Simulate a provider whose loaded count disagrees with its verified count.
    try staging.stage(payload, key: "A", path: "a.yaml", old: staging.info("a.yaml"), count: 2)
    do {
        try await client.applyResources(id)
        Issue.record("Expected the mismatched provider to roll back")
    } catch {
        #expect(error.localizedDescription == L10n.t("updateProxy.restored"))
    }
    #expect(client.running)
    #expect(try await client.launch?.api.providers(.rules).first?.ruleCount == 3)
    try staging.stage(payload, key: "A", path: "a.yaml", old: staging.info("a.yaml"), count: 1)
    try client.stop()
    updates.refreshPending(client)
    try await client.startRequested()
    #expect(try await client.launch?.api.providers(.rules).first?.ruleCount == 1)
    #expect(updates.pending[id] == nil)
    var pollSource = pollfd(fd: origin, events: Int16(POLLIN), revents: 0)
    #expect(poll(&pollSource, 1, 100) == 0)
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CLASHIT_GEO_DOWNLOAD_TEST"] == "1"))
func updateGeoViaLocalProxyWithStoppedCore() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try Engine.directory(root)
    let port = try Engine.freePort()
    let relay = Process()
    relay.executableURL = URL(fileURLWithPath: resourceCore)
    let config = root.appendingPathComponent("relay.yaml")
    let key = UUID().uuidString
    try Data("port: \(port)\nallow-lan: false\nauthentication: ['clashit:\(key)']\nrules: ['MATCH,DIRECT']\n".utf8)
        .write(to: config)
    relay.arguments = ["-d", root.path, "-f", config.path]
    relay.standardOutput = FileHandle.nullDevice
    relay.standardError = FileHandle.nullDevice
    try relay.run()
    defer {
        if relay.isRunning { relay.terminate() }
        relay.waitUntilExit()
    }
    let client = Client(directory: root, localPort: try Engine.freePort())
    defer { client.forceStop() }
    try client.kernel.select(.external, externalPath: resourceCore)
    let source = Profile(
        name: "Source",
        yaml: """
            proxies: [{name: Relay, type: http, server: 127.0.0.1, port: \(port), username: clashit, password: '\(key)'}]
            rules: ["GEOSITE,cn,REJECT","MATCH,DIRECT"]
            """)
    try client.preview([source])
    let node = try #require(try ResourceNode.list(client.active, directory: root, port: client.port).first)
    let target = try #require(try client.library.stage(Profile(name: "Pending", yaml: Profile.example)))
    let updates = client.resourceUpdates
    let job = ResourceRequest(
        revision: target, target: .geo([.site], live: false), title: "", message: "", standard: nil)
    try await Task.sleep(for: .milliseconds(300))
    updates.start(client, job, node: node)
    await updates.task?.value
    #expect(updates.status == nil)
    #expect(!client.running && client.active.revision != target)
    #expect(try GeoStore(directory: root, revision: target).info(.site) != nil)
    let active = try #require(client.active.revision)
    let pendingFile = try GeoStore(directory: root, revision: target).file(.site)
    let geo = GeoStore(directory: root, revision: active)
    try geo.install(Data(contentsOf: pendingFile), database: .site, replacing: nil)
    let original = try geo.info(.site)
    try await client.start()
    let running = ResourceRequest(
        revision: active, target: .geo([.site], live: true), title: "", message: "", standard: nil)
    updates.start(client, running, node: node)
    await updates.task?.value
    #expect(updates.status == nil && updates.restart == active)
    #expect(try geo.info(.site) == original)
    try await client.applyResources(active)
    #expect(try geo.info(.site) != original && client.running)
    #expect(try await client.launch?.api.rules().isEmpty == false)
    let route = try await ResourceTransport.open(node, core: resourceCore)
    defer { route.close() }
    let feed = "geosite/youtube"
    let contents = try await route.download(RulePack.source(feed), limit: 4_194_304, redirects: false)
    #expect(try RulePack(key: feed, data: contents).count > 0)
}

@MainActor @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: resourceCore)))
func updateBatchSwitchesNodeWithoutRedownloadingSuccesses() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (origin, port) = try localFeed()
    let (first, p1) = try localFeed()
    let (second, p2) = try localFeed()
    defer {
        close(origin)
        close(second)
    }
    let client = Client(directory: root, localPort: try Engine.freePort())
    defer { client.forceStop() }
    try client.kernel.select(.external, externalPath: resourceCore)
    let profile = Profile(
        name: "Test",
        yaml: """
            proxies:
              - {name: First, type: http, server: 127.0.0.1, port: \(p1)}
              - {name: Second, type: http, server: 127.0.0.1, port: \(p2)}
            rule-providers:
              A: {type: http, path: ./a.yml, url: http://127.0.0.1:\(port)/a, behavior: domain, interval: 3600}
              B: {type: http, url: http://127.0.0.1:\(port)/b, behavior: domain, interval: 3600}
            rules: ["RULE-SET,A,REJECT","RULE-SET,B,REJECT","MATCH,DIRECT"]
            """)
    try client.preview([profile])
    let seed = Task.detached { for _ in 0..<2 { _ = try serveFeed(origin) } }
    try await client.start()
    try await seed.value
    let id = try #require(client.active.revision)
    let nodes = try ResourceNode.list(client.active, directory: root, port: client.port)
    let updates = client.resourceUpdates
    let req = ResourceRequest(revision: id, target: .rules(["A", "B"]), title: "", message: "", standard: nil)
    let start = Task.detached {
        defer { close(first) }
        return try proxyFeed(first, count: 2)
    }
    updates.start(client, req, node: try #require(nodes.first))
    await updates.task?.value
    #expect(try await start.value.hasPrefix("GET /a "))
    #expect(updates.pending[id] == 1 && updates.restart == nil)
    let retry = try #require(updates.retry)
    let finish = Task.detached { try proxyFeed(second, count: 3) }
    updates.start(client, retry, node: try #require(nodes.last))
    await updates.task?.value
    #expect(try await finish.value.hasPrefix("GET /b "))
    #expect(updates.pending[id] == 2 && updates.restart == id)
    #expect(updates.retry == nil && updates.status == nil)
    try await client.applyResources(id)
    #expect(try await client.launch?.api.providers(.rules).compactMap(\.ruleCount) == [2, 3])
    var event = pollfd(fd: origin, events: Int16(POLLIN), revents: 0)
    #expect(poll(&event, 1, 100) == 0)
}

@Test func updateControllerRejectsLateCapturesAcrossCopies() async throws {
    let api = Controller(port: try Engine.freePort(), secret: "local")
    let capture = api
    api.invalidate()
    capture.invalidate()
    await #expect(throws: CancellationError.self) { _ = try await capture.providers(.rules) }
}

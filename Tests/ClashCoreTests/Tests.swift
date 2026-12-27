import CryptoKit
import Darwin
import ClashL10n
import Foundation
import Testing

@testable import ClashCore

@Test func configuration() throws {
    let source =
        Profile.example + """

            allow-lan: true
            mixed-port: 9000
            external-controller: 0.0.0.0:9090
            external-controller-unix: /tmp/remote.sock
            secret: unwanted
            tun: {enable: true}
            listeners: [{name: extra, type: http, port: 8888}]
            dns: {enable: true, listen: "0.0.0.0:53"}
            """
    #expect(throws: Problem.self) { try Configuration.render(source, port: 7890, controller: 9901, secret: "test") }
    let safe = source.components(separatedBy: "listeners:")[0]
    let yaml = try Configuration.render(safe, port: 7890, controller: 9901, secret: "test")
    #expect(yaml.contains("127.0.0.1:9901"))
    #expect(yaml.contains("mixed-port: 7890"))
    #expect(yaml.contains("allow-lan: false"))
    for key in ["0.0.0.0", "listen", "unwanted", "tun:", "remote.sock"] { #expect(!yaml.contains(key)) }
    #expect(throws: Problem.self) {
        try Configuration.render("invalid", port: 7890, controller: 9901, secret: "test")
    }
    #expect(throws: Problem.self) { try Configuration.render(source, port: 7890, controller: 7890, secret: "test") }
}

@Test func restoreProxy() throws {
    let current: [String: Any] = [
        "HTTPEnable": 1, "HTTPProxy": "old", "HTTPPort": 9999,
        "ExceptionsList": ["example.org"], "SOCKSEnable": 0,
    ]
    var next = try ProxySettings.enabled(current, port: 7890)
    #expect(next["HTTPSProxy"] as? String == "127.0.0.1")
    #expect(next["SOCKSPort"] as? Int == 7890)
    #expect((ProxySettings.restore(next, previous: current, port: 7890) as NSDictionary).isEqual(to: current))
    next["HTTPProxy"] = "changed"
    let restored = ProxySettings.restore(next, previous: current, port: 7890)
    #expect(restored["HTTPProxy"] as? String == "changed")
    #expect(restored["HTTPSPort"] == nil)
    #expect(throws: Problem.self) { try ProxySettings.enabled(["ProxyAutoConfigEnable": 1], port: 7890) }
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: Engine.defaultPath)))
func liveMihomo() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let port = try Engine.freePort()
    let group = "香港 / 🇭🇰#1"
    let profile = Profile(name: "Test", yaml: Profile.example.replacingOccurrences(of: "Default", with: group))
    let launch = try await Engine.prepare(profile: profile, path: Engine.defaultPath, directory: dir, port: port) {
        print($0)
    }
    defer { launch.stop() }
    _ = try await launch.start()
    #expect(!FileManager.default.fileExists(atPath: launch.file.path))
    let api = launch.api
    for _ in 0..<80 {
        if (try? await api.version()) != nil { break }
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(try await !api.version().isEmpty)
    #expect(try await api.mode() == .rule)
    var changed = profile
    changed.overrides = ["DOMAIN,example.org,REJECT"]
    let validation = try await Engine.prepare(
        profile: changed, path: Engine.defaultPath, directory: dir, port: port
    ) { _ in }
    validation.stop()
    try await launch.reload(changed)
    let rules = try await api.rules()
    #expect(rules.count == 2)
    #expect(rules.first?.payload == "example.org")
    #expect(rules.first?.proxy == "REJECT")
    #expect(try await Loopback.run(port: port, rounds: 2).bytes > 0)
    try await api.changeMode(.global)
    #expect(try await api.mode() == .global)
    try await api.select(group: group, name: "REJECT")
    #expect(try await api.proxies()[group]?.now == "REJECT")
    try await api.changeMode(.direct)
    try await checkTunnel(port: port, api: api)
    #expect(throws: Problem.self) { try Engine.freePort(port) }
}

// CONNECT to a loopback listener, then verify the live connection can be identified and closed.
private func checkTunnel(port: Int, api: Controller) async throws {
    func address(_ port: Int, action: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { action($0, socklen_t($0.pointee.sa_len)) }
        }
    }
    let server = socket(AF_INET, SOCK_STREAM, 0)
    let client = socket(AF_INET, SOCK_STREAM, 0)
    defer {
        close(server)
        close(client)
    }
    let dest = try Engine.freePort()
    try #require(address(dest) { bind(server, $0, $1) } == 0)
    try #require(listen(server, 1) == 0)
    try #require(address(port) { connect(client, $0, $1) } == 0)
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let host = "127.0.0.1:\(dest)"
    let data = Array("CONNECT \(host) HTTP/1.1\r\nHost: \(host)\r\n\r\n".utf8)
    try #require(send(client, data, data.count, 0) == data.count)
    var reply = [UInt8](repeating: 0, count: 256)
    let count = recv(client, &reply, reply.count, 0)
    try #require(count > 0)
    try #require(String(decoding: reply.prefix(count), as: UTF8.self).contains("200"))
    var pending = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
    try #require(poll(&pending, 1, 3000) == 1)
    let remote = accept(server, nil, nil)
    try #require(remote >= 0)
    defer { close(remote) }
    setsockopt(remote, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    let payload = Array("hello".utf8)
    try #require(send(client, payload, payload.count, 0) == payload.count)
    try #require(recv(remote, &reply, payload.count, MSG_WAITALL) == payload.count)
    #expect(Array(reply.prefix(payload.count)) == payload)
    try #require(send(remote, payload, payload.count, 0) == payload.count)
    try #require(recv(client, &reply, payload.count, MSG_WAITALL) == payload.count)
    #expect(Array(reply.prefix(payload.count)) == payload)
    let stats = try await api.statistics()
    let item = try #require(stats.connections?.first(where: { $0.metadata.destinationPort == String(dest) }))
    try await api.disconnect(item.id)
    #expect(recv(remote, &reply, 1, 0) == 0)
    for _ in 0..<20 {
        if try await api.statistics().connections?.contains(where: { $0.id == item.id }) != true { return }
        try await Task.sleep(for: .milliseconds(50))
    }
    Issue.record("connection remained open after DELETE")
}

@Test func vaultMigration() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Engine.directory(dir)
    defer { try? FileManager.default.removeItem(at: dir) }
    let secret = SymmetricKey(size: .bits256)
    let store = ProfileStore(directory: dir) { _ in secret }
    let old = dir.appendingPathComponent("profiles.json")
    let item = Profile(
        name: "Test", subscription: URL(string: "https://example.org/secret-token"), yaml: Profile.example)
    try JSONEncoder().encode([item]).write(to: old)
    #expect(try store.load() == [item])
    #expect(!FileManager.default.fileExists(atPath: old.path))
    let sealed = try Data(contentsOf: dir.appendingPathComponent("profiles.sealed"))
    #expect(sealed.range(of: Data("secret-token".utf8)) == nil)
    let locked = ProfileStore(directory: dir) { _ in throw Problem("locked") }
    #expect(throws: Problem.self) { try locked.save([]) }
    #expect(try store.load() == [item])
}

@Test func adapterAndRateCounter() {
    let adapter = Adapter.current()
    if !adapter.name.isEmpty { #expect(adapter.received + adapter.sent > 0) }
    var meter = Meter()
    let t = Date()
    meter.record(time: t, down: 100, up: 30)
    meter.record(time: t.addingTimeInterval(2), down: 400, up: 170)
    #expect(meter.points.last?.down == 150)
    #expect(meter.points.last?.up == 70)
    meter.record(time: t.addingTimeInterval(3), down: 20, up: 5)
    #expect(meter.points.isEmpty)
    #expect(meter.download == 300)
}

@Test func usageAndHistory() throws {
    func snapshot(_ bytes: Int) throws -> Statistics {
        let c =
            #"{"id":"1","chains":["DIRECT","US"],"download":\#(bytes),"upload":20,"metadata":{"host":"example.org","process":"Safari"}}"#
        let json = #"{"downloadTotal":100,"uploadTotal":20,"connections":[\#(bytes >= 0 ? c : "")]}"#
        return try JSONDecoder().decode(Statistics.self, from: Data(json.utf8))
    }
    var book = Ledger()
    book.record(try snapshot(10))
    book.record(try snapshot(100))
    book.record(try snapshot(-1))
    #expect(book.live.isEmpty)
    #expect(book.recent.first?.connection.route == "US  →  DIRECT")
    #expect(book.ranking(.policy).first?.id == "US")
    #expect(book.ranking(.process).first?.count == 1)
    #expect(book.ranking(.host).first?.total == 120)
}

@Test func quotaParsing() {
    let quota = Quota("upload=200; download=100; total=1024; expire=1800000000")
    #expect(quota?.used == 300)
    #expect(quota?.total == 1024)
    #expect(quota?.expiry != nil)
    #expect(Quota("malformed") == nil)
}

@Test func invalidYAMLPosition() {
    do {
        _ = try Configuration.render("rules: [", port: 17890, controller: 20000, secret: "fixture")
        Issue.record("malformed document was accepted")
    } catch {
        #expect(error.localizedDescription == L10n.t("error.yaml.syntaxLocation", 1, 9) || error.localizedDescription.contains("1"))
        #expect(!error.localizedDescription.contains("rules: ["))
    }
}

@Test func optInRefreshAndBackoff() {
    var profile = Profile(name: "test", subscription: URL(string: "https://example.org/"), yaml: Profile.example)
    let later = profile.updated.addingTimeInterval(3601)
    #expect(!profile.dueForRefresh(at: later, lastAttempt: nil))
    profile.refreshHours = 1
    #expect(profile.dueForRefresh(at: later, lastAttempt: nil))
    #expect(!profile.dueForRefresh(at: later, lastAttempt: later.addingTimeInterval(-120)))
    #expect(profile.dueForRefresh(at: later, lastAttempt: later.addingTimeInterval(-901)))
    profile.subscription = nil
    #expect(!profile.dueForRefresh(at: later, lastAttempt: nil))
}

import CryptoKit
import Foundation
import ProcessSupport
import Testing
import Yams

@testable import ClashCore

@Test func deadlineAndDNSAreDistinct() throws {
    #expect(ProbeFailure.classify(APIError(status: 504, detail: "unavailable")) == .timeout)
    #expect(ProbeFailure.classify(APIError(status: 503, detail: "An error occurred in the delay test")) == .unknown)
    #expect(ProbeFailure.classify(URLError(.timedOut)) == .control)
    #expect(ProbeFailure.classify(Problem("connect error: EOF")) == .reset)
    #expect(ProbeFailure.classify(Problem("connect error: context deadline exceeded")) == .timeout)
    #expect(ProbeFailure.classify(Problem("connect error: REALITY verification failed")) == .reality)
    #expect(ProbeFailure.classify(Problem("connect error: TLS handshake failed")) == .handshake)
    #expect(ProbeFailure.classify(Problem("dns resolve failed: couldn't find ip")) == .resolve)
    #expect(
        DNSRepair.endpoint(
            in:
                "[TCP] dial Group --> test.com:443 error: entry.example.org:12022 connect error: dns resolve failed: couldn't find ip"
        ) == "entry.example.org")
    #expect(DNSRepair.endpoint(in: "dns resolve failed: couldn't find ip") == nil)
    #expect(throws: Problem.self) { try ProbeTarget("file:///etc/passwd", seconds: 5) }
    #expect(throws: Problem.self) { try ProbeTarget("https://user:password@example.org", seconds: 3) }
    #expect(throws: Problem.self) { try ProbeTarget("https://example.org", seconds: 31) }
}

@Test func dnsOnlyAffectsRuntimeAndOwnedTunnel() throws {
    let yaml = """
        mode: rule
        dns:
          enable: true
          listen: :7891
          nameserver: [192.0.2.12]
          proxy-server-nameserver: [192.0.2.30]
          proxy-server-nameserver-policy: {test.example: 192.0.2.31}
        tun: {enable: true, file-descriptor: 57}
        rules: [MATCH]
        """
    func output(_ tun: Bool) throws -> Node {
        var p = Profile(name: "test", yaml: yaml)
        p.dnsAuthorization = try Configuration.audit(p, port: 7889).listener
        let rendered = try Configuration.render(
            p, port: 7889, controller: 9899, secret: "abc", tunnel: tun)
        let node = try compose(yaml: rendered)
        return try #require(node)
    }
    let original = try output(false)
    #expect(original["tun"] == nil)
    #expect(original["dns"]?["proxy-server-nameserver"]?.sequence?.first?.string == "192.0.2.30")
    let changed = try output(true)
    #expect(changed["dns"]?["listen"]?.string == "127.0.0.1:7891")
    #expect(changed["dns"]?["proxy-server-nameserver"]?.sequence?.first?.string == "192.0.2.30")
    #expect(changed["dns"]?["proxy-server-nameserver-policy"]?["test.example"]?.string == "192.0.2.31")
    #expect(changed["dns"]?["nameserver"]?.sequence?.first?.string == "192.0.2.12")
    #expect(changed["tun"]?["file-descriptor"]?.int == 3)
    #expect(changed["tun"]?["dns-hijack"]?.sequence?.compactMap(\.string) == ["any:53", "tcp://any:53"])
    let direct = try Configuration.render(
        Profile.local.yaml, port: 7889, controller: 9899, secret: "abc", tunnel: true)
    #expect(try compose(yaml: direct)?["tun"]?["dns-hijack"]?.sequence?.isEmpty == true)
    #expect(changed["tun"]?["auto-route"]?.bool == false)
    #expect(try output(false) == original)
}

@Test func offlineNoLiveState() throws {
    var profile = Profile(
        name: "Demo",
        yaml: """
            proxies: [{name: Test, type: http, server: node.example, port: 1234}]
            proxy-providers: {Remote: {type: http}}
            proxy-groups: [{name: Policy, type: select, proxies: [Test,DIRECT], use: [Remote]}]
            rules:
              - MATCH,Policy
            """)
    profile.overrides = ["DOMAIN,test.example,REJECT"]
    let preview = try OfflineProfile(profile)
    #expect(preview.servers["Test"] == "node.example")
    #expect(!preview.usesIPAddress("Test"))
    var ip = profile
    ip.yaml = profile.yaml.replacingOccurrences(of: "node.example", with: "192.0.2.2")
    #expect(try OfflineProfile(ip).usesIPAddress("Test"))
    ip.yaml = profile.yaml.replacingOccurrences(of: "node.example", with: "'2001:db8::3'")
    #expect(try OfflineProfile(ip).usesIPAddress("Test"))
    #expect(preview.groups.first?.members == ["Test", "DIRECT"])
    #expect(preview.groups.first?.providers == ["Remote"])
    #expect(preview.rules == ["DOMAIN,test.example,REJECT", "MATCH,Policy"])
    #expect(preview.priorityCount == 1)
}

private func sample(_ count: Int, host: String = "private.example") throws -> Statistics {
    try JSONDecoder().decode(
        Statistics.self,
        from: Data(
            """
            {"downloadTotal":\(count),"uploadTotal":\(count),"connections":[{"id":"ABC","metadata":{"network":"tcp","process":"Safari","host":"\(host)","sourceIP":"127.0.0.1","destinationIP":"203.0.113.7"},"chains":["Secret","Test"],"download":\(count),"upload":\(count)}]}
            """.utf8))
}

@Test func historyRollsAndSeparatesProfiles() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Engine.directory(dir)
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()
    let a = UUID()
    let b = UUID()
    let old = Calendar.current.date(byAdding: .day, value: -29, to: now)!
    let future = Calendar.current.date(byAdding: .day, value: 1, to: now)!
    let store = HistoryStore(directory: dir)
    var ledger = Ledger()
    store.record(ledger.record(try sample(100)), profile: a, time: old)
    store.record(ledger.record(try sample(120)), profile: a, time: now)
    store.record(ledger.record(try sample(120)), profile: a, time: now)
    ledger = Ledger()
    store.record(ledger.record(try sample(50, host: "")), profile: b, time: now)
    store.flush()
    let reopened = HistoryStore(directory: dir)
    let totals = try await reopened.read(profile: a, range: .all, dimension: .policy, now: now)
    #expect(totals.download == 120)
    #expect(totals.rows.first?.total == 240)
    #expect(totals.points.count == 2)
    let second = try await reopened.read(profile: b, range: .all, dimension: .host, now: now)
    #expect(second.rows.first?.id == "未知域名")
    #expect(second.rows.first?.total == 100)
    let rolled = try await reopened.read(profile: a, range: .all, dimension: .process, now: future)
    #expect(rolled.upload == 20)
    #expect(rolled.rows.first?.id == "Safari")
    try reopened.clear()
    let cleared = try await reopened.read(profile: b, range: .all, dimension: .host)
    #expect(cleared.rows.isEmpty && cleared.points.isEmpty)
}

@Test func filtersAndRedaction() throws {
    var ledger = Ledger()
    ledger.record(try sample(15))
    let row = try #require(ledger.live["ABC"])
    var filter = ConnectionFilter()
    filter.process = "saf"
    filter.policy = "test"
    filter.network = "tcp"
    #expect(filter.matches(row.connection))
    filter.network = "udp"
    #expect(!filter.matches(row.connection))
    let text = String(decoding: ConnectionFilter.export([row]), as: UTF8.self)
    for secret in ["private", "127.0", "203.0", "Safari", "ABC", "Secret", "Test"] {
        #expect(!text.contains(secret))
    }
    #expect(text.contains("live,tcp,app1,host2,policy3,15,15"))
}

@Test func retainsManualDisable() {
    let current: [String: Any] = ["HTTPEnable": 0, "HTTPProxy": "127.0.0.1", "HTTPPort": 9991]
    let recovered = ProxySettings.restore(current, previous: ["HTTPEnable": 1, "HTTPProxy": "prior"], port: 9991)
    #expect(recovered["HTTPEnable"] as? Int == 0)
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: Engine.defaultPath)))
func liveProviderAndDNS() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let profile = Profile(
        name: "Local",
        yaml: """
            dns:
              enable: true
              nameserver: [system]
            proxy-providers:
              Sandbox:
                type: inline
                payload:
                  - {name: Missing, type: http, server: 127.0.0.1, port: 1}
            proxy-groups:
              - {name: Demo, type: select, proxies: [DIRECT], use: [Sandbox]}
            rules:
              - MATCH,Demo
            """)
    let item = try await Engine.prepare(
        profile: profile, path: Engine.defaultPath, directory: dir, port: Engine.freePort()
    ) { _ in }
    defer { item.stop() }
    _ = try await item.start()
    let records = try await item.api.providers(.proxies)
    #expect(records.contains { $0.name == "Sandbox" && $0.proxies?.first?.name == "Missing" })
    _ = try await item.api.providers(.rules)
    try await item.api.flushDNS()
    let result = await item.api.measure("Missing", target: try ProbeTarget("https://127.0.0.1:1/", seconds: 2))
    guard case .failure(let error) = result else {
        Issue.record("Closed endpoint succeeded")
        return
    }
    #expect(error != .timeout)
}

// Explicit local opt-in. No vault writes, controller credentials, endpoints or subscription URLs in output.
@Test(.enabled(if: ProcessInfo.processInfo.environment["CLASHIT_VALIDATE_PROFILES"] == "1"))
func localProfiles() async throws {
    let home = URL.applicationSupportDirectory.appendingPathComponent("Clashit", isDirectory: true)
    guard FileManager.default.fileExists(atPath: home.appendingPathComponent("profiles.sealed").path) else {
        return
    }
    let store = ProfileStore(directory: home)
    let list = try store.load()
    for (index, profile) in list.enumerated() {
        let offline = try OfflineProfile(profile)
        guard
            let name = offline.groups.flatMap(\.members).first(where: { offline.servers[$0] != nil })
                ?? offline.servers.keys.sorted().first
        else { continue }
        let isIP = offline.usesIPAddress(name)
        let label = "Profile \(index+1) ipLiteral=\(isIP)"
        // Compare the actual node definitions in memory. Never stringify a difference into the test log.
        do {
            let saved = try compose(yaml: profile.yaml)?["proxies"]
            if try Configuration.audit(profile, port: 17871).needsConsent { continue }
            for tun in [false, true] {
                let yaml = try Configuration.render(
                    profile.yaml, port: 17871, controller: 17872, secret: "test", tunnel: tun)
                let unchanged = try compose(yaml: yaml)?["proxies"] == saved
                #expect(unchanged)
            }
        } catch {
            Issue.record("Unable to compare node definitions")
        }
        let trials = Int(ProcessInfo.processInfo.environment["CLASHIT_PROFILE_TRIALS"] ?? "") ?? 1
        for _ in 0..<min(3, max(1, trials)) {
            do {
                let ms = try await DNSRepair.verify(
                    profile: profile, path: Engine.defaultPath, node: name, target: .standard)
                print("\(label) candidate verified: \(ms) ms")
            } catch let reason as ProbeFailure {
                print(label + " " + reason.rawValue)
            } catch let failure as Problem {
                let message = failure.message
                let safe = ["当前节点已能", "未复现", "网页访问成功", "验证未通过", "测试站连接超时", "候选设置未通过"]
                print(label + " " + (safe.contains(where: message.hasPrefix) ? message : "candidate not verified"))
            } catch { print("\(label) probe unavailable") }
        }
    }
}

@Test func repairRequiresIndependentHTTPSResponses() async throws {
    var attempts = [true, false, false].makeIterator()
    #expect(try await !DNSRepair.stableHTTPS { attempts.next()! })
    attempts = [false, true, true].makeIterator()
    #expect(try await DNSRepair.stableHTTPS { attempts.next()! })
    attempts = [true, true].makeIterator()
    #expect(try await DNSRepair.stableHTTPS { attempts.next()! })
    attempts = [false, false].makeIterator()
    #expect(try await !DNSRepair.stableHTTPS { attempts.next()! })
}

// Two ordinary user-mode cores. The inner one is a known-working proxy.
// The outer one starts with an intentionally unavailable node-name resolver.
@Test(.enabled(if: ProcessInfo.processInfo.environment["CLASHIT_NETWORK_TEST"] == "1"))
func repairEndToEnd() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let port = try Engine.freePort()
    let direct = try await Engine.prepare(profile: .local, path: Engine.defaultPath, directory: dir, port: port) {
        _ in
    }
    defer { direct.stop() }
    _ = try await direct.start()
    let profile = Profile(
        name: "test",
        yaml: """
            dns:
              enable: true
              use-system-hosts: false
              nameserver: [system]
              proxy-server-nameserver: [127.0.0.1:9]
            proxies:
              - {name: TestProxy, type: http, server: localhost., port: \(port)}
            proxy-groups:
              - {name: Test, type: select, proxies: [TestProxy]}
            rules:
              - MATCH,Test
            """)
    await #expect(throws: (any Error).self) {
        try await DNSRepair.verify(profile: profile, path: Engine.defaultPath, node: "TestProxy", target: .standard)
    }

    // The verifier uses a temporary core. Check the saved profile on a fresh
    // launch, with the original rules and a second, untouched profile.
    let key = SymmetricKey(size: .bits256)
    var repaired = profile
    let dnsPort = try Engine.freePort()
    repaired.yaml = profile.yaml.replacingOccurrences(of: "127.0.0.1:9", with: "127.0.0.1:\(dnsPort)")
        .replacingOccurrences(of: "enable: true", with: "enable: true\n  listen: 127.0.0.1:\(dnsPort)")
    repaired.dnsAuthorization = try Configuration.audit(repaired, port: port).listener
    try ProfileStore(directory: dir, key: { _ in key }).save([repaired, .local])
    let saved = try ProfileStore(directory: dir, key: { _ in key }).load()
    try #require(saved == [repaired, .local])
    #expect(saved[0].yaml == repaired.yaml)
    let mixed = try Engine.freePort()
    let restarted = try await Engine.prepare(
        profile: saved[0], path: Engine.defaultPath, directory: dir, port: mixed
    ) { _ in }
    defer { restarted.stop() }
    _ = try await restarted.start()
    #expect(try await restarted.api.mode() == .rule)
    #expect(try await restarted.api.proxies()["Test"]?.now == "TestProxy")
    try await restarted.audit.checkDNS(target: "www.gstatic.com", server: "localhost")
    for path in [ExitProof.Path.http, .socks] {
        let sample = try await ExitProof.verify(
            path, item: restarted, target: .standard, mode: .rule,
            proxies: restarted.api.proxies(), requireProxy: true)
        #expect(sample.node == "TestProxy")
    }
    for scheme in ["http", "socks5h"] {
        let request = Process()
        request.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        request.arguments = [
            "-q", "--noproxy", "", "--proxy", "\(scheme)://127.0.0.1:\(mixed)",
            "--max-time", "8", "--silent", "--output", "/dev/null", "--write-out", "%{http_code}",
            "--", ProbeTarget.standard.url.absoluteString,
        ]
        let output = Pipe()
        request.standardOutput = output
        try #require(try await ChildProcess(request).run(timeout: 10))
        let status = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(status == "204", "HTTPS via \(scheme)")
    }
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: Engine.defaultPath)))
func tunnelPayloadPassesMihomoValidationWithoutOpeningRoutes() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let launch = try await Engine.prepare(
        profile: .local, path: Engine.defaultPath, directory: dir, port: Engine.freePort(),
        tunnelHandle: FileHandle.nullDevice
    ) { _ in }
    defer { launch.stop() }
    let runtime = try String(contentsOf: launch.file, encoding: .utf8)
    #expect(runtime.contains("file-descriptor: 3"))
    #expect(runtime.contains("auto-route: false"))
    #expect(!launch.process.isRunning)
}

@Test func boundedWorkerExit() async throws {
    for i in 0..<12 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: i.isMultiple(of: 2) ? "/usr/bin/true" : "/usr/bin/false")
        let success = try await ChildProcess(process).run(timeout: 2)
        #expect(success == i.isMultiple(of: 2))
        #expect(!process.isRunning)
    }
    let sleeping = Process()
    sleeping.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeping.arguments = ["10"]
    let ended = try await ChildProcess(sleeping).run(timeout: 0.12)
    #expect(!ended)
    #expect(!sleeping.isRunning)
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: Engine.defaultPath)))
func repeatedStopOnAnotherWorker() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    for _ in 0..<6 {
        let item = try await Engine.prepare(
            profile: .local, path: Engine.defaultPath, directory: dir, port: Engine.freePort()
        ) { _ in }
        defer { item.stop() }
        _ = try await item.start()
        await Task.detached { item.stop() }.value
        #expect(!item.process.isRunning)
    }
}

@Test func refuseExistingServicesBeforeTunnel() throws {
    try ProxySettings.requireInactive([:])
    try ProxySettings.requireInactive(["HTTPEnable": 0, "SOCKSEnable": 0])
    for key in ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"] {
        #expect(throws: Problem.self) { try ProxySettings.requireInactive([key: 1]) }
    }
}

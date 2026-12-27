import Foundation
import Network
import ProcessSupport
import Yams

struct APIError: LocalizedError {
    let status: Int
    let detail: String
    var errorDescription: String? { "Mihomo \(status) · \(detail)" }
}

public struct ProbeTarget: Equatable, Sendable {
    public let url: URL
    public let milliseconds: Int
    public static let standard = try! Self("https://www.gstatic.com/generate_204", seconds: 5)
    public init(_ string: String, seconds: Int) throws {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
            ["https", "http"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
            url.user == nil, url.password == nil, url.fragment == nil, (1...30).contains(seconds)
        else { throw Problem("请填写不含账号和密码的 HTTP 或 HTTPS 地址，超时范围 1–30 秒。") }
        self.url = url
        milliseconds = seconds * 1000
    }
}

public enum ProbeFailure: String, LocalizedError, Sendable {
    case dns = "节点 DNS 失败"
    case resolve = "域名解析失败"
    case timeout = "超时"
    case connection = "连接失败"
    case handshake = "握手失败"
    case reality = "REALITY 验证失败"
    case refused = "连接被拒绝"
    case reset = "连接中断"
    case response = "测试站响应异常"
    case control = "控制器未响应"
    case unknown = "测速失败"
    public var errorDescription: String? {
        if self == .reality {
            return "节点的 REALITY 握手验证失败。请更新订阅，核对服务器名称（SNI）、公钥和 Short ID 是否与服务端一致。已保留原 DNS 设置。"
        }
        return rawValue
    }
    public static func classify(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        if error is URLError { return .control }
        let text = error.localizedDescription.lowercased()
        if (error as? APIError)?.status == 504 || text.contains("timeout") || text.contains("timed out")
            || text.contains("deadline exceeded")
        {
            return .timeout
        }
        if text.contains("dns resolve failed") || text.contains("no such host") { return .resolve }
        if text.contains("connection refused") { return .refused }
        if text.contains("reality verification") || text.contains("reality authentication") { return .reality }
        if text.contains("handshake") || text.contains("certificate") || text.contains("x509:") {
            return .handshake
        }
        if text.contains("connection reset") || text.contains(" eof") || text.contains("broken pipe") {
            return .reset
        }
        if text.contains("connect error") || text.contains("network is unreachable")
            || text.contains("no route to host")
        {
            return .connection
        }
        if text.contains("status code") || text.contains("unexpected status") { return .response }
        return .unknown
    }
}

public struct Provider: Decodable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case proxies, rules }
    public var id: String { name }
    public let name: String
    public let vehicleType: String?
    public let ruleCount: Int?
    public let proxies: [Proxy]?
    public let updatedAt: String?
}

extension Controller {
    public func measure(_ name: String, target: ProbeTarget) async -> Result<Int, ProbeFailure> {
        do { return .success(try await latency(name, test: target)) } catch { return .failure(.classify(error)) }
    }

    public func providers(_ kind: Provider.Kind) async throws -> [Provider] {
        struct List: Decodable { let providers: [String: Provider] }
        let data = try await request("/providers/\(kind.rawValue)")
        return try JSONDecoder().decode(List.self, from: data).providers.values
            .filter { $0.vehicleType?.lowercased() != "compatible" }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func update(_ kind: Provider.Kind, name: String, health: Bool = false) async throws {
        guard !health || kind == .proxies, !["", ".", ".."].contains(name) else { throw Problem("无效的集合。") }
        let path = "/providers/\(kind.rawValue)/\(segment(name))"
        _ = try await request(path + (health ? "/healthcheck" : ""), health ? "GET" : "PUT", timeout: 90)
    }

    public func queryDNS(_ host: String, ipv6: Bool) async throws -> [String] {
        struct Response: Decodable {
            struct Record: Decodable {
                let type: Int
                let data: String
            }
            let Answer: [Record]?
            let Status: Int
        }
        let data = try await request("/dns/query?name=\(segment(host))&type=\(ipv6 ? "AAAA" : "A")")
        let result = try JSONDecoder().decode(Response.self, from: data)
        guard result.Status == 0 else { throw Problem("DNS 响应码 \(result.Status)") }
        return (result.Answer ?? []).filter { $0.type == (ipv6 ? 28 : 1) }.map(\.data)
    }

    public func flushDNS() async throws { _ = try await request("/cache/dns/flush", "POST") }
    public func flushFakeIP() async throws { _ = try await request("/cache/fakeip/flush", "POST") }
    public func updateGeo() async throws { _ = try await request("/upgrade/geo", "POST", timeout: 180) }
}

public struct OfflineProfile: Sendable {
    public struct Group: Sendable {
        public let name: String
        public let type: String
        public let members: [String]
        public let providers: [String]
    }
    public let groups: [Group]
    public let servers: [String: String]
    public func usesIPAddress(_ name: String) -> Bool {
        guard let server = servers[name] else { return false }
        return IPv4Address(server) != nil || IPv6Address(server) != nil
    }
    public let rules: [String]
    public let priorityCount: Int
    public let providerNames: [String]
    public let ruleProviders: [String]
    public init(_ profile: Profile) throws {
        let root = try Configuration.parsed(profile.yaml)
        func values(_ node: Node?) -> [String] { node?.sequence?.compactMap(\.string) ?? [] }
        let providers = root["proxy-providers"]?.mapping?.compactMap(\.key.string) ?? []
        providerNames = providers
        ruleProviders = root["rule-providers"]?.mapping?.compactMap(\.key.string) ?? []
        var hosts: [String: String] = [:]
        for node in root["proxies"]?.sequence ?? [] {
            if let name = node["name"]?.string { hosts[name] = node["server"]?.string ?? "" }
        }
        servers = hosts
        groups = (root["proxy-groups"]?.sequence ?? []).compactMap { node in
            guard let name = node["name"]?.string else { return nil }
            let all = node["include-all"]?.bool == true
            return Group(
                name: name, type: node["type"]?.string ?? "策略组", members: values(node["proxies"]),
                providers: all || node["include-all-providers"]?.bool == true ? providers : values(node["use"]))
        }
        priorityCount = profile.overrides?.count ?? 0
        rules = (profile.overrides ?? []) + values(root["rules"])
    }
}

public enum DNSRepair {
    // A failure is attributed to the proxy only when the dial error names that endpoint.
    public static func endpoint(in line: String) -> String? {
        let text = line.lowercased()
        guard text.contains("connect error: dns resolve failed"),
            let tail = text.components(separatedBy: "error: ").dropFirst().first,
            let server = tail.split(separator: " ").first?.split(separator: ":").first,
            server.contains("."), !server.contains("/")
        else { return nil }
        return String(server)
    }

    private final class Evidence: @unchecked Sendable {
        private let lock = NSLock()
        private var matches = Set<String>()
        private var dialFailure: ProbeFailure?
        var reason: ProbeFailure? { lock.withLock { dialFailure } }
        func record(_ text: String) {
            lock.withLock {
                for line in text.split(whereSeparator: \.isNewline) {
                    if let server = DNSRepair.endpoint(in: String(line)) { matches.insert(server) }
                    if line.contains("[TCP]"), line.contains("error:") {
                        dialFailure = ProbeFailure.classify(Problem(String(line)))
                    }
                }
            }
        }
        func reset() {
            lock.withLock {
                matches.removeAll()
                dialFailure = nil
            }
        }
        func contains(_ host: String?) -> Bool {
            lock.withLock {
                if let host, !host.isEmpty { return matches.contains(host.lowercased()) }
                return false
            }
        }
    }
    public static func verify(profile: Profile, path: String, node: String, target: ProbeTarget) async throws -> Int
    {
        guard target.url.scheme?.lowercased() == "https" else { throw Problem("验证修复需要 HTTPS 测速地址。") }
        let config = try OfflineProfile(profile)
        guard let host = config.servers[node], !host.isEmpty else {
            throw Problem("配置中找不到该节点的服务器地址。请在代理集合中执行健康检查。")
        }
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let port = try Engine.freePort()
        let evidence = Evidence()
        let copy = profile
        let engine = try await Engine.prepare(profile: copy, path: path, directory: dir, port: port) {
            evidence.record($0)
        }
        defer { engine.stop() }
        _ = try await engine.start()
        func pin() async throws {
            let proxies = try await engine.api.proxies()
            guard let proxy = proxies[node], proxy.all == nil,
                !["direct", "reject", "rejectdrop", "pass"].contains(proxy.type.lowercased())
            else {
                throw Problem("请从策略组选择一个可用的代理节点进行验证。")
            }
            try await engine.api.changeMode(.global)
            try await engine.api.select(group: "GLOBAL", name: node)
            guard try await engine.api.proxies()["GLOBAL"]?.now == node else { throw Problem("无法固定测试节点。") }
        }
        try await pin()
        let result = await engine.api.measure(node, target: target)
        let stable = try await stableHTTPS { try await https(port: port, target: target) }
        if !stable, evidence.contains(host) { throw ProbeFailure.dns }
        if !stable, let reason = evidence.reason { throw reason }
        guard stable else { throw Problem("独立 HTTPS 验证未通过。") }
        return try result.get()
    }
    static func stableHTTPS(_ check: () async throws -> Bool) async throws -> Bool {
        var successes = 0
        for round in 1...3 {
            try Task.checkCancellation()
            if try await check() { successes += 1 }
            if successes == 2 { return true }
            if round - successes == 2 { return false }
        }
        return false
    }

    public static func https(port: Int, target: ProbeTarget, scheme: String = "http") async throws -> Bool {
        // curl has no direct fallback. Ignore user curlrc and NO_PROXY, verify TLS, discard the body.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        task.arguments = [
            "-q", "--noproxy", "", "--proxy", "\(scheme)://127.0.0.1:\(port)", "--max-time",
            String(target.milliseconds / 1000), "--proto", "=https", "--silent", "--output", "/dev/null",
            "--write-out", "%{http_code}", "--globoff", "--", target.url.absoluteString,
        ]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        guard try await ChildProcess(task).run(timeout: Double(target.milliseconds) / 1000 + 2) else {
            return false
        }
        let status = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (200..<400).contains(Int(status) ?? 0)
    }
}

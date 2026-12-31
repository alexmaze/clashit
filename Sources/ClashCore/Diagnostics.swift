import ClashL10n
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
        else { throw Problem(L10n.t("error.probe.invalidTarget")) }
        self.url = url
        milliseconds = seconds * 1000
    }
}

public enum ProbeFailure: String, LocalizedError, Sendable {
    case dns
    case resolve
    case timeout
    case connection
    case handshake
    case reality
    case refused
    case reset
    case response
    case control
    case unknown
    public var title: String {
        switch self {
        case .dns: L10n.t("probe.dns")
        case .resolve: L10n.t("probe.resolve")
        case .timeout: L10n.t("probe.timeout")
        case .connection: L10n.t("probe.connection")
        case .handshake: L10n.t("probe.handshake")
        case .reality: L10n.t("probe.reality")
        case .refused: L10n.t("probe.refused")
        case .reset: L10n.t("probe.reset")
        case .response: L10n.t("probe.response")
        case .control: L10n.t("probe.control")
        case .unknown: L10n.t("probe.unknown")
        }
    }
    public var errorDescription: String? {
        if self == .reality {
            return L10n.t("probe.realityDetail")
        }
        return title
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

    public func providers(_ kind: Provider.Kind, timeout: TimeInterval = 8) async throws -> [Provider] {
        struct List: Decodable { let providers: [String: Provider] }
        let data = try await request("/providers/\(kind.rawValue)", timeout: timeout)
        return try JSONDecoder().decode(List.self, from: data).providers.values
            .filter { $0.vehicleType?.lowercased() != "compatible" }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func update(_ kind: Provider.Kind, name: String, health: Bool = false) async throws {
        guard !health || kind == .proxies, !["", ".", ".."].contains(name) else {
            throw Problem(L10n.t("error.provider.invalid"))
        }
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
        guard result.Status == 0 else { throw Problem(L10n.t("error.dns.responseCode", result.Status)) }
        return (result.Answer ?? []).filter { $0.type == (ipv6 ? 28 : 1) }.map(\.data)
    }

    public func flushDNS() async throws { _ = try await request("/cache/dns/flush", "POST") }
    public func flushFakeIP() async throws { _ = try await request("/cache/fakeip/flush", "POST") }
    public func updateGeo() async throws { _ = try await request("/upgrade/geo", "POST", timeout: 180) }
}

public struct OfflineProfile: Sendable {
    public struct RuleSource: Identifiable, Sendable {
        public let id: String
        public let type: String
        public let format: String?
        public let behavior: String?
        public let cachePath: String?
        public let packCount: Int?
    }

    public struct Group: Sendable {
        public let name: String
        public let type: String
        public let members: [String]
        public let providers: [String]
        public let hidden: Bool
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
    public let ruleSources: [RuleSource]
    public var ruleProviders: [String] { ruleSources.map(\.id) }
    public let geodataMode: Bool
    public init(_ profile: Profile) throws {
        let root = try Configuration.effectiveRoot(profile)
        func values(_ node: Node?) -> [String] { node?.sequence?.compactMap(\.string) ?? [] }
        let providers = root["proxy-providers"]?.mapping?.compactMap(\.key.string) ?? []
        providerNames = providers
        geodataMode = root["geodata-mode"]?.bool == true
        // Pending configurations may have overlapping cache paths, including proxy providers.
        func path(_ value: Node) -> String? {
            guard let raw = value["path"]?.string, !raw.hasPrefix("/"), !raw.hasPrefix("~"),
                !raw.contains("\\"), !raw.contains("\0")
            else { return nil }
            let parts = raw.split(separator: "/").filter { $0 != "." }
            guard let leaf = parts.last?.lowercased(), !parts.contains(".."),
                leaf != "cache.db", !leaf.hasPrefix("runtime-")
            else { return nil }
            return parts.joined(separator: "/")
        }
        var uses = [String: Int]()
        for section in ["proxy-providers", "rule-providers"] {
            for (_, value) in root[Node(section)]?.mapping ?? [:] {
                if let name = path(value) { uses[name.lowercased(), default: 0] += 1 }
            }
        }
        var counts = [String: Int]()
        for (feed, pack) in profile.template?.packs ?? [:] { counts[RuleTemplate.key(feed)] = pack.count }
        var names = Set<String>()
        var sources = [RuleSource]()
        if let rules = root["rule-providers"] {
            guard let mapping = rules.mapping else { throw Problem(L10n.t("error.yaml.invalidProviders")) }
            for (key, value) in mapping {
                guard let name = key.string, names.insert(name).inserted, let type = value["type"]?.string
                else { throw Problem(L10n.t("error.yaml.invalidProviders")) }
                let cache = path(value).flatMap { uses[$0.lowercased()] == 1 || counts[name] != nil ? $0 : nil }
                sources.append(
                    RuleSource(
                        id: name, type: type, format: value["format"]?.string,
                        behavior: value["behavior"]?.string, cachePath: cache, packCount: counts[name]))
            }
        }
        ruleSources = sources
        var hosts: [String: String] = [:]
        for node in root["proxies"]?.sequence ?? [] {
            if let name = node["name"]?.string { hosts[name] = node["server"]?.string ?? "" }
        }
        servers = hosts
        groups = (root["proxy-groups"]?.sequence ?? []).compactMap { node in
            guard let name = node["name"]?.string else { return nil }
            let all = node["include-all"]?.bool == true
            return Group(
                name: name, type: node["type"]?.string ?? L10n.t("offline.groupType.default"),
                members: values(node["proxies"]),
                providers: all || node["include-all-providers"]?.bool == true ? providers : values(node["use"]),
                hidden: node["hidden"]?.bool == true)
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
        guard target.url.scheme?.lowercased() == "https" else {
            throw Problem(L10n.t("error.dnsRepair.httpsRequired"))
        }
        let config = try OfflineProfile(profile)
        guard let host = config.servers[node], !host.isEmpty else {
            throw Problem(L10n.t("error.dnsRepair.serverMissing"))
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
                throw Problem(L10n.t("error.dnsRepair.selectProxy"))
            }
            try await engine.api.changeMode(.global)
            try await engine.api.select(group: "GLOBAL", name: node)
            guard try await engine.api.proxies()["GLOBAL"]?.now == node else {
                throw Problem(L10n.t("error.dnsRepair.pinFailed"))
            }
        }
        try await pin()
        let result = await engine.api.measure(node, target: target)
        let stable = try await stableHTTPS { try await https(port: port, target: target) }
        if !stable, evidence.contains(host) { throw ProbeFailure.dns }
        if !stable, let reason = evidence.reason { throw reason }
        guard stable else { throw Problem(L10n.t("error.dnsRepair.httpsFailed")) }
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

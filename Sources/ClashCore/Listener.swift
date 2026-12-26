import Darwin
import Foundation
import Network
import ProcessSupport

extension DNSAuthorization {
    // Check both transports without SO_REUSEPORT. A bind race is still possible, so
    // check the actual child sockets again after startup and before committing.
    public func checkVacant() throws {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_family = host == "::1" ? AF_INET6 : AF_INET
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let info else {
            throw Problem("无法确认 DNS 监听地址。")
        }
        defer { freeaddrinfo(info) }
        for kind in [SOCK_STREAM, SOCK_DGRAM] {
            let fd = socket(hints.ai_family, kind, 0)
            guard fd >= 0 else { throw Problem("无法检查 DNS 端口。") }
            defer { close(fd) }
            guard bind(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 else {
                throw Problem("dns.listen · 本机端口 \(port) 的 \(kind == SOCK_STREAM ? "TCP" : "UDP") 不可用，未接管或更改地址。")
            }
        }
    }

    func verifyOwner(_ pid: Int32) async throws {
        for proto in ["UDP", "TCP"] {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            task.arguments =
                ["-nP", "-a", "-p", String(pid), "-i\(proto):\(port)", "-Fn"]
                + (proto == "TCP" ? ["-sTCP:LISTEN"] : [])
            let pipe = Pipe()
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            guard try await ChildProcess(task).run(timeout: 3),
                String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .split(separator: "\n").contains(Substring("n" + address))
            else { throw Problem("dns.listen · 未确认当前内核持有 \(address) 的 \(proto) 监听。") }
        }
    }
}

struct ResolverEndpoint: Sendable, Equatable {
    let host: String
    let port: Int
    let tcp: Bool
    func resolve(_ domain: String) async throws -> [String] {
        let ipv4 = try await query(domain, type: "A")
        if !ipv4.isEmpty { return ipv4 }
        let ipv6 = try await query(domain, type: "AAAA")
        guard !ipv6.isEmpty else { throw Problem("本机 DNS 端口 \(port) 没有返回有效地址。") }
        return ipv6
    }
    private func query(_ domain: String, type: String) async throws -> [String] {
        guard domain.utf8.count <= 253,
            domain.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil
        else {
            throw Problem("无法验证此 DNS 名称。")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/dig")
        task.environment = ["HOME": "/var/empty"]
        task.arguments = [
            "+short", "+tries=1", "+time=2", tcp ? "+tcp" : "+notcp", "@" + host, "-p", String(port), "-f", "-",
        ]
        let input = Pipe()
        let output = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try input.fileHandleForWriting.write(contentsOf: Data((domain + " " + type + "\n").utf8))
        try input.fileHandleForWriting.close()
        guard try await ChildProcess(task).run(timeout: 4) else { throw Problem("本机 DNS 端口 \(port) 未响应。") }
        let answers = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").map(String.init).filter { IPv4Address($0) != nil || IPv6Address($0) != nil }
        return answers
    }
}

extension ConfigurationAudit {
    public func checkExternalResolvers(_ domain: String) async throws {
        for resolver in resolvers { _ = try await resolver.resolve(domain) }
    }
    func verifyAnswers(_ answers: [String], peers: Set<String>) throws {
        guard let range = fakeRange else { return }
        let parts = range.split(separator: "/")
        guard parts.count == 2, let base = IPv4Address(String(parts[0])), let prefix = Int(parts[1]),
            (0...32).contains(prefix)
        else { throw Problem("无法判定 Fake-IP 地址范围。") }
        func number(_ ip: IPv4Address) -> UInt32 { ip.rawValue.reduce(0) { ($0 << 8) | UInt32($1) } }
        let mask = UInt32.max << (32 - prefix)
        let confirmed = peers.intersection(answers)
        guard !confirmed.isEmpty else { throw Problem("节点拨号和本机 DNS 应答无法对应，保留原解析设置。") }
        for peer in confirmed {
            if let ip = IPv4Address(peer), number(base) & mask == number(ip) & mask {
                throw Problem("节点实际拨号命中本机返回的 Fake-IP 范围。请核对 dns.fake-ip-filter，未改用系统 DNS。")
            }
        }
    }

    public func checkDNS(target: String, server: String?, sample: ExitProof.Sample? = nil) async throws {
        try await checkExternalResolvers(target)
        guard let listener else { return }
        for tcp in [false, true] {
            let resolver = ResolverEndpoint(host: listener.host, port: listener.port, tcp: tcp)
            _ = try await resolver.resolve(target)
            if nodeUsesListener, let server {
                let answers = try await resolver.resolve(server)
                if let sample, fakeRange != nil { try verifyAnswers(answers, peers: sample.destinations) }
            }
        }
    }
}

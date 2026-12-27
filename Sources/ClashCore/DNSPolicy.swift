import CryptoKit
import Foundation
import Network
import Yams

extension Configuration {
    private static let dnsKeys: Set<String> = [
        "enable", "listen", "ipv6", "ipv6-timeout", "prefer-h3", "respect-rules", "use-hosts",
        "use-system-hosts", "default-nameserver", "enhanced-mode", "fake-ip-range", "fake-ip-range6",
        "fake-ip-filter", "fake-ip-filter-mode", "fake-ip-ttl", "nameserver", "fallback", "fallback-filter",
        "nameserver-policy", "proxy-server-nameserver", "proxy-server-nameserver-policy", "direct-nameserver",
        "direct-nameserver-follow-policy", "cache-algorithm", "cache-max-size", "ecs", "ecs-override",
    ]
    static func auditDNS(
        root: Node, profile: Profile, dns: Node, port: Int, controller: Int?,
        audit: inout ConfigurationAudit
    ) throws -> Node {
        guard let map = dns.mapping else { throw Problem("DNS 设置格式错误。") }
        var pairs = [(Node, Node)]()
        for (key, value) in map {
            guard let name = key.string, dnsKeys.contains(name) else {
                audit.note("dns", .conflict, "包含无法识别的解析设置，已暂停应用。")
                continue
            }
            audit.sourceRows.append(.init(key: "dns." + name, kind: .original, detail: sourceSummary(name, value)))
            if name != "listen" {
                pairs.append((key, value))
                audit.note("dns." + name, .original, "保留原有解析设置")
            }
        }
        for key in ["enable", "respect-rules", "use-hosts", "use-system-hosts"] {
            if let value = dns[Node(key)], value.tag != Tag(.bool) || value.bool == nil {
                audit.note("dns." + key, .conflict, "必须明确填写布尔值，不能自动转换字符串。")
            }
        }
        let enabled = dns["enable"]?.bool == true
        let raw = dns["listen"]?.string ?? ""
        if dns["listen"] != nil && dns["listen"]?.string == nil {
            audit.note("dns.listen", .conflict, "地址格式不正确。")
        }
        guard enabled else {
            if !raw.isEmpty { audit.note("dns.listen", .original, "内置 DNS 未启用。") }
            if dns["proxy-server-nameserver"] != nil || dns["proxy-server-nameserver-policy"] != nil {
                audit.note("dns.enable", .conflict, "节点解析策略依赖未启用的内置 DNS，请核对原文。")
            }
            return dns
        }
        let listenPort: Int
        let local: String
        if raw.isEmpty {
            listenPort = 0
            local = ""
        } else {
            guard let split = raw.lastIndex(of: ":"), let number = Int(raw[raw.index(after: split)...]),
                (1024...65535).contains(number)
            else {
                audit.note("dns.listen", .conflict, "请指定 1024–65535 范围内的本机端口。")
                return dns
            }
            let bind = String(raw[..<split])
            listenPort = number
            switch bind {
            case "127.0.0.1", "0.0.0.0", "", "*": local = "127.0.0.1"
            case "[::1]", "[::]": local = "::1"
            default:
                audit.note("dns.listen", .conflict, "仅允许明确的 IPv4 或 IPv6 回环地址，不能自动开放其他接口。")
                return dns
            }
            if listenPort == port || listenPort == controller {
                audit.note("dns.listen", .conflict, "端口 \(listenPort) 与代理或控制入口冲突。")
            }
        }
        // Do not infer ownership from a port number. A separate local resolver stays external.
        var selfReferences = 0
        let upstreamKeys = [
            "nameserver", "fallback", "nameserver-policy", "default-nameserver",
            "proxy-server-nameserver", "proxy-server-nameserver-policy", "direct-nameserver",
        ]
        for key in upstreamKeys {
            guard let upstream = dns[Node(key)] else { continue }
            let nodes = upstream.mapping?.map { $0.value } ?? [upstream]
            for n in nodes {
                for line in n.sequence.map({ Array($0) }) ?? [n] {
                    guard let s = line.string else { continue }
                    guard let url = URL(string: s.contains("://") ? s : "udp://" + s),
                        let name = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
                        ["localhost", "127.0.0.1", "::1", "0.0.0.0", "::"].contains(name)
                    else { continue }
                    let proto = (url.scheme ?? "udp").lowercased()
                    let p = url.port ?? (["tcp", "udp"].contains(proto) ? 53 : (["https", "h3"].contains(proto) ? 443 : 853))
                    let field = "dns." + key
                    guard p == listenPort else {
                        guard ["tcp", "udp"].contains(proto), name == "127.0.0.1" || name == "::1",
                            (1...65535).contains(p), p != controller, p != port
                        else {
                            audit.note(field, .conflict, "本机 DNS 的传输协议、地址或端口归属无法确认。")
                            continue
                        }
                        let endpoint = ResolverEndpoint(host: name, port: p, tcp: proto == "tcp")
                        if !audit.resolvers.contains(endpoint) { audit.resolvers.append(endpoint) }
                        audit.note(field, .original, "依赖独立的本机 DNS 服务，端口 \(p)。不会接管该服务。")
                        continue
                    }
                    guard name == local, ["udp", "tcp"].contains(proto), url.fragment == nil, url.query == nil
                    else {
                        audit.note(field, .conflict, "与监听端口 \(p) 相同，但地址族、协议或查询出口不明确。")
                        continue
                    }
                    guard key.hasPrefix("proxy-server-") else {
                        audit.note(field, .conflict, "上游指向自身监听端口 \(p)，存在循环解析。")
                        continue
                    }
                    selfReferences += 1
                    audit.note(field, .original, "依赖 dns.listen 的本机端口 \(p)，启用后须验证节点实际出口。")
                }
            }
        }
        guard listenPort != 0 else { return dns }
        audit.nodeUsesListener = selfReferences > 0
        if selfReferences > 0 && dns["respect-rules"]?.bool == true {
            audit.note("dns.respect-rules", .conflict, "节点解析依赖本机监听且上游查询参与分流，无法排除循环。")
        }
        if selfReferences > 0 && dns["enhanced-mode"]?.string == "fake-ip" {
            audit.fakeRange = dns["fake-ip-range"]?.string ?? "198.18.0.1/16"
            let udpProtocols: Set<String> = ["hysteria", "hysteria2", "tuic", "wireguard", "mieru"]
            for node in root["proxies"]?.sequence ?? [] {
                guard let name = node["name"]?.string, let address = node["server"]?.string,
                    let port = node["port"]?.int ?? node["port"]?.string.flatMap(Int.init),
                    (1...65535).contains(port),
                    IPv4Address(address) == nil, IPv6Address(address) == nil
                else { continue }
                let kind = node["type"]?.string?.lowercased() ?? ""
                audit.serverPeers[name] = PeerExpectation(port: port, udp: udpProtocols.contains(kind))
            }
            audit.note("dns.fake-ip-filter", .original, "使用 Fake-IP。需验证节点域名能实际拨号，不会自动改写过滤规则。")
        }
        var scope = Data((profile.subscription?.absoluteString ?? "").utf8)
        scope.append(0)
        scope.append(contentsOf: try serialize(node: dns).utf8)
        if let hosts = root["hosts"] {
            scope.append(0)
            scope.append(contentsOf: try serialize(node: hosts).utf8)
        }
        let grant = DNSAuthorization(
            profileID: profile.id, requested: raw, host: local, port: listenPort,
            scope: Data(SHA256.hash(data: scope)))
        audit.listener = grant
        let same = profile.dnsAuthorization == grant
        let action = raw == grant.address ? "监听 \(grant.address)" : "从 \(raw) 限制为 \(grant.address)"
        let purpose = selfReferences > 0 ? "节点解析依赖此服务" : "为本机提供 DNS 查询"
        audit.note("dns.listen", same ? .user : .review, action + "。" + purpose + "，局域网不可访问。")
        pairs.append(("listen", Node(grant.address, .implicit, .doubleQuoted)))
        return Node(pairs)
    }
}

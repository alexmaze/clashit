import ClashL10n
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
        guard let map = dns.mapping else { throw Problem(L10n.t("dns.error.invalidFormat")) }
        var pairs = [(Node, Node)]()
        for (key, value) in map {
            guard let name = key.string, dnsKeys.contains(name) else {
                audit.note("dns", .conflict, L10n.t("dns.conflict.unknownOption"))
                continue
            }
            audit.sourceRows.append(.init(key: "dns." + name, kind: .original, detail: sourceSummary(name, value)))
            if name != "listen" {
                pairs.append((key, value))
                audit.note("dns." + name, .original, L10n.t("dns.original.preserved"))
            }
        }
        for key in ["enable", "respect-rules", "use-hosts", "use-system-hosts"] {
            if let value = dns[Node(key)], value.tag != Tag(.bool) || value.bool == nil {
                audit.note("dns." + key, .conflict, L10n.t("dns.conflict.boolRequired"))
            }
        }
        let enabled = dns["enable"]?.bool == true
        let raw = dns["listen"]?.string ?? ""
        if dns["listen"] != nil && dns["listen"]?.string == nil {
            audit.note("dns.listen", .conflict, L10n.t("dns.conflict.invalidListen"))
        }
        guard enabled else {
            if !raw.isEmpty { audit.note("dns.listen", .original, L10n.t("dns.original.notEnabled")) }
            if dns["proxy-server-nameserver"] != nil || dns["proxy-server-nameserver-policy"] != nil {
                audit.note("dns.enable", .conflict, L10n.t("dns.conflict.nodePolicyNeedsDNS"))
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
                audit.note("dns.listen", .conflict, L10n.t("dns.conflict.portRange"))
                return dns
            }
            let bind = String(raw[..<split])
            listenPort = number
            switch bind {
            case "127.0.0.1", "0.0.0.0", "", "*": local = "127.0.0.1"
            case "[::1]", "[::]": local = "::1"
            default:
                audit.note("dns.listen", .conflict, L10n.t("dns.conflict.loopbackOnly"))
                return dns
            }
            if listenPort == port || listenPort == controller {
                audit.note("dns.listen", .conflict, L10n.t("dns.conflict.portCollision", listenPort))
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
                            audit.note(field, .conflict, L10n.t("dns.conflict.localOwnership"))
                            continue
                        }
                        let endpoint = ResolverEndpoint(host: name, port: p, tcp: proto == "tcp")
                        if !audit.resolvers.contains(endpoint) { audit.resolvers.append(endpoint) }
                        audit.note(field, .original, L10n.t("dns.original.externalLocalDNS", p))
                        continue
                    }
                    guard name == local, ["udp", "tcp"].contains(proto), url.fragment == nil, url.query == nil
                    else {
                        audit.note(field, .conflict, L10n.t("dns.conflict.selfPortAmbiguous", p))
                        continue
                    }
                    guard key.hasPrefix("proxy-server-") else {
                        audit.note(field, .conflict, L10n.t("dns.conflict.selfLoop", p))
                        continue
                    }
                    selfReferences += 1
                    audit.note(field, .original, L10n.t("dns.original.nodeUsesListener", p))
                }
            }
        }
        guard listenPort != 0 else { return dns }
        audit.nodeUsesListener = selfReferences > 0
        if selfReferences > 0 && dns["respect-rules"]?.bool == true {
            audit.note("dns.respect-rules", .conflict, L10n.t("dns.conflict.respectRulesLoop"))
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
            audit.note("dns.fake-ip-filter", .original, L10n.t("dns.original.fakeIP"))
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
        let action =
            raw == grant.address
            ? L10n.t("dns.action.listen", grant.address)
            : L10n.t("dns.action.narrow", raw, grant.address)
        let purpose = selfReferences > 0 ? L10n.t("dns.purpose.node") : L10n.t("dns.purpose.local")
        audit.note("dns.listen", same ? .user : .review, L10n.t("dns.listenSummary", action, purpose))
        pairs.append(("listen", Node(grant.address, .implicit, .doubleQuoted)))
        return Node(pairs)
    }
}

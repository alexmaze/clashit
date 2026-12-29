import ClashL10n
import Foundation
import Network
import Yams

private func quoted(_ string: String) -> Node { Node(string, .implicit, .doubleQuoted) }
private func list(_ values: [String]) -> Node { Node(values.map(quoted)) }

extension Configuration {
    static func effectiveRoot(_ profile: Profile) throws -> Node {
        let source = try parsed(profile.yaml)
        try requireOriginal(source)
        guard let template = profile.template else { return source }
        try template.validate()
        let bad = Problem(L10n.t("template.nodes"))
        guard source["proxies"] == nil || source["proxies"]?.sequence != nil,
            source["proxy-providers"] == nil || source["proxy-providers"]?.mapping != nil
        else { throw bad }
        var names = [String]()
        var providers = [String]()
        var endpoints = Set<String>()
        var unique = Set(template.targets + ["GLOBAL", "PASS", "REJECT-DROP", "COMPATIBLE"])
        var dependencies = [String: String]()
        func node(_ item: Node, inline: Bool) throws {
            guard let name = item["name"]?.string, !name.isEmpty, unique.insert(name).inserted else { throw bad }
            if !inline { names.append(name) }
            if let server = item["server"]?.string, IPv4Address(server) == nil, IPv6Address(server) == nil {
                endpoints.insert(server.lowercased())
            }
            if let dial = item["dialer-proxy"]?.string, !dial.isEmpty { dependencies[name] = dial }
        }
        for item in source["proxies"]?.sequence ?? [] { try node(item, inline: false) }
        for (key, item) in source["proxy-providers"]?.mapping ?? [:] {
            guard let name = key.string, !name.isEmpty, unique.insert(name).inserted else { throw bad }
            providers.append(name)
            switch item["type"]?.string {
            case "inline":
                guard let payload = item["payload"]?.sequence, !payload.isEmpty else { throw bad }
                for entry in payload { try node(entry, inline: true) }
            case "http":
                guard let url = item["url"]?.string.flatMap(URL.init(string:)),
                    ["https", "http"].contains(url.scheme), url.host != nil
                else { throw bad }
            default: throw bad
            }
            for ref in [item["proxy"]?.string, item["override"]?["dialer-proxy"]?.string].compactMap({ $0 }) {
                if !ref.isEmpty && ref != "DIRECT" && !names.contains(ref) {
                    throw Problem(L10n.t("template.dependency"))
                }
            }
        }
        guard !names.isEmpty || !providers.isEmpty else { throw bad }
        let available = Set(names + ["DIRECT"])
        var visited = Set<String>()
        for origin in dependencies.keys {
            var seen = Set<String>()
            var current = origin
            while !visited.contains(current), let next = dependencies[current] {
                guard available.contains(next), seen.insert(current).inserted else {
                    throw Problem(L10n.t("template.dependency"))
                }
                current = next
            }
            visited.formUnion(seen)
        }
        var result: Node = ["mode": "rule", "ipv6": Node(String(template.ipv6))]
        result["proxies"] = source["proxies"]
        result["proxy-providers"] = source["proxy-providers"]
        if let hosts = source["hosts"] {
            guard let mappings = hosts.mapping else { throw bad }
            let selected = mappings.filter { pair in
                guard let domain = pair.key.string?.lowercased() else { return false }
                return profile.inheritHosts == true
                    || (!domain.contains("*") && !domain.hasPrefix("+.") && endpoints.contains(domain))
            }
            if !selected.isEmpty { result["hosts"] = Node(selected.map { ($0.key, $0.value) }) }
        }
        for line in profile.overrides ?? [] {
            guard let rule = try? SharedRule(line: line), template.targets.contains(rule.target) else {
                throw Problem(L10n.t("template.invalidRule"))
            }
        }
        let auto = template.groups.first(where: { $0.kind == .auto })!.name
        let groups = template.groups.map { group -> Node in
            var entry: Node = ["name": quoted(group.name), "type": "select"]
            var members = names
            if group.kind == .auto {
                entry["type"] = "url-test"
                entry["url"] = "https://www.gstatic.com/generate_204"
                entry["interval"] = "300"
                entry["lazy"] = "true"
            } else {
                if group.kind == .main { members.append(auto) }
                members += ["DIRECT", "REJECT"]
                if !group.target.isEmpty {
                    members.removeAll { $0 == group.target }
                    members.insert(group.target, at: 0)
                }
            }
            if !members.isEmpty { entry["proxies"] = list(members) }
            if !providers.isEmpty { entry["use"] = list(providers) }
            return entry
        }
        result["proxy-groups"] = Node(groups)
        result["rules"] = list(template.routing)
        var packs = [(Node, Node)]()
        for key in template.feeds where !template.disabled.contains(key) {
            guard let pack = template.packs[key] else { continue }
            let feed: Node = [
                "type": "file", "behavior": key.hasPrefix("geoip/") ? "ipcidr" : "domain",
                "format": "text", "path": quoted("./" + pack.file),
            ]
            packs.append((quoted(RuleTemplate.key(key)), feed))
        }
        if !packs.isEmpty { result["rule-providers"] = Node(packs) }
        result["dns"] = [
            "enable": "true", "ipv6": Node(String(template.ipv6)), "use-hosts": "true",
            "enhanced-mode": template.fakeIP ? "fake-ip" : "redir-host",
            "fake-ip-filter": list(template.exceptions),
            "default-nameserver": ["223.5.5.5", "119.29.29.29"], "nameserver": list(template.upstreams),
        ]
        if template.sniff {
            result["sniffer"] = [
                "enable": "true",
                "sniff": ["TLS": ["ports": ["443", "8443"]], "HTTP": ["ports": ["80", "8080"]]],
            ]
        }
        return result
    }

    public static func preview(_ profile: Profile, tunnel: Bool) throws -> String {
        guard profile.template != nil else { throw Problem(L10n.t("template.nodes")) }
        let plan = try compile(profile, port: 7890, controller: 9090, secret: "<runtime>", tunnel: tunnel)
        try plan.audit.requireReady()
        guard var root = try? compose(yaml: plan.yaml) else { throw Problem(L10n.t("template.nodes")) }
        // Names are supplier controlled and may themselves include a URL
        // or a credential. Use stable aliases throughout the preview.
        var aliases = [String: String]()
        func alias(_ value: Node?) -> Node {
            guard let raw = value?.string else { return "***" }
            if let known = aliases[raw] { return quoted(known) }
            let label = "source-" + String(aliases.count + 1)
            aliases[raw] = label
            return quoted(label)
        }
        func redacted(_ nodes: Node?) -> Node {
            Node(
                (nodes?.sequence ?? []).map { n -> Node in
                    [
                        "name": alias(n["name"]),
                        "type": quoted(
                            n["type"]?.string.flatMap {
                                $0.range(of: "^[a-z0-9-]{1,20}$", options: .regularExpression) == nil ? nil : $0
                            } ?? "***"), "server": "***", "port": "***",
                    ]
                })
        }
        if let nodes = root["proxies"] { root["proxies"] = redacted(nodes) }
        if let feeds = root["proxy-providers"]?.mapping {
            root["proxy-providers"] = Node(
                feeds.map { (key, value) in
                    var item: Node = ["type": value["type"] ?? "***"]
                    if let payload = value["payload"] {
                        item["payload"] = redacted(payload)
                    } else {
                        item["url"] = "***"
                    }
                    return (alias(key), item)
                })
        }
        if let groups = root["proxy-groups"]?.sequence {
            root["proxy-groups"] = Node(
                groups.map { original in
                    var entry = original
                    for key: Node in ["proxies", "use"] {
                        if let values = entry[key]?.sequence {
                            entry[key] = Node(
                                values.map { member in
                                    if let name = member.string, let label = aliases[name] { return quoted(label) }
                                    return member
                                })
                        }
                    }
                    return entry
                })
        }
        if let hosts = root["hosts"]?.mapping {
            root["hosts"] = Node(hosts.enumerated().map { (quoted("host-\($0.offset + 1)"), quoted("***")) })
        }
        root["mixed-port"] = "<runtime>"
        root["external-controller"] = "<runtime>"
        return try serialize(node: root)
    }
}

extension ConfigurationAudit {
    mutating func inspectNodeMappings(_ root: Node) {
        guard let hosts = root["hosts"]?.mapping else { return }
        var exact = [String: Set<String>]()
        for (key, value) in hosts {
            guard let name = key.string else { continue }
            let ips = value.sequence?.compactMap(\.string) ?? [value.string].compactMap { $0 }
            if !ips.isEmpty, ips.allSatisfy({ IPv4Address($0) != nil || IPv6Address($0) != nil }) {
                exact[name.lowercased()] = Set(ips)
            }
        }
        func register(_ entry: Node) {
            guard let name = entry["name"]?.string, let host = entry["server"]?.string?.lowercased(),
                let expected = exact[host], entry["dialer-proxy"] == nil,
                let port = entry["port"]?.int ?? entry["port"]?.string.flatMap(Int.init),
                (1...65535).contains(port),
                let kind = entry["type"]?.string,
                ["ss", "vmess", "vless", "http", "trojan", "socks5"].contains(kind)
            else { return }
            mappedPeers[name] = expected
            serverPeers[name] = PeerExpectation(port: port, udp: false)
        }
        for node in root["proxies"]?.sequence ?? [] { register(node) }
        for (_, provider) in root["proxy-providers"]?.mapping ?? [:] where provider["override"] == nil {
            for node in provider["payload"]?.sequence ?? [] { register(node) }
        }
    }
    public func checkTunnelDNS(destination: String, domain: String) async throws {
        for tcp in [false, true] {
            _ = try await ResolverEndpoint(host: destination, port: 53, tcp: tcp).resolve(domain)
        }
    }
}

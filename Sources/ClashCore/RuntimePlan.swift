import ClashL10n
import CryptoKit
import Foundation
import Network
import Yams

/// A permit is bound to a source and to the actual listener and resolver policy.
/// It cannot be imported from YAML. Changed policy requires a fresh decision.
public struct DNSAuthorization: Codable, Equatable, Sendable {
    public let profileID: UUID
    public let requested: String
    public let host: String
    public let port: Int
    let scope: Data
    public var address: String { host == "::1" ? "[::1]:\(port)" : "\(host):\(port)" }
}

public struct ConfigFinding: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case original
        case managed
        case user
        case review
        case conflict

        public var title: String {
            switch self {
            case .original: L10n.t("finding.kind.original")
            case .managed: L10n.t("finding.kind.managed")
            case .user: L10n.t("finding.kind.user")
            case .review: L10n.t("finding.kind.review")
            case .conflict: L10n.t("finding.kind.conflict")
            }
        }
    }
    public let key: String
    public let kind: Kind
    public let detail: String
}

struct PeerExpectation: Sendable, Equatable {
    let port: Int
    let udp: Bool
}

public struct ConfigurationAudit: Sendable {
    public internal(set) var rows: [ConfigFinding] = []
    public internal(set) var sourceRows: [ConfigFinding] = []
    public internal(set) var listener: DNSAuthorization?
    var resolvers: [ResolverEndpoint] = []
    var fakeRange: String?
    var serverPeers: [String: PeerExpectation] = [:]
    var mappedPeers: [String: Set<String>] = [:]
    public var externalResolvers: [String] { resolvers.map { $0.host + ":" + String($0.port) } }
    public internal(set) var nodeUsesListener = false
    public internal(set) var remoteRules = Set<String>()
    var remoteProxies = Set<String>()
    public var dynamicResources: Bool { !remoteRules.isEmpty || !remoteProxies.isEmpty }
    public internal(set) var profileProcessMode: String?
    public var blocked: Bool { rows.contains { $0.kind == .conflict } }
    public var needsConsent: Bool { rows.contains { $0.kind == .review } }
    public func requireReady() throws {
        if let row = rows.first(where: { $0.kind == .conflict }) ?? rows.first(where: { $0.kind == .review }) {
            throw Problem("\(row.key) · \(row.detail)")
        }
    }
    mutating func note(_ key: String, _ kind: ConfigFinding.Kind, _ detail: String) {
        rows.append(.init(key: key, kind: kind, detail: detail))
    }
}

struct RuntimePlan {
    let audit: ConfigurationAudit
    let yaml: String
}

extension Configuration {
    public static func checkSource(_ yaml: String) throws {
        guard !yaml.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") else {
            throw Problem(L10n.t("error.yaml.htmlPage"))
        }
        // Inspect shape only. Duplicate keys and semantic conflicts belong in review.
        guard yaml.utf8.count <= maxSize, let root = try? compose(yaml: yaml), root.mapping != nil,
            ["proxies", "proxy-groups", "proxy-providers", "rules", "<<"].contains(where: { root[Node($0)] != nil })
        else { throw Problem(L10n.t("error.yaml.incomplete")) }
        try requireOriginal(root)
    }

    static func requireOriginal(_ root: Node) throws {
        if root["secret"]?.string.flatMap(UUID.init(uuidString:)) != nil,
            root["external-controller"]?.string?.hasPrefix("127.0.0.1:") == true,
            root["mixed-port"] != nil, root["profile"]?["store-selected"]?.bool == true,
            root["allow-lan"]?.bool == false, root["bind-address"]?.string == "127.0.0.1"
        {
            throw Problem(L10n.t("error.yaml.runtimeCopy"))
        }
    }

    // Resolve merges before filtering so a hidden or duplicate key can't bypass the ownership checks.
    static func parsed(_ source: String) throws -> Node {
        guard source.utf8.count <= maxSize else { throw Problem(L10n.t("error.profile.fileTooLarge")) }
        var remaining = 400_000
        var budget = maxSize * 2
        func expand(_ n: Node, _ depth: Int) throws -> Node {
            remaining -= 1
            guard depth <= 80, remaining >= 0 else { throw Problem(L10n.t("error.yaml.expandLimit")) }
            switch n {
            case .scalar(var scalar):
                budget -= scalar.string.utf8.count
                guard budget >= 0 else { throw Problem(L10n.t("error.yaml.expandLimit")) }
                scalar.anchor = nil
                return .scalar(scalar)
            case .sequence(let list): return Node(try list.map { try expand($0, depth + 1) })
            case .alias: throw Problem(L10n.t("error.yaml.unresolvedAlias"))
            case .mapping(let map):
                var keys = Set<String>()
                var direct = [(Node, Node)]()
                var inherited = [(Node, Node)]()
                for pair in map {
                    guard let key = pair.key.string, keys.insert(key).inserted else {
                        throw Problem(L10n.t("error.yaml.duplicateOrInvalid"))
                    }
                    let value = try expand(pair.value, depth + 1)
                    if key == "<<", pair.key.tag == Tag(.merge) {
                        let children = value.sequence.map { Array($0) } ?? [value]
                        for child in children {
                            guard let merged = child.mapping else {
                                throw Problem(L10n.t("error.yaml.mergeNotMapping"))
                            }
                            inherited += merged.map { ($0.key, $0.value) }
                        }
                    } else {
                        direct.append((try expand(pair.key, depth + 1), value))
                    }
                }
                for item in inherited where keys.insert(item.0.string ?? "").inserted { direct.append(item) }
                return Node(direct)
            }
        }
        let root: Node
        do {
            guard let n = try compose(yaml: source) else { throw Problem(L10n.t("error.yaml.empty")) }
            root = try expand(n, 0)
        } catch let error as Problem { throw error } catch let error as YamlError {
            switch error {
            case .scanner(_, _, let mark, _), .parser(_, _, let mark, _), .composer(_, _, let mark, _):
                throw Problem(L10n.t("error.yaml.syntaxLocation", mark.line, mark.column))
            default: throw Problem(L10n.t("error.yaml.parseFailed"))
            }
        }
        guard root.mapping != nil,
            ["proxies", "proxy-groups", "proxy-providers", "rules"].contains(where: { root[Node($0)] != nil })
        else { throw Problem(L10n.t("error.yaml.missingSections")) }
        return root
    }

    public static func audit(
        _ profile: Profile, port: Int, tunnel: Bool = false, alwaysFindProcess: Bool = false
    ) throws -> ConfigurationAudit {
        try compile(
            profile, port: port, controller: nil, secret: "audit-placeholder", tunnel: tunnel,
            alwaysFindProcess: alwaysFindProcess
        ).audit
    }

    public static func changes(_ profile: Profile, comparedTo previous: Profile?) throws -> [String] {
        guard let previous else { return [] }
        let old = try effectiveRoot(previous)
        let new = try effectiveRoot(profile)
        let fields = Set(
            (old.mapping?.compactMap(\.key.string) ?? []) + (new.mapping?.compactMap(\.key.string) ?? []))
        var result = fields.sorted().compactMap { key -> String? in
            let before = old[Node(key)]
            let after = new[Node(key)]
            guard before != after else { return nil }
            let field =
                key.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) == nil
                ? L10n.t("common.unknownField") : key
            return before == nil
                ? L10n.t("diff.added", field)
                : after == nil ? L10n.t("diff.removed", field) : L10n.t("diff.modified", field)
        }
        if profile.overrides != previous.overrides { result.append(L10n.t("diff.priorityRules")) }
        return result
    }

    static func sourceSummary(_ name: String, _ node: Node) -> String {
        if let n = node.sequence?.count ?? node.mapping?.count { return L10n.t("count.items", n) }
        if ["port", "mixed-port", "socks-port", "redir-port", "tproxy-port"].contains(name), let port = node.int {
            return String(port)
        }
        if [
            "allow-lan", "ipv6", "enable", "respect-rules", "use-hosts", "use-system-hosts", "tcp-concurrent",
            "unified-delay",
        ].contains(name), let flag = node.bool {
            return flag ? L10n.t("common.enabled") : L10n.t("common.disabled")
        }
        if ["mode", "enhanced-mode", "log-level", "find-process-mode"].contains(name), let value = node.string,
            value.range(of: "^[a-zA-Z-]{1,24}$", options: .regularExpression) != nil
        {
            return value
        }
        if name == "listen", let value = node.string,
            value.range(of: "^[0-9.:*\\[\\]]{1,48}$", options: .regularExpression) != nil
        {
            return value
        }
        return L10n.t("common.valueRedacted")
    }

    static func compile(
        _ profile: Profile, port: Int, controller: Int?, secret: String, tunnel: Bool,
        alwaysFindProcess: Bool = false
    ) throws -> RuntimePlan {
        guard (1024...65535).contains(port), controller.map({ (1024...65535).contains($0) && $0 != port }) ?? true
        else {
            throw Problem(L10n.t("error.yaml.invalidPorts"))
        }
        let root = try effectiveRoot(profile)
        var audit = ConfigurationAudit()
        if let template = profile.template {
            audit.note(template.title, .user, L10n.t("template.hostCount", root["hosts"]?.mapping?.count ?? 0))
        }
        var pairs = [(Node, Node)]()
        var cacheFiles = Set<String>()
        let owners = [
            "mixed-port", "bind-address", "allow-lan", "port", "socks-port", "redir-port", "tproxy-port",
            "external-controller", "external-controller-tls", "external-controller-unix",
            "external-controller-pipe",
            "external-controller-cors", "external-ui", "external-ui-url", "external-ui-name", "secret", "profile",
            "tun",
            "lan-allowed-ips", "lan-disallowed-ips", "skip-auth-prefixes", "authentication", "listeners", "tunnels",
            "routing-mark", "interface-name", "geox-url", "geo-auto-update", "geo-update-interval",
            "external-doh-server", "cfw-bypass",
        ]
        for (key, original) in root.mapping! {
            guard let name = key.string else { throw Problem(L10n.t("error.yaml.invalidField")) }
            let safeName =
                passThrough.contains(name) || owners.contains(name) ? name : L10n.t("common.unknownField")
            audit.sourceRows.append(.init(key: safeName, kind: .original, detail: sourceSummary(name, original)))
            var value = original
            if owners.contains(name) {
                let field: String
                switch name {
                case "mixed-port", "bind-address", "allow-lan", "port", "socks-port", "redir-port", "tproxy-port":
                    field = L10n.t("audit.managed.proxyEntry", port)
                case "cfw-bypass":
                    guard let entries = value.sequence, entries.allSatisfy({ $0.string != nil }) else {
                        audit.note(name, .conflict, L10n.t("audit.conflict.cfwBypass"))
                        continue
                    }
                    field = L10n.t("count.cfwBypass", entries.count)
                case "tun":
                    field = tunnel ? L10n.t("audit.managed.tunAuthorized") : L10n.t("audit.managed.tunDisabled")
                case "profile": field = L10n.t("audit.managed.profile")
                default: field = L10n.t("audit.managed.default")
                }
                if ["listeners", "tunnels", "authentication"].contains(name), value.sequence?.isEmpty != true {
                    audit.note(name, .conflict, L10n.t("audit.conflict.extraListeners"))
                } else if ["interface-name", "routing-mark"].contains(name) {
                    audit.note(name, .conflict, L10n.t("audit.conflict.outboundInterface"))
                } else {
                    audit.note(name, .managed, field)
                }
                continue
            }
            guard passThrough.contains(name) else {
                let safeKey =
                    name.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) == nil
                    ? L10n.t("common.unknownField") : name
                audit.note(safeKey, .conflict, L10n.t("audit.conflict.unclassifiedField"))
                continue
            }
            if name == "dns" {
                value = try auditDNS(
                    root: root, profile: profile, dns: value, port: port, controller: controller, audit: &audit)
            }
            if name == "proxy-providers" || name == "rule-providers" {
                guard let providers = value.mapping else { throw Problem(L10n.t("error.yaml.invalidProviders")) }
                for (key, provider) in providers {
                    if provider["type"]?.string == "file" {
                        if profile.template != nil && name == "rule-providers" { continue }
                        audit.note(name, .conflict, L10n.t("audit.conflict.providerFile"))
                    } else if provider["type"]?.string != "inline" {
                        guard let id = key.string else { throw Problem(L10n.t("error.yaml.invalidProviders")) }
                        if name == "rule-providers" {
                            audit.remoteRules.insert(id)
                        } else {
                            audit.remoteProxies.insert(id)
                        }
                        audit.note(name, .original, L10n.t("audit.original.providerDynamic"))
                    }
                    if let path = provider["path"]?.string {
                        let parts = path.split(separator: "/")
                        let canonical = parts.filter { $0 != "." }.joined(separator: "/").lowercased()
                        let leaf = parts.last?.lowercased()
                        if (profile.template != nil && canonical.hasPrefix("clashit-rules-")) || canonical.isEmpty
                            || !cacheFiles.insert(canonical).inserted || path.hasPrefix("/")
                            || path.contains("\\") || parts.contains("..") || path.hasPrefix("~")
                            || leaf == "cache.db" || leaf?.hasPrefix("runtime-") == true
                        {
                            audit.note("\(name).path", .conflict, L10n.t("audit.conflict.providerPath"))
                        }
                    }
                }
            }
            if name == "log-level", tunnel {
                audit.note(name, .managed, L10n.t("audit.managed.tunLogLevel"))
                continue
            }
            pairs.append((key, value))
            let size = original.sequence?.count ?? original.mapping?.count
            audit.note(
                name, .original,
                size.map { L10n.t("count.fromSourceItems", $0) } ?? L10n.t("audit.original.preserved"))
        }
        if profile.template != nil {
            let source = try parsed(profile.yaml)
            audit.sourceRows =
                source.mapping?.map { k, v in
                    let name =
                        k.string.flatMap { passThrough.contains($0) || owners.contains($0) ? $0 : nil }
                        ?? L10n.t("common.unknownField")
                    return ConfigFinding(key: name, kind: .original, detail: sourceSummary(name, v))
                } ?? []
            audit.inspectNodeMappings(root)
        }
        if let mode = root["find-process-mode"] {
            audit.profileProcessMode = sourceSummary("find-process-mode", mode)
        } else if alwaysFindProcess {
            pairs.append(("find-process-mode", "always"))
            audit.note("find-process-mode", .user, L10n.t("audit.processLookup"))
        }
        if tunnel {
            let usesResolver = root["dns"]?["enable"]?.bool == true
            let tun: Node = [
                "enable": "true", "stack": "gvisor", "auto-route": "false",
                "auto-detect-interface": "true", "file-descriptor": "3", "mtu": "1500",
                "dns-hijack": usesResolver ? ["any:53", "tcp://any:53"] : Node([Node]()),
                "inet6-address": ["fdfe:dcba:9876::1/126"],
            ]
            pairs += [(Node("log-level"), Node("info")), (Node("tun"), tun)]
            audit.note(
                "tun", .managed,
                L10n.t(
                    "audit.managed.tunSummary", usesResolver ? L10n.t("common.enabled") : L10n.t("common.disabled"))
            )
        }
        if let rules = profile.overrides, !rules.isEmpty {
            guard root["rules"] == nil || root["rules"]?.sequence != nil else {
                throw Problem(L10n.t("error.yaml.invalidRules"))
            }
            var merged = rules.map { Node($0, .implicit, .doubleQuoted) }
            if let existing = root["rules"]?.sequence { merged.append(contentsOf: existing) }
            pairs.removeAll { $0.0.string == "rules" }
            pairs.append(("rules", Node(merged)))
            audit.note("rules", .user, L10n.t("count.priorityRules", rules.count))
        }
        let overrides: Node = [
            "mixed-port": Node(String(port)), "allow-lan": "false", "bind-address": "127.0.0.1",
            "external-controller": Node("127.0.0.1:\(controller ?? 0)"),
            "secret": Node(secret, .implicit, .doubleQuoted), "profile": ["store-selected": "true"],
        ]
        pairs += overrides.mapping!.map { ($0.key, $0.value) }
        audit.note("mixed-port", .managed, L10n.t("audit.managed.mixedPort", port))
        audit.note("allow-lan", .managed, L10n.t("audit.managed.allowLan"))
        audit.note("external-controller", .managed, L10n.t("audit.managed.controller"))
        audit.note("profile.store-selected", .managed, L10n.t("audit.managed.storeSelected"))
        var recorded = Set<String>()
        audit.rows = audit.rows.reversed().filter { row in
            row.kind != .managed || recorded.insert(row.key).inserted
        }.reversed()
        guard !audit.blocked && !audit.needsConsent else { return RuntimePlan(audit: audit, yaml: "") }
        let generated = Node(pairs)
        let yaml = try serialize(node: generated)
        guard let readback = try? compose(yaml: yaml), readback == generated else {
            throw Problem(L10n.t("error.yaml.roundtripChanged"))
        }
        for (key, original) in root.mapping! where !owners.contains(key.string ?? "") {
            if key.string == "rules" && profile.overrides?.isEmpty == false { continue }
            if key.string == "dns", audit.listener != nil {
                for (k, v) in original.mapping! where k.string != "listen" {
                    guard readback[key]?[k] == v else { throw Problem(L10n.t("error.yaml.dnsDependencyChanged")) }
                }
            } else if !(tunnel && key.string == "log-level"), readback[key] != original {
                throw Problem(L10n.t("error.yaml.unregisteredChange"))
            }
        }
        guard yaml.utf8.count <= maxSize * 2 else { throw Problem(L10n.t("error.yaml.runtimeTooLarge")) }
        return RuntimePlan(audit: audit, yaml: yaml)
    }
}

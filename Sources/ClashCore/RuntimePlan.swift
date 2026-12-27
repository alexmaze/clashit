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
        case original = "原文"
        case managed = "客户端"
        case user = "已授权"
        case review = "待授权"
        case conflict = "冲突"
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
    public var externalResolvers: [String] { resolvers.map { $0.host + ":" + String($0.port) } }
    public internal(set) var nodeUsesListener = false
    public internal(set) var dynamicResources = false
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
            throw Problem("收到网页，未创建版本。")
        }
        // Inspect shape only. Duplicate keys and semantic conflicts belong in review.
        guard yaml.utf8.count <= maxSize, let root = try? compose(yaml: yaml), root.mapping != nil,
            ["proxies", "proxy-groups", "proxy-providers", "rules", "<<"].contains(where: { root[Node($0)] != nil })
        else { throw Problem("内容不是完整的 Mihomo 配置，未创建版本。") }
        try requireOriginal(root)
    }

    private static func requireOriginal(_ root: Node) throws {
        if root["secret"]?.string.flatMap(UUID.init(uuidString:)) != nil,
            root["external-controller"]?.string?.hasPrefix("127.0.0.1:") == true,
            root["mixed-port"] != nil, root["profile"]?["store-selected"]?.bool == true,
            root["allow-lan"]?.bool == false, root["bind-address"]?.string == "127.0.0.1"
        {
            throw Problem("检测到运行副本，请重新下载订阅或导入本地源文件。")
        }
    }

    // Resolve merges before filtering so a hidden or duplicate key can't bypass the ownership checks.
    static func parsed(_ source: String) throws -> Node {
        guard source.utf8.count <= maxSize else { throw Problem("配置不能超过 8 MB。") }
        var remaining = 400_000
        var budget = maxSize * 2
        func expand(_ n: Node, _ depth: Int) throws -> Node {
            remaining -= 1
            guard depth <= 80, remaining >= 0 else { throw Problem("配置展开后超过安全限制。") }
            switch n {
            case .scalar(var scalar):
                budget -= scalar.string.utf8.count
                guard budget >= 0 else { throw Problem("配置展开后超过安全限制。") }
                scalar.anchor = nil
                return .scalar(scalar)
            case .sequence(let list): return Node(try list.map { try expand($0, depth + 1) })
            case .alias: throw Problem("配置包含无法解析的别名。")
            case .mapping(let map):
                var keys = Set<String>()
                var direct = [(Node, Node)]()
                var inherited = [(Node, Node)]()
                for pair in map {
                    guard let key = pair.key.string, keys.insert(key).inserted else {
                        throw Problem("配置存在重复或无效字段，请检查 YAML。")
                    }
                    let value = try expand(pair.value, depth + 1)
                    if key == "<<", pair.key.tag == Tag(.merge) {
                        let children = value.sequence.map { Array($0) } ?? [value]
                        for child in children {
                            guard let merged = child.mapping else { throw Problem("YAML 合并键必须引用映射。") }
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
            guard let n = try compose(yaml: source) else { throw Problem("配置为空。") }
            root = try expand(n, 0)
        } catch let error as Problem { throw error } catch let error as YamlError {
            switch error {
            case .scanner(_, _, let mark, _), .parser(_, _, let mark, _), .composer(_, _, let mark, _):
                throw Problem("YAML 第 \(mark.line) 行、第 \(mark.column) 列有误。")
            default: throw Problem("YAML 解析失败，请检查重复字段和语法。")
            }
        }
        guard root.mapping != nil,
            ["proxies", "proxy-groups", "proxy-providers", "rules"].contains(where: { root[Node($0)] != nil })
        else { throw Problem("请使用包含节点、策略组或规则的 Mihomo YAML 配置。") }
        return root
    }

    public static func audit(_ profile: Profile, port: Int, tunnel: Bool = false) throws -> ConfigurationAudit {
        try compile(profile, port: port, controller: nil, secret: "audit-placeholder", tunnel: tunnel).audit
    }

    public static func changes(_ profile: Profile, comparedTo previous: Profile?) throws -> [String] {
        guard let previous else { return [] }
        let old = try parsed(previous.yaml)
        let new = try parsed(profile.yaml)
        let fields = Set(
            (old.mapping?.compactMap(\.key.string) ?? []) + (new.mapping?.compactMap(\.key.string) ?? []))
        var result = fields.sorted().compactMap { key -> String? in
            let before = old[Node(key)]
            let after = new[Node(key)]
            guard before != after else { return nil }
            let field = key.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) == nil ? "未知字段" : key
            return (before == nil ? "新增 " : after == nil ? "删除 " : "修改 ") + field
        }
        if profile.overrides != previous.overrides { result.append("修改本地优先规则") }
        return result
    }

    static func sourceSummary(_ name: String, _ node: Node) -> String {
        if let n = node.sequence?.count ?? node.mapping?.count { return "\(n) 项" }
        if ["port", "mixed-port", "socks-port", "redir-port", "tproxy-port"].contains(name), let port = node.int {
            return String(port)
        }
        if [
            "allow-lan", "ipv6", "enable", "respect-rules", "use-hosts", "use-system-hosts", "tcp-concurrent",
            "unified-delay",
        ].contains(name), let flag = node.bool {
            return flag ? "开启" : "关闭"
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
        return "值已遮蔽"
    }

    static func compile(_ profile: Profile, port: Int, controller: Int?, secret: String, tunnel: Bool) throws
        -> RuntimePlan
    {
        guard (1024...65535).contains(port), controller.map({ (1024...65535).contains($0) && $0 != port }) ?? true
        else {
            throw Problem("请使用两个不同的端口，范围为 1024–65535。")
        }
        let root = try parsed(profile.yaml)
        try requireOriginal(root)
        var audit = ConfigurationAudit()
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
            guard let name = key.string else { throw Problem("存在无效字段。") }
            let safeName = passThrough.contains(name) || owners.contains(name) ? name : "未知字段"
            audit.sourceRows.append(.init(key: safeName, kind: .original, detail: sourceSummary(name, original)))
            var value = original
            if owners.contains(name) {
                let field: String
                switch name {
                case "mixed-port", "bind-address", "allow-lan", "port", "socks-port", "redir-port", "tproxy-port":
                    field = "代理入口由 Clashit 管理，仅监听 127.0.0.1:\(port)"
                case "cfw-bypass":
                    guard let entries = value.sequence, entries.allSatisfy({ $0.string != nil }) else {
                        audit.note(name, .conflict, "Windows 绕过列表格式不明确，请检查原文。")
                        continue
                    }
                    field = "Clash for Windows 的 \(entries.count) 项绕过设置仅保留在原文。macOS 沿用本机代理例外。"
                case "tun": field = tunnel ? "使用本机授权的隧道参数" : "由 TUN 开关管理，订阅不能启用隧道"
                case "profile": field = "本机仅保存策略选择"
                default: field = "由客户端管理，忽略订阅值"
                }
                if ["listeners", "tunnels", "authentication"].contains(name), value.sequence?.isEmpty != true {
                    audit.note(name, .conflict, "附加入口或认证可能改变访问权限，请移除冲突后重新审查。")
                } else if ["interface-name", "routing-mark"].contains(name) {
                    audit.note(name, .conflict, "订阅指定了出站网络，无法保证与当前接管方式一致。")
                } else {
                    audit.note(name, .managed, field)
                }
                continue
            }
            guard passThrough.contains(name) else {
                let safeKey =
                    name.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) == nil ? "未知字段" : name
                audit.note(safeKey, .conflict, "未分类字段，无法确认是否改变网络行为。请检查原文。")
                continue
            }
            if name == "dns" {
                value = try auditDNS(
                    root: root, profile: profile, dns: value, port: port, controller: controller, audit: &audit)
            }
            if name == "proxy-providers" || name == "rule-providers" {
                guard let providers = value.mapping else { throw Problem("资源集合格式错误。") }
                for (_, provider) in providers {
                    if provider["type"]?.string == "file" {
                        audit.note(name, .conflict, "外部文件未随原文导入，无法验证独立工作目录中的内容。")
                    } else if provider["type"]?.string != "inline" {
                        audit.dynamicResources = true
                        audit.note(name, .original, "动态集合由内核获取，远端内容不随配置版本回滚。")
                    }
                    if let path = provider["path"]?.string {
                        let parts = path.split(separator: "/")
                        let canonical = parts.filter { $0 != "." }.joined(separator: "/").lowercased()
                        let leaf = parts.last?.lowercased()
                        if canonical.isEmpty || !cacheFiles.insert(canonical).inserted || path.hasPrefix("/")
                            || path.contains("\\") || parts.contains("..") || path.hasPrefix("~")
                            || leaf == "cache.db" || leaf?.hasPrefix("runtime-") == true
                        {
                            audit.note("\(name).path", .conflict, "缓存路径超出独立的配置目录或与内核文件冲突。")
                        }
                    }
                }
            }
            if name == "log-level", tunnel {
                audit.note(name, .managed, "隧道启动需要 info 日志确认网卡就绪")
                continue
            }
            pairs.append((key, value))
            let size = original.sequence?.count ?? original.mapping?.count
            audit.note(name, .original, size.map { "来自原文 · \($0) 项" } ?? "保留原文设置")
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
            audit.note("tun", .managed, "gVisor · fd 3 · MTU 1500 · 局域网绕过 · DNS 接管\(usesResolver ? "开启" : "关闭")")
        }
        if let rules = profile.overrides, !rules.isEmpty {
            guard root["rules"] == nil || root["rules"]?.sequence != nil else { throw Problem("规则列表格式有误。") }
            var merged = rules.map { Node($0, .implicit, .doubleQuoted) }
            if let existing = root["rules"]?.sequence { merged.append(contentsOf: existing) }
            pairs.removeAll { $0.0.string == "rules" }
            pairs.append(("rules", Node(merged)))
            audit.note("rules", .user, "本地优先规则 \(rules.count) 条，置于原规则之前")
        }
        let overrides: Node = [
            "mixed-port": Node(String(port)), "allow-lan": "false", "bind-address": "127.0.0.1",
            "external-controller": Node("127.0.0.1:\(controller ?? 0)"),
            "secret": Node(secret, .implicit, .doubleQuoted), "profile": ["store-selected": "true"],
        ]
        pairs += overrides.mapping!.map { ($0.key, $0.value) }
        audit.note("mixed-port", .managed, "HTTP / SOCKS5 · 127.0.0.1:\(port)")
        audit.note("allow-lan", .managed, "关闭局域网代理，仅绑定 IPv4 回环接口")
        audit.note("external-controller", .managed, "仅本机访问 · 独立端口和随机密钥")
        audit.note("profile.store-selected", .managed, "保存所选策略")
        var recorded = Set<String>()
        audit.rows = audit.rows.reversed().filter { row in
            row.kind != .managed || recorded.insert(row.key).inserted
        }.reversed()
        guard !audit.blocked && !audit.needsConsent else { return RuntimePlan(audit: audit, yaml: "") }
        let generated = Node(pairs)
        let yaml = try serialize(node: generated)
        guard let readback = try? compose(yaml: yaml), readback == generated else {
            throw Problem("配置生成后字段或类型发生变化，未交给内核。")
        }
        for (key, original) in root.mapping! where !owners.contains(key.string ?? "") {
            if key.string == "rules" && profile.overrides?.isEmpty == false { continue }
            if key.string == "dns", audit.listener != nil {
                for (k, v) in original.mapping! where k.string != "listen" {
                    guard readback[key]?[k] == v else { throw Problem("DNS 依赖变化，已暂停启用。") }
                }
            } else if !(tunnel && key.string == "log-level"), readback[key] != original {
                throw Problem("检测到未登记的字段变更。")
            }
        }
        guard yaml.utf8.count <= maxSize * 2 else { throw Problem("运行配置过大。") }
        return RuntimePlan(audit: audit, yaml: yaml)
    }
}

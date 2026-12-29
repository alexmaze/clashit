import ClashL10n
import Foundation
import Network

public enum RouteKind: String, Codable, Sendable, CaseIterable {
    case main, auto, ai, development, media, telegram, apple, microsoft, ads, final, extra

    public var feeds: [String] {
        switch self {
        case .ai: ["geosite/openai", "geosite/anthropic", "geosite/google-gemini"]
        case .development: ["geosite/github", "geosite/docker"]
        case .media: ["geosite/youtube", "geosite/netflix"]
        case .telegram: ["geosite/telegram", "geoip/telegram"]
        case .apple, .microsoft: ["geosite/" + rawValue]
        case .ads: ["geosite/category-ads-all"]
        case .final: ["geosite/cn", "geoip/cn"]
        default: []
        }
    }

    var domains: [String] {
        switch self {
        case .ai:
            [
                "openai.com", "chatgpt.com", "oaistatic.com", "anthropic.com", "claude.ai", "gemini.google.com",
                "ai.google.dev",
            ]
        case .development:
            [
                "github.com", "githubusercontent.com", "githubassets.com", "docker.io", "docker.com", "npmjs.org",
                "pypi.org",
            ]
        case .media:
            [
                "youtube.com", "youtu.be", "googlevideo.com", "ytimg.com", "netflix.com", "nflxvideo.net",
                "spotify.com",
            ]
        case .telegram: ["t.me", "telegram.org", "telegram.me"]
        case .apple: ["apple.com", "icloud.com", "apple-dns.net", "mzstatic.com"]
        case .microsoft: ["microsoft.com", "windows.com", "office.com", "live.com", "bing.com"]
        case .ads: ["doubleclick.net", "googlesyndication.com", "adservice.google.com"]
        case .final:
            [
                "cn", "baidu.com", "taobao.com", "qq.com", "bilibili.com", "jd.com", "aliyun.com", "alipay.com",
                "163.com", "weibo.com", "zhihu.com",
            ]
        default: []
        }
    }
}

public struct RouteGroup: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var kind: RouteKind
    public var name: String
    public var target: String
    public init(kind: RouteKind = .extra, name: String, target: String) {
        self.kind = kind
        self.name = name
        self.target = target
    }
}

public struct SharedRule: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var enabled = true
    public var expression: String
    public var target: String
    public var noResolve: Bool
    public init(expression: String, target: String, noResolve: Bool = false) {
        self.expression = expression
        self.target = target
        self.noResolve = noResolve
    }
    var validPayload: Bool {
        let fields = expression.components(separatedBy: ",")
        guard fields.count == 2, !fields[1].isEmpty, !expression.contains(where: \.isNewline) else { return false }
        let value = fields[1]
        switch fields[0] {
        case "DST-PORT": return Int(value).map { (1...65535).contains($0) } == true
        case "IP-CIDR", "IP-CIDR6":
            let parts = value.components(separatedBy: "/")
            guard parts.count == 2, let length = Int(parts[1]) else { return false }
            return fields[0] == "IP-CIDR"
                ? IPv4Address(parts[0]) != nil && (0...32).contains(length)
                : IPv6Address(parts[0]) != nil && (0...128).contains(length)
        case "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD":
            return !value.contains(where: \.isWhitespace) && !value.contains("://")
        case "PROCESS-NAME": return true
        default: return false
        }
    }
    public var line: String { expression + "," + target + (noResolve ? ",no-resolve" : "") }
    public init(line: String) throws {
        var fields = line.components(separatedBy: ",")
        let flag = fields.last == "no-resolve"
        if flag { fields.removeLast() }
        guard fields.count >= 3, let policy = fields.popLast() else {
            throw Problem(L10n.t("template.invalidRule"))
        }
        self.init(expression: fields.joined(separator: ","), target: policy, noResolve: flag)
    }
}

public struct RuleTemplate: Codable, Equatable, Sendable, Identifiable {
    public static let originalID = UUID(uuidString: "AD5FB75A-20D4-4546-A4FB-E24A46C9400C")!
    public static let personalID = UUID(uuidString: "8597FC87-ADAF-410D-B202-6033DEABF9ED")!
    public private(set) var id: UUID
    public internal(set) var version = 1
    public var baseVersion = 1
    public var name: String
    public var summary = ""
    public var groups: [RouteGroup]
    public var rules: [SharedRule] = []
    public var upstreams = ["https://223.5.5.5/dns-query", "https://doh.pub/dns-query"]
    public var fakeIP = true
    public var exceptions = ["*.lan", "*.local", "localhost", "+.pool.ntp.org", "time.apple.com"]
    public var ipv6 = false
    public var sniff = false
    public var disabled: Set<String> = []
    public var updateHours = 24
    public internal(set) var packs: [String: RulePack] = [:]
    public var feeds: [String] { groups.flatMap(\.kind.feeds) }
    public var targets: [String] { ["DIRECT", "REJECT"] + groups.map(\.name) }
    public var readOnly: Bool { id == Self.originalID }
    public var title: String { "\(name) · V\(version)" }
    public static var balanced: Self {
        let main = L10n.t("template.group.main")
        let groups = RouteKind.allCases.dropLast().map { kind in
            let target =
                switch kind {
                case .main, .auto: ""
                case .apple, .microsoft: "DIRECT"
                case .ads: "REJECT"
                default: main
                }
            return RouteGroup(kind: kind, name: L10n.t("template.group." + kind.rawValue), target: target)
        }
        return Self(id: originalID, name: L10n.t("template.balanced"), groups: groups)
    }
    public func copy(personal: Bool = false) -> Self {
        var result = self
        result.id = personal ? Self.personalID : UUID()
        result.name = personal ? L10n.t("template.personal") : L10n.t("template.copyName", name)
        result.version = 1
        return result
    }

    public mutating func adoptDefaults() {
        let original = Self.balanced
        baseVersion = original.version
        groups = original.groups
        upstreams = original.upstreams
        fakeIP = original.fakeIP
        exceptions = original.exceptions
        ipv6 = original.ipv6
        sniff = original.sniff
        disabled = original.disabled
        updateHours = original.updateHours
    }

    public func validate() throws {
        let names = groups.map(\.name)
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            Set(names + ["DIRECT", "REJECT", "GLOBAL", "PASS", "COMPATIBLE", "REJECT-DROP"]).count == names.count
                + 6,
            groups.count <= 64,
            names.allSatisfy({
                !$0.isEmpty && !$0.contains(",") && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }),
            [RouteKind.main, .auto, .final].allSatisfy({ k in groups.filter { $0.kind == k }.count == 1 })
        else { throw Problem(L10n.t("template.invalidGroup")) }
        if let main = groups.first(where: { $0.kind == .main }), !main.target.isEmpty,
            !["DIRECT", "REJECT", groups.first(where: { $0.kind == .auto })?.name].contains(main.target)
        {
            throw Problem(L10n.t("template.groupReference", main.name))
        }
        for group in groups {
            var seen = Set<String>()
            var current = group
            while !current.target.isEmpty {
                guard seen.insert(current.name).inserted, targets.contains(current.target) else {
                    throw Problem(L10n.t("template.groupReference", group.name))
                }
                guard let next = groups.first(where: { $0.name == current.target }) else { break }
                current = next
            }
        }
        for (index, rule) in rules.enumerated() {
            guard rule.validPayload, targets.contains(rule.target)
            else {
                throw Problem(L10n.t("template.ruleReference", index + 1))
            }
        }
        guard !upstreams.isEmpty,
            upstreams.allSatisfy({ value in
                guard let url = URLComponents(string: value), url.scheme == "https", url.host?.isEmpty == false,
                    url.user == nil, url.password == nil, url.fragment == nil, url.query == nil
                else { return false }
                return true
            }), exceptions.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) })
        else { throw Problem(L10n.t("template.invalidDNS")) }
    }

    public var routing: [String] {
        func policy(_ kind: RouteKind) -> String { groups.first(where: { $0.kind == kind })?.name ?? "DIRECT" }
        var result = rules.filter(\.enabled).map(\.line)
        result += ["DOMAIN,localhost,DIRECT", "DOMAIN-SUFFIX,lan,DIRECT", "DOMAIN-SUFFIX,local,DIRECT"]
        for net in [
            "127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "100.64.0.0/10",
            "::1/128", "fc00::/7", "fe80::/10",
        ] {
            result.append("IP-CIDR,\(net),DIRECT,no-resolve")
        }
        result.append("DOMAIN,www.gstatic.com,\(policy(.main))")
        for kind in [RouteKind.ads, .ai, .development, .media, .telegram, .apple, .microsoft, .final] {
            guard groups.contains(where: { $0.kind == kind }) else { continue }
            let target = kind == .final ? "DIRECT" : policy(kind)
            result += kind.domains.map { "DOMAIN-SUFFIX,\($0),\(target)" }
            if kind == .telegram { result.append("IP-CIDR,149.154.160.0/20,\(target),no-resolve") }
            if kind == .final {
                result += ["IP-CIDR,223.5.5.0/24,DIRECT,no-resolve", "IP-CIDR,119.29.29.0/24,DIRECT,no-resolve"]
            }
            for key in kind.feeds where packs[key] != nil && !disabled.contains(key) {
                result.append(
                    "RULE-SET,\(Self.key(key)),\(target)" + (key == "geoip/telegram" ? ",no-resolve" : ""))
            }
        }
        return result + ["MATCH," + policy(.final)]
    }
    static func key(_ feed: String) -> String { "clashit-" + feed.replacingOccurrences(of: "/", with: "-") }
}

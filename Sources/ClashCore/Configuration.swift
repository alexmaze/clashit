import ClashL10n
import Foundation
import Yams

public struct Problem: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct Profile: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var subscription: URL?
    public var updated: Date
    public var yaml: String
    public var quota: Quota?
    public var refreshHours: Int?
    public var overrides: [String]?
    // Old useSystemNodeDNS keys are intentionally ignored when decoding the raw source.
    public var dnsAuthorization: DNSAuthorization?
    public var revision: UUID?
    public var template: RuleTemplate?
    public var inheritHosts: Bool?
    public var selectionKey: String { id.uuidString + "/" + (template?.id.uuidString ?? "full") }
    public var displayName: String {
        id == Self.local.id ? L10n.t("profile.builtIn.name") : name
    }

    public static let local = Profile(
        id: UUID(uuidString: "EB761EA5-D7A7-4B73-B295-4CE52A6F98B0")!, name: "Local Direct",
        yaml: """
            mode: rule
            proxy-groups:
              - name: Default
                type: select
                proxies: [DIRECT, REJECT]
            rules:
              - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
              - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
              - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
              - MATCH,Default
            """)

    public init(id: UUID = UUID(), name: String, subscription: URL? = nil, yaml: String) {
        self.id = id
        self.name = name
        self.subscription = subscription
        self.yaml = yaml
        updated = Date()
    }

    public static let example = """
        mode: rule
        proxy-groups:
          - name: Default
            type: select
            proxies: [DIRECT, REJECT]
        rules:
          - MATCH,Default
        """
}

public enum Configuration {
    public static let maxSize = 8 * 1024 * 1024
    static let passThrough: Set<String> = [
        "proxies", "proxy-groups", "proxy-providers", "rules", "rule-providers", "sub-rules",
        "mode", "ipv6", "log-level", "hosts", "dns", "sniffer", "tcp-concurrent",
        "unified-delay", "find-process-mode", "geodata-mode", "geodata-loader", "geosite-matcher",
        "global-client-fingerprint", "keep-alive-interval", "keep-alive-idle", "disable-keep-alive",
        "global-ua", "etag-support", "ntp", "tls", "experimental",
    ]

    public static func render(
        _ source: String, port: Int, controller: Int, secret: String, rules: [String] = [], tunnel: Bool = false
    ) throws -> String {
        var profile = Profile(name: "", yaml: source)
        profile.overrides = rules
        return try render(profile, port: port, controller: controller, secret: secret, tunnel: tunnel)
    }

    public static func render(
        _ profile: Profile, port: Int, controller: Int, secret: String,
        tunnel: Bool = false
    ) throws -> String {
        let result = try compile(profile, port: port, controller: controller, secret: secret, tunnel: tunnel)
        try result.audit.requireReady()
        return result.yaml
    }
}

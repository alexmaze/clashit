import ClashL10n
import CryptoKit
import Foundation
import Yams

// Provider paths belong to one sealed revision. Never look up a node by its display name alone.
public struct ResourceNode: Sendable, Identifiable, Equatable {
    public struct ID: Sendable, Hashable {
        public let revision: UUID
        public let provider: String?
        public let name: String
    }
    public let id: ID
    public let cached: Bool
    public let issue: String?
    private let yaml: String
    private let hosts: String?

    public static func list(_ profile: Profile, directory: URL, port: Int) throws -> [Self] {
        guard let revision = profile.revision else { throw Problem(L10n.t("geo.changed")) }
        try Configuration.audit(profile, port: port).requireReady()
        let root = try Configuration.effectiveRoot(profile)
        let paths = ResourceFeed.paths(root)
        var result = [Self]()
        var seen = Set<ID>()
        func add(_ raw: Node, _ provider: String? = nil, cached: Bool = false, override: Node? = nil) throws {
            guard let name = raw["name"]?.string, !name.isEmpty else { return }
            var node = raw
            var blocked = false
            for (key, value) in override?.mapping ?? [:] {
                guard let field = key.string,
                    ["udp", "tfo", "mptcp", "ip-version", "skip-cert-verify", "dialer-proxy"].contains(field)
                else {
                    blocked = true
                    continue
                }
                node[key] = value
            }
            let type = node["type"]?.string?.lowercased() ?? ""
            let supported = [
                "ss", "ssr", "vmess", "vless", "trojan", "hysteria", "hysteria2", "tuic", "wireguard",
                "socks5", "http", "snell", "anytls", "ssh", "mieru", "sudoku", "trusttunnel",
            ]
            let server = node["server"]?.string ?? ""
            let id = ID(revision: revision, provider: provider, name: name)
            guard seen.insert(id).inserted else { throw Problem(L10n.t("updateProxy.unavailable")) }
            blocked =
                blocked || !supported.contains(type) || server.isEmpty || node["port"] == nil
                || !(node["dialer-proxy"]?.string ?? "").isEmpty || node["interface-name"] != nil
                || node["routing-mark"] != nil || node["private-key-path"] != nil
            var hosts: String?
            if let value = root["hosts"]?[Node(server)] {
                let ips = value.sequence.map { Array($0) } ?? [value]
                if ips.allSatisfy({ ip in
                    guard let s = ip.string else { return false }
                    var v4 = in_addr()
                    var v6 = in6_addr()
                    return inet_pton(AF_INET, s, &v4) == 1 || inet_pton(AF_INET6, s, &v6) == 1
                }) {
                    hosts = try serialize(node: Node([(Node(server, .implicit, .doubleQuoted), value)]))
                } else {
                    blocked = true
                }
            }
            node["name"] = "chosen"
            result.append(
                Self(
                    id: id, cached: cached, issue: blocked ? L10n.t("updateProxy.dependency") : nil,
                    yaml: blocked ? "" : try serialize(node: node), hosts: hosts))
        }
        for raw in root["proxies"]?.sequence ?? [] { try add(raw) }
        for (key, item) in root["proxy-providers"]?.mapping ?? [:] {
            guard let name = key.string else { continue }
            let cached = item["type"]?.string == "http"
            let start = result.count
            do {
                guard
                    ["filter", "exclude-filter", "exclude-type"].allSatisfy({
                        (item[Node($0)]?.string ?? "").isEmpty
                    }),
                    item["override"] == nil || item["override"]?.mapping != nil
                else { throw Problem(L10n.t("updateProxy.dependency")) }
                let list: Node?
                if cached {
                    guard let path = paths["proxies"]?[name] else { throw Problem(L10n.t("updateProxy.cache")) }
                    let file = try ResourceFeed.file(directory, revision, path)
                    let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .linkCountKey])
                    guard info.isRegularFile == true, info.linkCount == 1,
                        (info.fileSize ?? Int.max) <= Configuration.maxSize
                    else { throw Problem(L10n.t("updateProxy.cache")) }
                    list = try Configuration.parsed(String(contentsOf: file, encoding: .utf8))["proxies"]
                } else {
                    list = item["payload"]
                }
                for raw in list?.sequence ?? [] { try add(raw, name, cached: cached, override: item["override"]) }
                guard result.count > start else { throw Problem(L10n.t("updateProxy.cache")) }
            } catch {
                result.removeSubrange(start...)
                result.append(
                    Self(
                        id: ID(revision: revision, provider: name, name: ""), cached: cached,
                        issue: L10n.t("updateProxy.cache"), yaml: "", hosts: nil))
            }
        }
        return result
    }

    // Only the selected outbound and an authenticated loopback listener enter the temporary home.
    func configuration(port: Int, password: String) throws -> Data {
        guard issue == nil, let proxy = try compose(yaml: yaml) else {
            throw Problem(L10n.t("updateProxy.unavailable"))
        }
        var root: Node = [
            "log-level": "silent", "mode": "rule", "allow-lan": "false", "rules": ["MATCH,REJECT"],
            "listeners": [
                [
                    "name": "download", "type": "http", "listen": "127.0.0.1", "port": Node(String(port)),
                    "users": [["username": "client", "password": Node(password, .implicit, .doubleQuoted)]],
                    "proxy": "chosen",
                ]
            ],
        ]
        root["proxies"] = Node([proxy])
        if let hosts { root["hosts"] = try compose(yaml: hosts) }
        return Data(try serialize(node: root).utf8)
    }
}

public struct ResourceFeed: Sendable, Equatable {
    public let name: String
    public let path: String
    public let url: URL
    public let headers: [String]
    public let limit: Int
    public let behavior: String
    public let format: String

    // Match Mihomo GetPathByHash for omitted paths. MD5 here is only a cache filename.
    static func paths(_ root: Node) -> [String: [String: String]] {
        var used = Set<String>()
        var duplicates = Set<String>()
        var paths = [String: [String: String]]()
        for (key, folder) in [("proxy-providers", "proxies"), ("rule-providers", "rules")] {
            for (id, item) in root[Node(key)]?.mapping ?? [:] {
                guard let name = id.string, item["type"]?.string == "http", let raw = item["url"]?.string else {
                    continue
                }
                var path = item["path"]?.string ?? ""
                if path.isEmpty {
                    let hash = Insecure.MD5.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
                    path = folder + "/" + hash
                }
                let pieces = path.split(separator: "/").filter { $0 != "." }
                guard !path.hasPrefix("/"), !path.hasPrefix("~"), !pieces.contains(".."),
                    !path.contains("\\"), !path.contains("\0"), !pieces.isEmpty
                else { continue }
                path = pieces.joined(separator: "/")
                let normalized = path.lowercased()
                guard
                    ![
                        "geoip.metadb", "country.mmdb", "geoip.db", "geoip.dat", "geosite.dat", "asn.mmdb",
                        "cache.db",
                    ].contains(normalized),
                    !normalized.hasPrefix("runtime-"), !normalized.hasPrefix("clashit-rules-")
                else { continue }
                if !used.insert(normalized).inserted { duplicates.insert(normalized) }
                paths[folder, default: [:]][name] = path
            }
        }
        return paths.mapValues { $0.filter { !duplicates.contains($0.value.lowercased()) } }
    }

    public static func file(_ directory: URL, _ revision: UUID, _ path: String) throws -> URL {
        let home = directory.resolvingSymlinksInPath().appendingPathComponent("revisions/\(revision.uuidString)")
        let file = home.appendingPathComponent(path)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), !path.split(separator: "/").contains(".."),
            file.standardizedFileURL.path.hasPrefix(home.path + "/"),
            file.resolvingSymlinksInPath().path == file.path
        else { throw Problem(L10n.t("geo.unsafe")) }
        return file
    }

    public static func read(_ profile: Profile, names: [String]) throws -> [Self] {
        let root = try Configuration.effectiveRoot(profile)
        let paths = paths(root)["rules"] ?? [:]
        let bad = Problem(L10n.t("updateProxy.unsupported"))
        return try names.map { name in
            guard let item = root["rule-providers"]?[Node(name)], let path = paths[name],
                let raw = item["url"]?.string, let url = URL(string: raw), url.host != nil,
                ["http", "https"].contains(url.scheme), url.user == nil, url.password == nil,
                let behavior = item["behavior"]?.string, ["domain", "ipcidr", "classical"].contains(behavior),
                item["header"] == nil || item["header"]?.mapping != nil
            else { throw bad }
            let format = item["format"]?.string ?? "yaml"
            guard ["text", "yaml", "mrs"].contains(format) else { throw bad }
            var headers = [String]()
            for (key, value) in item["header"]?.mapping ?? [:] {
                guard let field = key.string,
                    field.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil,
                    !["host", "connection", "content-length", "transfer-encoding", "proxy-authorization"].contains(
                        field.lowercased())
                else { throw bad }
                for entry in value.sequence.map({ Array($0) }) ?? [value] {
                    guard let content = entry.string, content.rangeOfCharacter(from: .controlCharacters) == nil
                    else { throw bad }
                    headers.append(field + ": " + content)
                }
            }
            let limit = item["size-limit"]?.int ?? 0
            return Self(
                name: name, path: path, url: url, headers: headers,
                limit: min(limit > 0 ? limit : Int.max, 128 * 1024 * 1024),
                behavior: behavior, format: format)
        }
    }
}

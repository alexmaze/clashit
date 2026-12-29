import ClashL10n
import CryptoKit
import Foundation
import Network

/// Keep content in the sealed revision. Mihomo reads only the generated file,
/// never a path or a rule action supplied by the download.
public struct RulePack: Codable, Equatable, Sendable {
    public let key: String
    public let digest: String
    public let count: Int
    var compressed: Data
    var file: String { "clashit-rules-\(digest).txt" }

    public static func source(_ key: String) throws -> URL {
        guard RouteKind.allCases.flatMap(\.feeds).contains(key),
            let url = URL(string: "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/\(key).list")
        else { throw Problem(L10n.t("template.invalidPack")) }
        return url
    }
    public init(key: String, data: Data) throws {
        _ = try Self.source(key)
        self.key = key
        let invalid = Problem(L10n.t("template.invalidPack"))
        guard data.count <= 4_194_304, let text = String(data: data, encoding: .utf8) else { throw invalid }
        let lines = text.split(separator: "\n")
        guard !lines.isEmpty, lines.count <= 200_000 else { throw invalid }
        var kept = [Substring]()
        for line in lines {
            guard line.utf8.count <= 255 else { throw invalid }
            if key.hasPrefix("geoip/") {
                let pair = line.split(separator: "/", omittingEmptySubsequences: false)
                guard pair.count == 2, let prefix = Int(pair[1]), String(prefix) == pair[1],
                    (IPv4Address(String(pair[0])) != nil && (8...32).contains(prefix))
                        || (IPv6Address(String(pair[0])) != nil && (16...128).contains(prefix))
                else { throw invalid }
            } else {
                let host = line.hasPrefix("+.") ? line.dropFirst(2) : line
                // Some feeds contain brand TLDs. Keep only explicitly scoped
                // ones, never accept a new broad suffix on a feed update.
                if !host.contains(".") {
                    let brands: [String: Set<String>] = [
                        "geosite/youtube": ["youtube"],
                        "geosite/apple": ["apple"],
                        "geosite/microsoft": [
                            "azure", "bing", "hotmail", "microsoft", "office", "skype", "windows", "xbox",
                        ],
                        "geosite/cn": ["cn"],
                    ]
                    guard line.hasPrefix("+."),
                        brands[key]?.contains(String(host)) == true || (key == "geosite/cn" && lines.count > 1000)
                    else { throw invalid }
                    if brands[key]?.contains(String(host)) != true { continue }
                }
                guard
                    host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                        (1...63).contains($0.utf8.count)
                            && $0.utf8.allSatisfy {
                                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                                    || $0 == 45 || $0 == 95
                            }
                    })
                else { throw invalid }
            }
            kept.append(line)
        }
        guard !kept.isEmpty else { throw invalid }
        count = kept.count
        let content = Data((kept.joined(separator: "\n") + "\n").utf8)
        digest = Self.hash(content)
        compressed = try (content as NSData).compressed(using: .lzfse) as Data
    }
    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    func install(in home: URL) throws {
        let data = try (compressed as NSData).decompressed(using: .lzfse) as Data
        guard Self.hash(data) == digest else { throw Problem(L10n.t("template.invalidPack")) }
        let path = home.appendingPathComponent(file)
        try data.write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }
    public static func download(_ key: String) async throws -> Self {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = try source(key)
        let (bytes, response) = try await session.bytes(from: url)
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200,
            response.expectedContentLength <= 4_194_304
        else { throw Problem(L10n.t("template.invalidPack")) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 4_194_304 else { throw Problem(L10n.t("template.invalidPack")) }
            data.append(byte)
        }
        return try Self(key: key, data: data)
    }
}

extension RuleTemplate {
    public mutating func update(_ key: String, with pack: RulePack) throws {
        guard key == pack.key, feeds.contains(key), !disabled.contains(key),
            pack.count >= max(1, (packs[key]?.count ?? 0) / 2)
        else { throw Problem(L10n.t("template.invalidPack")) }
        packs[key] = pack
    }
}

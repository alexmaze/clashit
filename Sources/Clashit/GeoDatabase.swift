import ClashCore
import ClashL10n
import Darwin
import Foundation
import ProcessSupport

enum GeoDatabase: String, CaseIterable, Identifiable, Sendable {
    case country = "geoip.metadb"
    case ip = "GeoIP.dat"
    case site = "GeoSite.dat"
    case asn = "ASN.mmdb"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .country: "GeoIP · MMDB"
        case .ip: "GeoIP · DAT"
        case .site: "GeoSite"
        case .asn: "ASN"
        }
    }
    var description: String {
        switch self {
        case .country: L10n.t("geo.country")
        case .ip: L10n.t("geo.ip")
        case .site: L10n.t("geo.site")
        case .asn: L10n.t("geo.asn")
        }
    }
    var icon: String {
        switch self {
        case .country: "globe.asia.australia"
        case .ip: "map"
        case .site: "safari"
        case .asn: "point.3.connected.trianglepath.dotted"
        }
    }

    static func referenced(in profile: OfflineProfile) -> Set<GeoDatabase> {
        var result = Set<GeoDatabase>()
        for rule in profile.rules {
            let kind = rule.prefix { $0 != "," }.trimmingCharacters(in: .whitespaces).uppercased()
            switch kind {
            case "GEOIP", "SRC-GEOIP": result.insert(profile.geodataMode ? .ip : .country)
            case "GEOSITE": result.insert(.site)
            case "IP-ASN", "SRC-IP-ASN": result.insert(.asn)
            default: break
            }
        }
        return result
    }

    // Only the selected rule is compiled. No subscription, DNS listener, controller or proxy port.
    func probe(download: Bool) -> String {
        let rule: String
        switch self {
        case .country, .ip: rule = "GEOIP,CN"
        case .site: rule = "GEOSITE,cn"
        case .asn: rule = "IP-ASN,13335"
        }
        var config = "geodata-mode: \(self == .ip)\nrules: [\"\(rule),DIRECT\", \"MATCH,DIRECT\"]\n"
        if !download {
            // A corrupt import must fail, never silently fall back to downloading another file.
            config +=
                "geox-url: {mmdb: 'offline://geo', geoip: 'offline://geo', "
                + "geosite: 'offline://geo', asn: 'offline://geo'}\n"
        }
        return config
    }
}

struct GeoStore: Sendable {
    struct Info: Codable, Equatable, Sendable {
        let size: Int
        let modified: Date
        let fileID: UInt64
    }

    let directory: URL
    let revision: UUID
    private var home: URL {
        directory.resolvingSymlinksInPath().appendingPathComponent("revisions/\(revision.uuidString)")
    }

    func file(_ database: GeoDatabase) throws -> URL {
        let folder = home
        let parent = folder.deletingLastPathComponent()
        let url = folder.appendingPathComponent(database.rawValue)
        guard parent.resolvingSymlinksInPath().path == parent.path,
            folder.resolvingSymlinksInPath().path == folder.path,
            url.resolvingSymlinksInPath().path == url.path
        else { throw Problem(L10n.t("geo.unsafe")) }
        return url
    }

    static func inspect(_ url: URL) throws -> Info? {
        var stat = stat()
        guard lstat(url.path, &stat) == 0 else {
            if errno == ENOENT { return nil }
            throw Problem(L10n.t("geo.unreadable"))
        }
        guard stat.st_mode & S_IFMT == S_IFREG, stat.st_nlink == 1 else {
            throw Problem(L10n.t("geo.unsafe"))
        }
        let date = Date(
            timeIntervalSince1970: Double(stat.st_mtimespec.tv_sec) + Double(stat.st_mtimespec.tv_nsec) / 1e9)
        return Info(size: Int(stat.st_size), modified: date, fileID: stat.st_ino)
    }

    func info(_ database: GeoDatabase) throws -> Info? { try Self.inspect(file(database)) }

    private static func checkSize(_ url: URL) throws {
        guard let file = try inspect(url), (1...128 * 1024 * 1024).contains(file.size) else {
            throw Problem(L10n.t("geo.invalid"))
        }
    }

    private func run(_ database: GeoDatabase, in temp: URL, core: String, download: Bool) async throws {
        let config = temp.appendingPathComponent("check.yaml")
        try Data(database.probe(download: download).utf8).write(to: config, options: .atomic)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: core)
        process.currentDirectoryURL = temp
        process.arguments = ["-d", temp.path, "-f", config.path, "-t"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ok = try await ChildProcess(process).run(timeout: download ? 95 : 15)
        try Task.checkCancellation()
        guard ok else { throw Problem(L10n.t(download ? "geo.downloadFailed" : "geo.invalid")) }
    }

    // Never let Mihomo repair or remove a live file during a check. Validate even a new download
    // a second time offline, since some versions retry a failed download without rechecking it.
    func validated(_ database: GeoDatabase, source: URL?, core: String) async throws -> Data {
        let temp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Engine.directory(temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        let staged = temp.appendingPathComponent(database.rawValue)
        if let source {
            try Self.checkSize(source)
            try FileManager.default.copyItem(at: source, to: staged)
        } else {
            try await run(database, in: temp, core: core, download: true)
        }
        try Self.checkSize(staged)
        let data = try Data(contentsOf: staged)
        if database == .country || database == .asn {
            // Both files have an MMDB container. Check its database_type as well as the core's parser.
            let tail = data.suffix(131_072)
            guard let marker = tail.range(of: Data("database_type".utf8), options: .backwards),
                marker.upperBound < tail.endIndex
            else { throw Problem(L10n.t("geo.invalid")) }
            let tag = tail[marker.upperBound]
            let bytes = tail[(marker.upperBound + 1)...].prefix(Int(tag & 31))
            let type = String(decoding: bytes, as: UTF8.self).lowercased()
            let isIP = ["geoip", "country", "city"].contains(where: type.contains) && !type.contains("asn")
            guard tag >> 5 == 2, database == .asn ? type.contains("asn") : isIP else {
                throw Problem(L10n.t("geo.invalid"))
            }
        }
        try await run(database, in: temp, core: core, download: false)
        return data
    }

    func install(_ data: Data, database: GeoDatabase, replacing expected: Info?) throws {
        let target = try file(database)
        try Engine.directory(home)
        let staging = home.appendingPathComponent(".geo-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        try data.write(to: staging, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        guard try info(database) == expected,
            renamex_np(staging.path, target.path, expected == nil ? UInt32(RENAME_EXCL) : 0) == 0
        else { throw Problem(L10n.t("geo.changed")) }
    }

    func trash(_ database: GeoDatabase, expected: Info) throws {
        guard try info(database) == expected else { throw Problem(L10n.t("geo.changed")) }
        try FileManager.default.trashItem(at: file(database), resultingItemURL: nil)
    }
}

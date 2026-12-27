import ClashL10n
import CryptoKit
import Foundation
import ProcessSupport
import Security

public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public var description: String { "\(major).\(minor).\(patch)" }

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        // Ignore pre-release tags such as 0.6.0-beta.1
        guard !text.contains("-") else { return nil }
        let parts = text.split(separator: ".")
        guard (2...3).contains(parts.count),
            let maj = Int(parts[0]), maj >= 0,
            let min = Int(parts[1]), min >= 0
        else { return nil }
        let pat: Int
        if parts.count == 3 {
            guard let parsed = Int(parts[2]), parsed >= 0 else { return nil }
            pat = parsed
        } else {
            pat = 0
        }
        major = maj
        minor = min
        patch = pat
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct AppAsset: Equatable, Sendable {
    public let name: String
    public let url: URL
    public let size: Int
    public let digest: String?

    public init(name: String, url: URL, size: Int, digest: String?) {
        self.name = name
        self.url = url
        self.size = size
        self.digest = digest
    }
}

public struct AppRelease: Equatable, Sendable {
    public let version: AppVersion
    public let tag: String
    public let pageURL: URL
    public let notes: String
    public let publishedAt: Date?
    public let asset: AppAsset?
    public let checksumsURL: URL?

    public init(
        version: AppVersion, tag: String, pageURL: URL, notes: String,
        publishedAt: Date?, asset: AppAsset? = nil, checksumsURL: URL? = nil
    ) {
        self.version = version
        self.tag = tag
        self.pageURL = pageURL
        self.notes = notes
        self.publishedAt = publishedAt
        self.asset = asset
        self.checksumsURL = checksumsURL
    }
}

public struct StagedAppUpdate: Equatable, Sendable {
    public let release: AppRelease
    public let directory: URL
    public let archiveURL: URL
    public let appURL: URL
    public let teamID: String?
}

public struct AppUpdater: Sendable {
    public static let defaultRepository = "alexmaze/clashit"
    #if arch(arm64)
        public static let arch = "arm64"
    #else
        public static let arch = "x86_64"
    #endif
    private static let maxArchiveSize = 256 * 1024 * 1024
    private static let maxChecksumSize = 256 * 1024
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 30
            self.session = URLSession(configuration: config)
        }
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        static func allowed(_ url: URL?) -> Bool {
            guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
                url.user == nil, url.password == nil, url.port == nil || url.port == 443
            else { return false }
            return [
                "api.github.com", "github.com", "release-assets.githubusercontent.com",
                "objects.githubusercontent.com",
            ].contains(host)
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(Self.allowed(request.url) ? request : nil)
        }
    }

    public static func validatedRepository(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}$"#, options: .regularExpression)
            != nil
        else {
            return nil
        }
        let repo = trimmed.split(separator: "/").last.map(String.init) ?? ""
        guard repo != ".", repo != ".." else { return nil }
        return trimmed
    }

    public static func parseSHA256(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        if value.hasPrefix("sha256:") { value = String(value.dropFirst(7)) }
        guard value.count == 64, value.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return nil
        }
        return value
    }

    public static func parseChecksums(_ data: Data) -> [String: String] {
        let text = String(decoding: data, as: UTF8.self)
        var result = [String: String]()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2, let hash = parseSHA256(String(parts[0])) else { continue }
            var name = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
            if !name.isEmpty { result[name] = hash }
        }
        return result
    }

    public func latest(repository: String = AppUpdater.defaultRepository) async throws -> AppRelease {
        guard let repo = Self.validatedRepository(repository),
            let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")
        else {
            throw Problem(L10n.t("error.appUpdater.invalidRepo"))
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Clashit", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request, delegate: RedirectGuard())
        guard let http = response as? HTTPURLResponse, RedirectGuard.allowed(http.url) else {
            throw Problem(L10n.t("error.appUpdater.unreachable"))
        }
        if http.statusCode == 404 {
            throw Problem(L10n.t("error.appUpdater.noRelease"))
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            let reset = http.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(TimeInterval.init)
            let delay = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            let now = Date()
            let retry = delay.map { now.addingTimeInterval($0) } ?? reset.map { Date(timeIntervalSince1970: $0) }
            if let retry, retry > now, retry.timeIntervalSince(now) <= 86400 {
                throw Problem(
                    L10n.t("error.kernelUpdater.rateLimitedAt", L10n.date(retry, date: .omitted, time: .standard)))
            }
            throw Problem(L10n.t("error.kernelUpdater.rateLimited"))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Problem(L10n.t("error.appUpdater.httpStatus", http.statusCode))
        }
        return try Self.parseRelease(data, repository: repo, arch: Self.arch)
    }

    static func parseRelease(_ data: Data, repository: String, arch: String = AppUpdater.arch) throws -> AppRelease {
        struct AssetPayload: Decodable {
            let name: String
            let browser_download_url: String
            let size: Int?
            let digest: String?
        }
        struct Payload: Decodable {
            let tag_name: String
            let html_url: String
            let body: String?
            let draft: Bool?
            let prerelease: Bool?
            let published_at: String?
            let assets: [AssetPayload]?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard payload.draft != true, payload.prerelease != true,
            let version = AppVersion(payload.tag_name)
        else {
            throw Problem(L10n.t("error.appUpdater.notStable"))
        }
        guard let page = URL(string: payload.html_url),
            page.scheme?.lowercased() == "https",
            page.host?.lowercased() == "github.com",
            page.path.lowercased().hasPrefix("/" + repository.lowercased() + "/releases")
        else {
            throw Problem(L10n.t("error.appUpdater.invalidPageURL"))
        }
        let assets = payload.assets ?? []
        let expectedSuffix = "-\(arch).zip"
        let matchedAsset: AppAsset? = assets.first { item in
            let lower = item.name.lowercased()
            return lower.hasPrefix("clashit-") && lower.hasSuffix(expectedSuffix)
        }.flatMap { item in
            guard let url = URL(string: item.browser_download_url), RedirectGuard.allowed(url) else { return nil }
            let size = max(0, item.size ?? 0)
            guard size <= maxArchiveSize else { return nil }
            return AppAsset(name: item.name, url: url, size: size, digest: parseSHA256(item.digest))
        }
        let checksumsURL: URL? = assets.first { item in
            let lower = item.name.lowercased()
            return lower == "sha256sums.txt" || lower == "sha256sums"
        }.flatMap { item in
            guard let url = URL(string: item.browser_download_url), RedirectGuard.allowed(url) else { return nil }
            return url
        }
        let date = payload.published_at.flatMap { ISO8601DateFormatter().date(from: $0) }
        let summary = (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return AppRelease(
            version: version, tag: payload.tag_name, pageURL: page,
            notes: String(summary.prefix(600)), publishedAt: date,
            asset: matchedAsset, checksumsURL: checksumsURL)
    }

    public func resolveDigest(for release: AppRelease) async throws -> String {
        guard let asset = release.asset else {
            throw Problem(L10n.t("error.appUpdater.noArchPackage", Self.arch))
        }
        if let digest = asset.digest { return digest }
        guard let checksumsURL = release.checksumsURL else {
            throw Problem(L10n.t("error.appUpdater.missingChecksums"))
        }
        var request = URLRequest(url: checksumsURL, timeoutInterval: 20)
        request.setValue("Clashit", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request, delegate: RedirectGuard())
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            RedirectGuard.allowed(http.url), data.count <= Self.maxChecksumSize
        else {
            throw Problem(L10n.t("error.appUpdater.checksumDownloadFailed"))
        }
        guard let hash = Self.parseChecksums(data)[asset.name] else {
            throw Problem(L10n.t("error.appUpdater.checksumMissingEntry", asset.name))
        }
        return hash
    }

    public func downloadAndVerify(
        _ release: AppRelease,
        stagingRoot: URL,
        expectedTeamID: String?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> StagedAppUpdate {
        guard let asset = release.asset else {
            throw Problem(L10n.t("error.appUpdater.noArchSeePage", Self.arch))
        }
        let expectedHash = try await resolveDigest(for: release)
        try Engine.directory(stagingRoot)
        let stagingDir = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try Engine.directory(stagingDir)
        let archiveURL = stagingDir.appendingPathComponent(asset.name)
        let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)

        do {
            try await downloadArchive(
                asset.url, to: archiveURL, expectedSize: asset.size,
                expectedSHA256: expectedHash, progress: progress)
            progress(1)
            try Task.checkCancellation()
            try Engine.directory(extractDir)
            try await extractZip(archiveURL, to: extractDir)
            try Task.checkCancellation()
            let appURL = extractDir.appendingPathComponent("Clashit.app", isDirectory: true)
            let teamID = try await Self.verifyAppBundle(
                at: appURL, expectedVersion: release.version, expectedArch: Self.arch, expectedTeamID: expectedTeamID)
            return StagedAppUpdate(
                release: release, directory: stagingDir, archiveURL: archiveURL, appURL: appURL, teamID: teamID)
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            throw error
        }
    }

    private func downloadArchive(
        _ url: URL, to destination: URL, expectedSize: Int,
        expectedSHA256: String, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.setValue("Clashit", forHTTPHeaderField: "User-Agent")
        let (stream, response) = try await session.bytes(for: request, delegate: RedirectGuard())
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse, RedirectGuard.allowed(http.url),
            (200..<300).contains(http.statusCode)
        else {
            throw Problem(L10n.t("error.appUpdater.downloadUntrusted"))
        }
        let declared = http.expectedContentLength > 0 ? Int(http.expectedContentLength) : expectedSize
        guard declared <= Self.maxArchiveSize else {
            throw Problem(L10n.t("error.appUpdater.archiveTooLargeLimit"))
        }
        guard FileManager.default.createFile(
            atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else {
            throw Problem(L10n.t("error.appUpdater.tempFileFailed"))
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var hasher = SHA256()
        var chunk = Data()
        chunk.reserveCapacity(65_536)
        var total = 0
        let denom = max(1, declared > 0 ? declared : Self.maxArchiveSize)
        let deadline = ContinuousClock.now + .seconds(240)
        var lastTick = ContinuousClock.now

        for try await byte in stream {
            chunk.append(byte)
            total += 1
            guard total <= Self.maxArchiveSize else { throw Problem(L10n.t("error.appUpdater.archiveTooLarge")) }
            if chunk.count >= 65_536 {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else {
                    throw Problem(L10n.t("error.appUpdater.downloadTimeout"))
                }
                hasher.update(data: chunk)
                try handle.write(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
                let now = ContinuousClock.now
                if now - lastTick >= .milliseconds(100) {
                    lastTick = now
                    progress(min(0.95, Double(total) / Double(denom)))
                }
            }
        }
        if !chunk.isEmpty {
            hasher.update(data: chunk)
            try handle.write(contentsOf: chunk)
        }
        try handle.synchronize()

        let actualHash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actualHash == expectedSHA256 else {
            throw Problem(L10n.t("error.appUpdater.shaMismatch"))
        }
    }

    private func extractZip(_ archive: URL, to destination: URL) async throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        task.arguments = ["-x", "-k", archive.path, destination.path]
        task.standardInput = FileHandle.nullDevice
        let result = try await ChildProcess(task).runCapturing(timeout: 60, maxBytes: 8192)
        guard result.ok else {
            throw Problem(L10n.t("error.appUpdater.extractFailed"))
        }
    }

    public static func teamIdentifier(of appURL: URL) -> String? {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &code) == errSecSuccess, let code,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess,
            let dict = info as? [String: Any],
            let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
            !team.isEmpty
        else { return nil }
        return team
    }

    public static func verifyAppBundle(
        at appURL: URL,
        expectedVersion: AppVersion,
        expectedArch: String = AppUpdater.arch,
        expectedTeamID: String?
    ) async throws -> String? {
        let fm = FileManager.default
        let resolved = appURL.resolvingSymlinksInPath()
        guard resolved.path == appURL.standardizedFileURL.path,
            let values = try? appURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            values.isDirectory == true, values.isSymbolicLink == false
        else {
            throw Problem(L10n.t("error.appUpdater.invalidAppBundle"))
        }
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
            let plist = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
            plist["CFBundleIdentifier"] as? String == "app.clashit.macos",
            plist["CFBundleExecutable"] as? String == "Clashit",
            let shortVersion = plist["CFBundleShortVersionString"] as? String,
            AppVersion(shortVersion) == expectedVersion
        else {
            throw Problem(L10n.t("error.appUpdater.metadataMismatch"))
        }

        for binary in ["Clashit", "ClashitTunnel", "mihomo"] {
            let binURL = appURL.appendingPathComponent("Contents/MacOS/\(binary)")
            guard fm.isExecutableFile(atPath: binURL.path) else {
                throw Problem(L10n.t("error.appUpdater.missingComponent", binary))
            }
            let lipo = Process()
            lipo.executableURL = URL(fileURLWithPath: "/usr/bin/lipo")
            lipo.arguments = [binURL.path, "-verify_arch", expectedArch]
            lipo.standardInput = FileHandle.nullDevice
            let check = try await ChildProcess(lipo).runCapturing(timeout: 10, maxBytes: 4096)
            guard check.ok else {
                throw Problem(L10n.t("error.appUpdater.archMismatch", binary, expectedArch))
            }
        }

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--verify", "--deep", "--strict", appURL.path]
        sign.standardInput = FileHandle.nullDevice
        let signResult = try await ChildProcess(sign).runCapturing(timeout: 20, maxBytes: 4096)
        guard signResult.ok else {
            throw Problem(L10n.t("error.appUpdater.signatureFailed"))
        }

        let stagedTeamID = teamIdentifier(of: appURL)
        if let expectedTeamID, stagedTeamID != expectedTeamID {
            throw Problem(L10n.t("error.appUpdater.teamIDMismatch"))
        }
        return stagedTeamID
    }

    public static func cleanupOldStaging(in root: URL, keeping: URL? = nil) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        let keepPath = keeping?.standardizedFileURL.path
        for item in items where item.standardizedFileURL.path != keepPath {
            try? fm.removeItem(at: item)
        }
    }
}

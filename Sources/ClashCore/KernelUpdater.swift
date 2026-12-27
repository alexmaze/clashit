import ClashL10n
import CryptoKit
import Foundation
import ProcessSupport
import zlib

public struct KernelVersion: Comparable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public var description: String { "\(major).\(minor).\(patch)" }

    public init?(_ text: String) {
        let raw = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let major = Int(parts[0]), let minor = Int(parts[1]),
            let patch = Int(parts[2]), min(major, minor, patch) >= 0
        else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
        guard description == raw else { return nil }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

public struct KernelRelease: Sendable, Equatable {
    public let version: KernelVersion
    let url: URL
    let digest: String
    let size: Int
}

public struct KernelUpdater: Sendable {
    #if arch(arm64)
        public static let arch = "arm64"
    #else
        public static let arch = "amd64-v1"
    #endif
    private static let maxArchive = 64 * 1024 * 1024
    private let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        static func allowed(_ url: URL?) -> Bool {
            guard let url, url.scheme == "https", let host = url.host,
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

    private func fetch(_ url: URL, limit: Int, progress: @Sendable (Double) -> Void) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.setValue("Clashit", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request, delegate: Redirects())
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, Redirects.allowed(http.url) else {
            throw Problem(L10n.t("error.kernelUpdater.unsupportedSource"))
        }
        guard http.statusCode == 200 else {
            if [403, 429].contains(http.statusCode) {
                let reset = http.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(TimeInterval.init)
                let delay = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                let now = Date()
                let retry =
                    delay.map { now.addingTimeInterval($0) } ?? reset.map { Date(timeIntervalSince1970: $0) }
                if let retry, retry > now, retry.timeIntervalSince(now) <= 86400 {
                    throw Problem(
                        L10n.t("error.kernelUpdater.rateLimitedAt", L10n.date(retry, date: .omitted, time: .standard)))
                }
                throw Problem(L10n.t("error.kernelUpdater.rateLimited"))
            }
            throw Problem(L10n.t("error.kernelUpdater.httpStatus", http.statusCode))
        }
        guard http.expectedContentLength <= limit else { throw Problem(L10n.t("error.kernelUpdater.sizeLimit")) }
        let deadline = ContinuousClock.now + .seconds(180)
        var data = Data()
        data.reserveCapacity(limit)
        for try await byte in bytes {
            if data.count % 262144 == 0 {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw Problem(L10n.t("error.kernelUpdater.timeout")) }
                progress(Double(data.count) / Double(limit))
            }
            guard data.count < limit else { throw Problem(L10n.t("error.kernelUpdater.sizeLimit")) }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }

    public func latest() async throws -> KernelRelease {
        let url = URL(string: "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest")!
        let data = try await fetch(url, limit: 2 * 1024 * 1024) { _ in }
        return try Self.parse(data)
    }

    static func parse(_ data: Data, arch: String = arch) throws -> KernelRelease {
        struct Release: Decodable {
            struct Asset: Decodable {
                let name: String
                enum CodingKeys: String, CodingKey {
                    case name, size, digest
                    case downloadURL = "browser_download_url"
                }
                let downloadURL: URL
                let size: Int
                let digest: String?
            }
            enum CodingKeys: String, CodingKey {
                case draft, prerelease, assets
                case tag = "tag_name"
            }
            let tag: String
            let draft, prerelease: Bool
            let assets: [Asset]
        }
        guard let info = try? JSONDecoder().decode(Release.self, from: data), !info.draft, !info.prerelease,
            let version = KernelVersion(info.tag), info.tag == "v\(version)"
        else { throw Problem(L10n.t("error.kernelUpdater.invalidRelease")) }
        let name = "mihomo-darwin-\(arch)-v\(version).gz"
        let matches = info.assets.filter { $0.name == name }
        guard matches.count == 1, let asset = matches.first, (1...maxArchive).contains(asset.size),
            asset.downloadURL.absoluteString
                == "https://github.com/MetaCubeX/mihomo/releases/download/v\(version)/\(name)",
            let digest = asset.digest, digest.hasPrefix("sha256:"), digest.count == 71,
            digest.dropFirst(7).allSatisfy(\.isHexDigit)
        else { throw Problem(L10n.t("error.kernelUpdater.missingAsset")) }
        return KernelRelease(
            version: version, url: asset.downloadURL,
            digest: String(digest.dropFirst(7)).lowercased(), size: asset.size)
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func inflateArchive(_ archive: Data, limit: Int = 128 * 1024 * 1024) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Problem(L10n.t("error.kernelUpdater.gzipInit")) }
        defer { inflateEnd(&stream) }
        return try archive.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            var output = Data()
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                try Task.checkCancellation()
                let status = chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let count = chunk.count - Int(stream.avail_out)
                guard output.count + count <= limit else { throw Problem(L10n.t("error.kernelUpdater.unpackedTooLarge")) }
                output.append(contentsOf: chunk.prefix(count))
                if status == Z_STREAM_END, stream.avail_in == 0 { return output }
                guard status == Z_OK, count > 0 else { throw Problem(L10n.t("error.kernelUpdater.corruptArchive")) }
            }
        }
    }

    static func binary(_ archive: Data, release: KernelRelease) throws -> Data {
        guard archive.count == release.size, hash(archive) == release.digest else {
            throw Problem(L10n.t("error.kernelUpdater.digestMismatch"))
        }
        let data = try inflateArchive(archive)
        let cpu: UInt8 = arch == "arm64" ? 12 : 7
        guard data.count >= 32, data.starts(with: [0xcf, 0xfa, 0xed, 0xfe, cpu, 0, 0, 1]),
            data[12..<16].elementsEqual([2, 0, 0, 0])
        else { throw Problem(L10n.t("error.kernelUpdater.invalidBinary")) }
        return data
    }

    static func verifyVersion(at url: URL, expected: KernelVersion) async throws {
        let process = Process()
        process.executableURL = url
        process.arguments = ["-v"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard try await ChildProcess(process).run(timeout: 8) else {
            throw Problem(L10n.t("error.kernelUpdater.launchFailed"))
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let fields = output.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 5, fields[0] == "Mihomo", fields[1] == "Meta",
            KernelVersion(String(fields[2])) == expected, fields[3] == "darwin",
            output.contains("with_gvisor")
        else { throw Problem(L10n.t("error.kernelUpdater.versionMismatch")) }
    }

    public func download(
        _ release: KernelRelease, store: KernelStore,
        progress: @Sendable (Double) -> Void
    ) async throws -> KernelArtifact {
        let archive = try await fetch(release.url, limit: release.size, progress: progress)
        progress(1)
        let executable = try Self.binary(archive, release: release)
        try Task.checkCancellation()
        return try await store.install(executable, version: release.version)
    }
}

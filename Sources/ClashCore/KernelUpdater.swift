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
    private let releases: GitHubReleases

    public init(session: URLSession? = nil) {
        releases = GitHubReleases(session: session)
    }

    private func fetch(_ url: URL, limit: Int, progress: @Sendable (Double) -> Void) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.setValue("Clashit", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await releases.session.bytes(for: request, delegate: GitHubRedirects())
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, GitHubRedirects.allowed(http.url) else {
            throw Problem(L10n.t("error.kernelUpdater.unsupportedSource"))
        }
        guard http.statusCode == 200 else {
            if http.statusCode == 429 { try GitHubReleases.checkStatus(http) }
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

    public func latest(newerThan current: KernelVersion) async throws -> KernelRelease? {
        let page = try await releases.latestPage("MetaCubeX/mihomo")
        guard let version = KernelVersion(page.tag), page.tag == "v\(version)" else {
            throw Problem(L10n.t("error.kernelUpdater.invalidRelease"))
        }
        guard version > current else { return nil }
        let assets = try await releases.assets(for: page)
        guard let asset = try assets.asset(named: "mihomo-darwin-\(Self.arch)-\(page.tag).gz"),
            let digest = asset.digest
        else { throw Problem(L10n.t("error.kernelUpdater.missingAsset")) }
        let size = try await releases.size(of: asset.url, limit: Self.maxArchive)
        return KernelRelease(version: version, url: asset.url, digest: digest, size: size)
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

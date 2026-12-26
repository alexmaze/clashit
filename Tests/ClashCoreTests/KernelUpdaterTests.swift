import Foundation
import Testing

@testable import ClashCore

private let gzip = Data([
    31, 139, 8, 0, 0, 0, 0, 0, 2, 255, 203, 78, 45, 202, 75, 205, 1, 0, 171, 154, 210, 93, 6, 0, 0, 0,
])

private func metadata(
    version: String = "1.10.0", prerelease: Bool = false,
    host: String = "github.com", arch: String = KernelUpdater.arch, digest: String? = KernelUpdater.hash(gzip)
) -> Data {
    let name = "mihomo-darwin-\(arch)-v\(version).gz"
    let asset: [String: Any] = [
        "name": name, "size": gzip.count,
        "digest": digest.map { "sha256:" + $0 } ?? "",
        "browser_download_url": "https://\(host)/MetaCubeX/mihomo/releases/download/v\(version)/\(name)",
    ]
    return try! JSONSerialization.data(withJSONObject: [
        "tag_name": "v\(version)", "draft": false,
        "prerelease": prerelease, "assets": [asset],
    ])
}

@Test func kernelStableMatching() throws {
    let release = try KernelUpdater.parse(metadata())
    #expect(release.version > KernelVersion("v1.9.12")!)
    #expect(KernelVersion("1.10.0") == release.version)
    for data in [
        metadata(version: "1.2.0-alpha"), metadata(version: "1.2.0/.."),
        metadata(prerelease: true), metadata(host: "example.org"), metadata(arch: "amd64"),
        metadata(digest: nil), metadata(digest: "0"),
    ] {
        #expect(throws: Problem.self) { try KernelUpdater.parse(data) }
    }
    #expect(try KernelUpdater.parse(metadata(arch: "amd64-v1"), arch: "amd64-v1").version == release.version)
}

@Test func kernelBoundedExtraction() throws {
    #expect(try KernelUpdater.inflateArchive(gzip) == Data("kernel".utf8))
    #expect(throws: Problem.self) { try KernelUpdater.inflateArchive(gzip, limit: 5) }
    #expect(throws: Problem.self) { try KernelUpdater.inflateArchive(gzip.dropLast()) }
    #expect(throws: Problem.self) { try KernelUpdater.inflateArchive(gzip + gzip) }
    let release = try KernelUpdater.parse(metadata())
    #expect(throws: Problem.self) { try KernelUpdater.binary(gzip, release: release) }
    var damaged = gzip
    damaged[1] = 1
    #expect(throws: Problem.self) { try KernelUpdater.binary(damaged, release: release) }
}

private final class ReleaseStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let status = Int(request.value(forHTTPHeaderField: "TestStatus") ?? "200")!
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: url, statusCode: status,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: metadata())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func kernelMockedHTTP() async throws {
    for code in [200, 429, 500] {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReleaseStub.self]
        config.httpAdditionalHeaders = ["TestStatus": String(code)]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let updater = KernelUpdater(session: session)
        if code == 200 {
            let release = try await updater.latest()
            #expect(release.version.description == "1.10.0")
        } else {
            await #expect(throws: Problem.self) { try await updater.latest() }
        }
    }
}

@Test func kernelCancelledExtraction() async {
    let task = Task {
        while !Task.isCancelled { await Task.yield() }
        return try KernelUpdater.inflateArchive(gzip)
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
}

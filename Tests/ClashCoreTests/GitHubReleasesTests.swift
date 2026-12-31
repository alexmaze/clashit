import Foundation
import Testing
import os

@testable import ClashCore

private let digest = String(repeating: "d", count: 64)
private let appPackage = "Clashit-v1.2.3-\(AppUpdater.arch).zip"
private let kernelPackage = "mihomo-darwin-\(KernelUpdater.arch)-v1.2.3.gz"
private let installed = KernelVersion("1.2.2")!

private final class ReleasePageStub: URLProtocol, @unchecked Sendable {
    static let currentRequests = OSAllocatedUnfairLock(initialState: [String]())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let app = url.path.contains("/alexmaze/clashit/")
        let repo = app ? "alexmaze/clashit" : "MetaCubeX/mihomo"
        let name = app ? appPackage : kernelPackage
        let path = "/\(repo)/releases"
        let asset = "\(path)/download/v1.2.3/\(name)"
        let mode = request.value(forHTTPHeaderField: "TestMode") ?? ""
        if mode == "current" {
            Self.currentRequests.withLock { $0.append("\(request.httpMethod!) \(url.absoluteString)") }
        }
        var headers: [String: String] = [:]
        var body = ""
        var status = 200
        switch (request.httpMethod, url.host, url.path) {
        case ("HEAD", "github.com", "\(path)/latest"):
            status = Int(mode) ?? 302
            let base = mode == "wrongRepo" ? "/other/repo/releases" : path
            let tag = mode == "prerelease" ? "v1.2.3-beta" : "v1.2.3"
            let host = mode == "wrongHost" ? "github.com.example.org" : "github.com"
            headers = ["Location": "https://\(host)\(base)/tag/\(tag)"]
        case ("GET", "github.com", "\(path)/expanded_assets/v1.2.3"):
            let hash =
                mode == "missing" || mode == "sums" ? "" : "<span>sha256:\(mode == "bad" ? "0" : digest)</span>"
            let link = mode == "wrongArch" ? asset + ".other" : asset
            let row = "<li><a href=\"\(link)\">\(name)</a>\(hash)</li>"
            let sums = "<li><a href=\"\(path)/download/v1.2.3/SHA256SUMS.txt\">SHA256SUMS.txt</a></li>"
            body = """
                <ul>\(row)\(mode == "duplicate" ? row : "")\(mode == "sums" ? sums : "")
                <li><a href="/other">Other</a><span>sha256:\(String(repeating: "a", count: 64))</span></li></ul>
                """
        case ("GET", "github.com", "\(path)/tag/v1.2.3") where app:
            body = "<div data-test-selector=\"body-content\"><p>Release <strong>notes</strong></p></div>"
        case ("HEAD", "github.com", asset) where !app:
            headers = ["Content-Length": mode == "oversize" ? "99999999" : "12345"]
        default:
            Issue.record("Unexpected update request: \(request)")
            status = 500
        }
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: Data(body.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }

    static func session(_ mode: String = "normal") -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReleasePageStub.self]
        config.httpAdditionalHeaders = ["TestMode": mode]
        return URLSession(configuration: config)
    }
}

@Test func releasePageOnlyChecksTagWhenCurrent() async throws {
    let session = ReleasePageStub.session("current")
    defer { session.invalidateAndCancel() }
    let app = try await AppUpdater(session: session).latest(currentVersion: AppVersion("1.2.3"))
    #expect(app.version == AppVersion("1.2.3") && app.asset == nil)
    let core = try await KernelUpdater(session: session).latest(newerThan: KernelVersion("1.2.4")!)
    #expect(core == nil)
    let requests = ReleasePageStub.currentRequests.withLock { $0 }
    #expect(
        requests == [
            "HEAD https://github.com/alexmaze/clashit/releases/latest",
            "HEAD https://github.com/MetaCubeX/mihomo/releases/latest",
        ])
}

@Test func releasePageMatchesAssetsAndNotes() async throws {
    let session = ReleasePageStub.session()
    defer { session.invalidateAndCancel() }
    let app = try await AppUpdater(session: session).latest(currentVersion: AppVersion("1.2.2"))
    #expect(app.version == AppVersion("1.2.3"))
    #expect(app.pageURL.absoluteString == "https://github.com/alexmaze/clashit/releases/tag/v1.2.3")
    #expect(app.notes == "Release notes")
    #expect(app.asset?.digest == digest)
    #expect(
        app.asset?.url.absoluteString
            == "https://github.com/alexmaze/clashit/releases/download/v1.2.3/\(appPackage)")
    let found = try await KernelUpdater(session: session).latest(newerThan: installed)
    let core = try #require(found)
    #expect(core.version == KernelVersion("1.2.3"))
    #expect(core.size == 12345)
    #expect(core.digest == digest)
    #expect(
        core.url.absoluteString == "https://github.com/MetaCubeX/mihomo/releases/download/v1.2.3/\(kernelPackage)")
}

@Test func releasePageAllowsOfficialAppChecksumFile() async throws {
    let session = ReleasePageStub.session("sums")
    defer { session.invalidateAndCancel() }
    let app = try await AppUpdater(session: session).latest()
    #expect(app.asset != nil && app.asset?.digest == nil)
    #expect(
        app.checksumsURL?.absoluteString
            == "https://github.com/alexmaze/clashit/releases/download/v1.2.3/SHA256SUMS.txt")
    await #expect(throws: Problem.self) { try await KernelUpdater(session: session).latest(newerThan: installed) }
}

@Test func releasePageRejectsUnverifiedAssetsAndHTTPFailures() async {
    for mode in [
        "403", "429", "500", "wrongHost", "wrongRepo", "prerelease", "wrongArch", "missing", "bad", "duplicate",
        "oversize",
    ] {
        let session = ReleasePageStub.session(mode)
        defer { session.invalidateAndCancel() }
        await #expect(throws: Problem.self) {
            try await KernelUpdater(session: session).latest(newerThan: installed)
        }
        if mode != "oversize" {
            await #expect(throws: Problem.self) { try await AppUpdater(session: session).latest() }
        }
    }
}

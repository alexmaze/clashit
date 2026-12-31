import ClashL10n
import Foundation

final class GitHubRedirects: NSObject, URLSessionTaskDelegate {
    static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
            url.user == nil, url.password == nil, url.port == nil || url.port == 443
        else { return false }
        return [
            "github.com", "release-assets.githubusercontent.com",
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

struct GitHubReleases: Sendable {
    let session: URLSession

    init(session: URLSession?) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 30
            self.session = URLSession(configuration: config)
        }
    }

    // Read the release tag from Location without fetching the entire release page.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private func request(_ url: URL, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Clashit", forHTTPHeaderField: "User-Agent")
        request.httpMethod = method
        return request
    }

    static func checkStatus(_ http: HTTPURLResponse) throws {
        if http.statusCode == 429 {
            if let delay = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init),
                (1...86400).contains(delay)
            {
                let retry = Date().addingTimeInterval(delay)
                throw Problem(
                    L10n.t("error.kernelUpdater.rateLimitedAt", L10n.date(retry, date: .omitted, time: .standard)))
            }
            throw Problem(L10n.t("error.kernelUpdater.rateLimited"))
        }
        if http.statusCode == 404 { throw Problem(L10n.t("error.appUpdater.noRelease")) }
        guard http.statusCode < 400 else { throw Problem(L10n.t("error.appUpdater.httpStatus", http.statusCode)) }
    }

    private func document(_ url: URL) async throws -> XMLDocument {
        let (bytes, response) = try await session.bytes(for: request(url), delegate: NoRedirect())
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.url == url else {
            throw Problem(L10n.t("error.appUpdater.unreachable"))
        }
        try Self.checkStatus(http)
        guard http.statusCode == 200 else { throw Problem(L10n.t("error.appUpdater.invalidPageURL")) }
        let limit = 2 * 1024 * 1024
        guard http.expectedContentLength <= limit else { throw Problem(L10n.t("error.kernelUpdater.sizeLimit")) }
        var data = Data()
        let deadline = ContinuousClock.now + .seconds(45)
        for try await byte in bytes {
            if data.count % 65536 == 0 {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            }
            guard data.count < limit else { throw Problem(L10n.t("error.kernelUpdater.sizeLimit")) }
            data.append(byte)
        }
        try Task.checkCancellation()
        return try XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    }

    struct Page: Sendable {
        let repository: String
        let tag: String
        let url: URL
    }

    func latestPage(_ repository: String) async throws -> Page {
        guard let repo = AppUpdater.validatedRepository(repository) else {
            throw Problem(L10n.t("error.appUpdater.invalidRepo"))
        }
        let base = "https://github.com/\(repo)/releases"
        let url = URL(string: base + "/latest")!
        let (_, response) = try await session.data(for: request(url, method: "HEAD"), delegate: NoRedirect())
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == url else {
            throw Problem(L10n.t("error.appUpdater.unreachable"))
        }
        try Self.checkStatus(http)
        guard [301, 302, 307, 308].contains(http.statusCode),
            let location = http.value(forHTTPHeaderField: "Location"),
            let tag = location.split(separator: "/").last.map(String.init),
            tag.range(of: #"^[vV]?[0-9]+\.[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
            location == base + "/tag/" + tag, let page = URL(string: location)
        else { throw Problem(L10n.t("error.appUpdater.invalidPageURL")) }
        return Page(repository: repo, tag: tag, url: page)
    }

    func notes(for page: Page) async throws -> String {
        let html = try await document(page.url)
        let body = try html.nodes(forXPath: "//div[@data-test-selector='body-content']").first?.stringValue ?? ""
        return String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
    }

    func assets(for page: Page) async throws -> Assets {
        let url = URL(string: "https://github.com/\(page.repository)/releases/expanded_assets/\(page.tag)")!
        return try await Assets(page: page, document: document(url))
    }

    struct Assets {
        let page: Page
        let document: XMLDocument

        // GitHub renders each asset and its digest in one list item. Never pair a
        // filename with a digest from a different row or use an arbitrary link.
        func asset(named name: String) throws -> (url: URL, digest: String?)? {
            let path = "/\(page.repository)/releases/download/\(page.tag)/\(name)"
            let links = try document.nodes(forXPath: "//li//a/@href").filter { $0.stringValue == path }
            if links.isEmpty { return nil }
            guard links.count == 1, let link = links.first,
                let row = try link.nodes(forXPath: "ancestor::li[1]").first,
                try row.nodes(forXPath: ".//a").count == 1,
                let url = URL(string: "https://github.com" + path)
            else { throw Problem(L10n.t("error.kernelUpdater.missingAsset")) }
            let hashes = try row.nodes(forXPath: ".//span[starts-with(text(), 'sha256:')]")
            if hashes.isEmpty { return (url, nil) }
            guard hashes.count == 1, let digest = AppUpdater.parseSHA256(hashes.first?.stringValue)
            else { throw Problem(L10n.t("error.kernelUpdater.missingAsset")) }
            return (url, digest)
        }
    }

    // GitHub rounds sizes on the web page. Keep the exact archive length check.
    func size(of url: URL, limit: Int) async throws -> Int {
        let (_, response) = try await session.data(for: request(url, method: "HEAD"), delegate: GitHubRedirects())
        guard let http = response as? HTTPURLResponse, GitHubRedirects.allowed(http.url), http.statusCode == 200,
            (1...Int64(limit)).contains(http.expectedContentLength)
        else { throw Problem(L10n.t("error.kernelUpdater.missingAsset")) }
        return Int(http.expectedContentLength)
    }
}

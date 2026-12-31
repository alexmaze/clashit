import ClashL10n
import Foundation
import ProcessSupport

private struct DisposableCore: Sendable {
    let home: URL
    let child: ChildProcess

    static func launch(core: String, home: URL, data: Data) async throws -> Self {
        let config = home.appendingPathComponent("config.yaml")
        guard
            FileManager.default.createFile(
                atPath: config.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw Problem(L10n.t("error.engine.tempConfigFailed")) }
        defer { try? FileManager.default.removeItem(at: config) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: core)
        proc.currentDirectoryURL = home
        proc.arguments = ["-d", home.path, "-f", config.path, "-post-up", "/usr/bin/touch ready"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let child = ChildProcess(proc)
        try child.launch()
        do {
            for _ in 0..<200 {
                try Task.checkCancellation()
                guard proc.isRunning else { break }
                if FileManager.default.fileExists(atPath: home.appendingPathComponent("ready").path) {
                    return Self(home: home, child: child)
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw Problem(L10n.t("updateProxy.start"))
        } catch {
            child.stop()
            throw error
        }
    }
}

/// A bad response from a single resource does not invalidate the selected route.
public struct InvalidResourceResponse: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { L10n.t("updateProxy.badSource") }
}

public struct ResourceTransport: Sendable {
    private let instance: DisposableCore
    private let port: Int
    private let password: String
    private var home: URL { instance.home }

    public static func open(_ node: ResourceNode, core: String) async throws -> Self {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Engine.directory(dir)
        do {
            let port = try Engine.freePort()
            let password = UUID().uuidString
            let instance = try await DisposableCore.launch(
                core: core, home: dir, data: node.configuration(port: port, password: password))
            let route = Self(instance: instance, port: port, password: password)
            do { try await route.checkOwner() } catch {
                instance.child.stop()
                throw error
            }
            return route
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    public func close() {
        instance.child.stop()
        try? FileManager.default.removeItem(at: home)
    }

    private func checkOwner() async throws {
        let process = instance.child.task
        guard process.isRunning else { throw Problem(L10n.t("updateProxy.disconnected")) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = [
            "-nP", "-a", "-p", String(process.processIdentifier), "-iTCP:\(port)", "-sTCP:LISTEN", "-Fn",
        ]
        let result = try await ChildProcess(task).runCapturing(timeout: 3)
        guard result.ok, process.isRunning,
            String(decoding: result.stdout, as: UTF8.self).split(separator: "\n").contains(
                Substring("n127.0.0.1:\(port)"))
        else { throw Problem(L10n.t("updateProxy.start")) }
    }

    // Use a private curl config instead of arguments for URLs, credentials and provider headers.
    // Force CONNECT even for HTTP. Never consult user curlrc, system proxies, or NO_PROXY.
    public func download(_ url: URL, headers: [String] = [], limit: Int, redirects: Bool = true) async throws
        -> Data
    {
        try await checkOwner()
        let invalid = InvalidResourceResponse()
        guard ["https", "http"].contains(url.scheme), url.host != nil, url.user == nil, url.password == nil,
            limit > 0, limit <= 128 * 1024 * 1024
        else { throw invalid }
        let input = home.appendingPathComponent(UUID().uuidString)
        let output = home.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: output)
        }
        func quoted(_ s: String) throws -> String {
            guard s.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalid }
            return "\""
                + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var config = "proxy-user = \"client:\(password)\"\nurl = \(try quoted(url.absoluteString))\n"
        for header in headers { config += "header = \(try quoted(header))\n" }
        guard
            FileManager.default.createFile(
                atPath: input.path, contents: Data(config.utf8), attributes: [.posixPermissions: 0o600])
        else { throw invalid }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        proc.currentDirectoryURL = home
        proc.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        proc.standardInput = FileHandle.nullDevice
        var args = [
            "-q", "--silent", "--globoff", "--noproxy", "", "--proxy", "http://127.0.0.1:\(port)",
            "--proxytunnel", "--proto", "=http,https", "--max-filesize", String(limit), "--connect-timeout", "15",
            "--max-time", "95", "--output", output.path, "--write-out", "%{http_code}", "--config", input.path,
        ]
        // No forwarding custom headers to redirect targets.
        if redirects && headers.isEmpty { args += ["--location", "--max-redirs", "6", "--proto-redir", "=https"] }
        proc.arguments = args
        let result = try await ChildProcess(proc).runCapturing(timeout: 100, maxBytes: 128)
        try Task.checkCancellation()
        guard instance.child.task.isRunning, result.ok else { throw Problem(L10n.t("updateProxy.disconnected")) }
        guard String(decoding: result.stdout, as: UTF8.self) == "200",
            let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            (1...limit).contains(size)
        else { throw invalid }
        return try Data(contentsOf: output)
    }
}

extension ResourceFeed {
    // Use a file-only provider so the parser cannot fetch a replacement for invalid data.
    public func validate(_ data: Data, core: String) async throws -> Int {
        let home = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Engine.directory(home)
        defer { try? FileManager.default.removeItem(at: home) }
        try data.write(to: home.appendingPathComponent("ruleset"))
        let port = try Engine.freePort()
        let secret = UUID().uuidString
        let source = """
            external-controller: 127.0.0.1:\(port)
            secret: "\(secret)"
            log-level: silent
            rule-providers:
              probe: {type: file, behavior: \(behavior), format: \(format), path: ./ruleset}
            rules: ["RULE-SET,probe,REJECT","MATCH,REJECT"]
            """
        let instance = try await DisposableCore.launch(core: core, home: home, data: Data(source.utf8))
        defer { instance.child.stop() }
        let api = Controller(port: port, secret: secret)
        defer { api.invalidate() }
        guard let count = try await api.providers(.rules).first(where: { $0.name == "probe" })?.ruleCount, count > 0
        else { throw InvalidResourceResponse() }
        return count
    }
}

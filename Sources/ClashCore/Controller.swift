import ClashL10n
import Foundation
import os

public struct Proxy: Decodable, Sendable, Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let type: String
    public let all: [String]?
    public let now: String?
    public let udp: Bool?
    public let alive: Bool?
    public let hidden: Bool?
    public let history: [Sample]?
    public struct Sample: Decodable, Sendable, Equatable { public let delay: Int }
}

public struct Statistics: Decodable, Sendable {
    public let downloadTotal: Int64
    public let uploadTotal: Int64
    public let memory: Int64?
    public internal(set) var connections: [Connection]?
    public struct Connection: Decodable, Sendable, Identifiable {
        public let id: String
        public internal(set) var metadata: Metadata
        public let chains: [String]?
        public let rulePayload: String?
        public let start: String?
        public let rule: String?
        public let download: Int64
        public let upload: Int64
    }
    public struct Metadata: Decodable, Sendable {
        public let host: String?
        public let destinationIP: String?
        public let destinationPort: String?
        public let network: String?
        public internal(set) var processPath: String?
        public let sourceIP: String?
        public let sourcePort: String?
        public let type: String?
        public internal(set) var process: String?
    }
}

public enum LogLevel: String, CaseIterable, Sendable {
    case silent, error, warning, info, debug
    public var title: String {
        switch self {
        case .silent: L10n.t("logLevel.silent")
        case .error: L10n.t("logLevel.error")
        case .warning: L10n.t("logLevel.warning")
        case .info: L10n.t("logLevel.info")
        case .debug: L10n.t("logLevel.debug")
        }
    }
}

public enum Mode: String, CaseIterable, Sendable {
    case rule, global, direct
    public var title: String {
        switch self {
        case .rule: L10n.t("mode.rule")
        case .global: L10n.t("mode.global")
        case .direct: L10n.t("mode.direct")
        }
    }
}

public struct Controller: Sendable {
    private let base: URL
    private let secret: String
    private let session: OSAllocatedUnfairLock<URLSession?>

    public init(port: Int, secret: String) {
        base = URL(string: "http://127.0.0.1:\(port)")!
        self.secret = secret
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 8
        session = OSAllocatedUnfairLock(initialState: URLSession(configuration: config))
    }

    public func invalidate() {
        let previous = session.withLock { value in
            defer { value = nil }
            return value
        }
        previous?.invalidateAndCancel()
    }

    // An invalidated URLSession raises an Objective-C exception on task creation.
    // Serialize creation with shutdown across every copy of this controller.
    private func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let pending = OSAllocatedUnfairLock<URLSessionDataTask?>(initialState: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.withLock { value in
                    value?.dataTask(with: request) { data, response, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if let data, let response {
                            continuation.resume(returning: (data, response))
                        } else {
                            continuation.resume(throwing: URLError(.badServerResponse))
                        }
                    }
                }
                guard let task else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending.withLock { $0 = task }
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            pending.withLock { $0 }?.cancel()
        }
    }

    func request(_ path: String, _ method: String = "GET", body: [String: String]? = nil, timeout: TimeInterval = 8)
        async throws
        -> Data
    {
        guard let url = URL(string: path, relativeTo: base) else {
            throw Problem(L10n.t("error.controller.invalidURL"))
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.httpMethod = method
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await self.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            struct Failure: Decodable, Sendable { let message: String }
            throw APIError(
                status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                detail: (try? JSONDecoder().decode(Failure.self, from: data))?.message
                    ?? L10n.t("error.controller.requestFailed"))
        }
        return data
    }

    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    func segment(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: Self.rfc3986Unreserved) ?? ""
    }

    func validatedSegment(_ name: String) throws -> String {
        guard !name.isEmpty, name != ".", name != ".." else {
            throw Problem(L10n.t("error.controller.invalidTarget"))
        }
        return segment(name)
    }

    public func version() async throws -> String {
        struct Version: Decodable, Sendable { let version: String }
        return try JSONDecoder().decode(Version.self, from: await request("/version")).version
    }

    public func mode() async throws -> Mode {
        struct Config: Decodable, Sendable { let mode: String }
        let config = try JSONDecoder().decode(Config.self, from: await request("/configs"))
        return Mode(rawValue: config.mode.lowercased()) ?? .rule
    }

    public func changeMode(_ mode: Mode) async throws {
        _ = try await request("/configs", "PATCH", body: ["mode": mode.rawValue])
    }

    public func processMode() async throws -> String? {
        struct Config: Decodable {
            let mode: String?
            enum CodingKeys: String, CodingKey { case mode = "find-process-mode" }
        }
        return try JSONDecoder().decode(Config.self, from: await request("/configs")).mode
    }

    public func setAlwaysFindProcess(_ enabled: Bool) async throws {
        let mode = enabled ? "always" : "strict"
        let previous = try await processMode()
        guard previous != mode else { return }
        guard let previous, ["strict", "always"].contains(previous) else {
            throw Problem(L10n.t("settings.processLookup.failed"))
        }
        do {
            _ = try await request("/configs", "PATCH", body: ["find-process-mode": mode])
            guard try await processMode() == mode else { throw Problem(L10n.t("settings.processLookup.failed")) }
        } catch {
            _ = try? await request("/configs", "PATCH", body: ["find-process-mode": previous])
            throw error
        }
    }

    public func logLevel() async throws -> LogLevel {
        struct Config: Decodable, Sendable {
            let level: String?
            enum CodingKeys: String, CodingKey { case level = "log-level" }
        }
        let config = try JSONDecoder().decode(Config.self, from: await request("/configs"))
        return config.level.flatMap { LogLevel(rawValue: $0.lowercased()) } ?? .info
    }

    public func changeLogLevel(_ level: LogLevel) async throws {
        _ = try await request("/configs", "PATCH", body: ["log-level": level.rawValue])
    }

    public func proxies() async throws -> [String: Proxy] {
        struct Result: Decodable, Sendable { let proxies: [String: Proxy] }
        return try JSONDecoder().decode(Result.self, from: await request("/proxies")).proxies
    }

    public func select(group: String, name: String) async throws {
        _ = try await request("/proxies/\(try validatedSegment(group))", "PUT", body: ["name": name])
    }

    public func latency(_ name: String, test: ProbeTarget = .standard) async throws -> Int {
        struct Delay: Decodable { let delay: Int }
        let path =
            "/proxies/\(try validatedSegment(name))/delay?timeout=\(test.milliseconds)&url=\(segment(test.url.absoluteString))&expected=200-399"
        let data = try await request(path, timeout: Double(test.milliseconds) / 1000 + 2)
        let delay = try JSONDecoder().decode(Delay.self, from: data).delay
        guard delay > 0 else { throw ProbeFailure.unknown }
        return delay
    }

    public func rules() async throws -> [RouteRule] {
        struct Result: Decodable { let rules: [RouteRule] }
        return try JSONDecoder().decode(Result.self, from: await request("/rules")).rules
    }

    func replace(_ yaml: String) async throws {
        _ = try await request("/configs?force=true", "PUT", body: ["payload": yaml])
    }

    public func statistics() async throws -> Statistics {
        try JSONDecoder().decode(Statistics.self, from: await request("/connections"))
    }

    public func disconnect(_ id: String) async throws {
        _ = try await request("/connections/\(try validatedSegment(id))", "DELETE")
    }

    public func disconnectAll() async throws {
        _ = try await request("/connections", "DELETE")
    }
}

public struct RouteRule: Decodable, Identifiable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let type: String
    public let payload: String
    public let proxy: String
    public let extra: Counters?
    public struct Counters: Decodable, Sendable {
        public let hitCount: Int?
        public let missCount: Int?
        public let hitAt: String?
        public let disabled: Bool?
    }
}

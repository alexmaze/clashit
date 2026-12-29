import ClashL10n
import Foundation
import ProcessSupport

/// The test request must be found in this controller by *its own* source
/// port. Another app's request to the same host is not evidence.
public enum ExitProof {
    public enum Path: String, Sendable {
        case http = "HTTP", socks = "SOCKS5", system = "system", tun = "TUN"
        public var title: String {
            switch self {
            case .http: "HTTP"
            case .socks: "SOCKS5"
            case .system: L10n.t("exitPath.system")
            case .tun: "TUN"
            }
        }
    }
    public struct Sample: Sendable {
        public let node: String
        public let rule: String?
        let destinations: Set<String>
        public var checkedPeer: Bool { !destinations.isEmpty }
    }

    private final class Metrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var ports: (Int, Int)?
        var result: (Int, Int)? { lock.withLock { ports } }
        func urlSession(
            _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
        ) {
            guard let record = metrics.transactionMetrics.last, record.isProxyConnection,
                let local = record.localPort, let remote = record.remotePort
            else { return }
            lock.withLock { ports = (local, remote) }
        }
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static func request(_ path: Path, port: Int, target: ProbeTarget) async throws -> Int {
        guard target.url.scheme?.lowercased() == "https" else { throw Problem(L10n.t("error.exit.httpsRequired")) }
        let timeout = Double(target.milliseconds) / 1000
        if path == .system {
            let metrics = Metrics()
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = timeout
            config.urlCache = nil
            let session = URLSession(configuration: config, delegate: metrics, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let (_, response) = try await session.data(from: target.url)
            guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<400).contains(status),
                let (local, remote) = metrics.result, remote == port
            else { throw Problem(L10n.t("error.exit.systemProxyUnconfirmed")) }
            return local
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        let proxy =
            path == .tun
            ? ["--noproxy", "*"]
            : ["--noproxy", "", "--proxy", "\(path == .socks ? "socks5h" : "http")://127.0.0.1:\(port)"]
        task.arguments =
            ["-q"] + proxy + [
                "--max-time", String(timeout), "--proto", "=https", "--silent",
                "--output", "/dev/null", "--write-out", "%{http_code} %{local_port}", "--globoff", "--",
                target.url.absoluteString,
            ]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        guard try await ChildProcess(task).run(timeout: timeout + 2) else {
            throw Problem(L10n.t("error.exit.connectionIncomplete", path.title))
        }
        let parts = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: " ").compactMap { Int($0) }
        guard parts.count == 2, (200..<400).contains(parts[0]), parts[1] > 0 else {
            throw Problem(L10n.t("error.exit.badResponse", path.title))
        }
        return parts[1]
    }

    // A local fake-IP answer alone does not identify a failed dial. Observe
    // the actual child (not a system-wide socket list) during the same request.
    private static func peers(pid: Int32, port: Int, udp: Bool) async -> Set<String> {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments =
            udp
            ? ["-nP", "-a", "-p", String(pid), "-iUDP:\(port)", "-Fn"]
            : ["-nP", "-a", "-p", String(pid), "-iTCP:\(port)", "-sTCP:ESTABLISHED", "-Fn"]
        guard let result = try? await ChildProcess(task).runCapturing(timeout: 2), result.ok else { return [] }
        let data = String(decoding: result.stdout, as: UTF8.self)
        return Set(
            data.split(separator: "\n").compactMap { line -> String? in
                guard let arrow = line.range(of: "->"), line.hasSuffix(":\(port)") else { return nil }
                return String(line[arrow.upperBound...].dropLast(String(port).count + 1)).trimmingCharacters(
                    in: CharacterSet(charactersIn: "[]"))
            })
    }

    public static func verify(
        _ path: Path, item: Engine.Launch, target: ProbeTarget, mode: Mode,
        proxies: [String: Proxy], requireProxy: Bool
    ) async throws -> Sample {
        let prior = try await item.api.statistics()
        let seen = Set((prior.connections ?? []).map(\.id))
        let watcher = Task {
            var matches = [Int: Statistics.Connection]()
            var observations = [Int: Task<Set<String>, Never>]()
            var consecutiveErrors = 0
            while !Task.isCancelled {
                guard let snapshot = try? await item.api.statistics() else {
                    consecutiveErrors += 1
                    if consecutiveErrors >= 3 { break }
                    try? await Task.sleep(for: .milliseconds(15))
                    continue
                }
                consecutiveErrors = 0
                for c in snapshot.connections ?? [] where !seen.contains(c.id) {
                    guard let port = Int(c.metadata.sourcePort ?? ""), let chain = c.chains, !chain.isEmpty else {
                        continue
                    }
                    if path == .tun {
                        guard c.metadata.type?.lowercased() == "tun" else { continue }
                    } else {
                        guard c.metadata.host?.lowercased() == target.url.host?.lowercased() else { continue }
                    }
                    matches[port] = c
                    if observations[port] == nil, let node = chain.first,
                        let peer = item.audit.serverPeers[node]
                    {
                        let pid = item.process.processIdentifier
                        observations[port] = Task { await peers(pid: pid, port: peer.port, udp: peer.udp) }
                    }
                }
                try? await Task.sleep(for: .milliseconds(15))
            }
            return (matches, observations)
        }
        defer { watcher.cancel() }
        let local = try await request(path, port: item.port, target: target)
        watcher.cancel()
        var (matches, observations) = await watcher.value
        if matches[local] == nil, let snapshot = try? await item.api.statistics() {
            for c in snapshot.connections ?? [] where !seen.contains(c.id) {
                guard let port = Int(c.metadata.sourcePort ?? ""), port == local,
                    let chain = c.chains, !chain.isEmpty
                else { continue }
                if path == .tun {
                    guard c.metadata.type?.lowercased() == "tun" else { continue }
                } else {
                    guard c.metadata.host?.lowercased() == target.url.host?.lowercased() else { continue }
                }
                matches[port] = c
                if observations[port] == nil, let node = chain.first,
                    let peer = item.audit.serverPeers[node]
                {
                    let pid = item.process.processIdentifier
                    observations[port] = Task { await peers(pid: pid, port: peer.port, udp: peer.udp) }
                }
            }
        }
        guard let c = matches[local], let node = c.chains?.first else {
            throw Problem(L10n.t("error.exit.notCaptured", path.title))
        }
        if requireProxy {
            // /proxies omits provider members. Query the running kernel only
            // when the observed terminal node is not a top-level proxy.
            var terminal = proxies[node]
            if terminal == nil {
                let providers = try await item.api.providers(.proxies)
                let matches = providers.flatMap { $0.proxies ?? [] }.filter { $0.name == node }
                if matches.count == 1 { terminal = matches[0] }
            }
            let kind = terminal?.type.lowercased() ?? ""
            guard !kind.isEmpty, terminal?.all == nil,
                !["direct", "reject", "rejectdrop", "pass", "compatible"].contains(kind)
            else {
                throw Problem(L10n.t("error.exit.notViaProxy", path.title))
            }
        }
        if mode == .global {
            guard let selected = proxies["GLOBAL"]?.now, c.chains?.contains(selected) == true else {
                throw Problem(L10n.t("error.exit.globalMismatch"))
            }
        } else if mode == .rule && c.rule?.isEmpty != false {
            throw Problem(L10n.t("error.exit.ruleUnconfirmed"))
        }
        let destinations = await observations[local]?.value ?? []
        if let peer = item.audit.serverPeers[node], destinations.isEmpty {
            let transport = peer.udp ? "UDP" : "TCP"
            throw Problem(L10n.t("error.exit.fakeIPNoDial", transport))
        }
        if let expected = item.audit.mappedPeers[node], expected.isDisjoint(with:destinations) {
            throw Problem(L10n.t("listener.error.peerMismatch"))
        }
        return Sample(node: node, rule: c.rule, destinations: destinations)
    }
}

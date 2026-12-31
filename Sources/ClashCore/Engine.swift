import ClashL10n
import Darwin
import Foundation
import ProcessSupport

private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    func append(_ data: Data) -> [String] {
        lock.withLock {
            buffer.append(data)
            var lines = [String]()
            while let newline = buffer.firstIndex(of: 0x0A) {
                let slice = buffer[..<newline]
                lines.append(String(decoding: slice, as: UTF8.self))
                buffer.removeSubrange(...newline)
            }
            if buffer.count > 65_536 {
                lines.append(String(decoding: buffer, as: UTF8.self))
                buffer.removeAll(keepingCapacity: true)
            }
            return lines
        }
    }
    func flush() -> String? {
        lock.withLock {
            guard !buffer.isEmpty else { return nil }
            let text = String(decoding: buffer, as: UTF8.self)
            buffer.removeAll()
            return text
        }
    }
}

private final class TunnelHealth: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    var ready: Bool {
        lock.withLock { buffer.contains("[TUN] Tun adapter listening at:") && buffer.contains("fd=3") }
    }
    func append(_ text: String) {
        lock.withLock {
            if !(buffer.contains("[TUN] Tun adapter listening at:") && buffer.contains("fd=3")) {
                buffer = String((buffer + text).suffix(32768))
            }
        }
    }
}

public enum Engine {
    public static var defaultPath: String {
        ["/opt/homebrew/bin/mihomo", "/usr/local/bin/mihomo", "/opt/local/bin/mihomo"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) ?? "/opt/homebrew/bin/mihomo"
    }

    public static func directory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    // Only our versioned private workspace and exact runtime filenames qualify.
    // Never follow provider symlinks or sweep an arbitrary imported directory.
    public static func removeAbandonedRuntimeFiles(in directory: URL, known: Set<UUID>) {
        let fm = FileManager.default
        for revision in known {
            let home = directory.appendingPathComponent("revisions").appendingPathComponent(revision.uuidString)
            guard
                home.resolvingSymlinksInPath().path
                    == directory.resolvingSymlinksInPath().appendingPathComponent("revisions")
                    .appendingPathComponent(revision.uuidString).path,
                let files = try? fm.contentsOfDirectory(
                    at: home, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            else { continue }
            for file in files where file.lastPathComponent.hasPrefix("runtime-") && file.pathExtension == "yaml" {
                let suffix = String(file.deletingPathExtension().lastPathComponent.dropFirst(8))
                guard UUID(uuidString: suffix) != nil,
                    let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                    values.isRegularFile == true, values.isSymbolicLink == false
                else { continue }
                try? fm.removeItem(at: file)
            }
        }
    }

    private struct CorePIDRecord: Codable {
        let pid: Int32
        let startedSec: Int
        let startedUsec: Int32
        let path: String
    }

    private static func processStartTime(_ pid: Int32) -> (Int, Int32)? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size else { return nil }
        let start = info.kp_proc.p_starttime
        return (start.tv_sec, start.tv_usec)
    }

    private static func processPath(_ pid: Int32) -> String? {
        var bytes = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &bytes, UInt32(bytes.count))
        guard length > 0 else { return nil }
        return String(decoding: bytes.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func pidFile(in directory: URL) -> URL {
        directory.appendingPathComponent("core.pid")
    }

    /// Terminate an orphaned Mihomo process left behind if Clashit crashed or was SIGKILLed.
    /// Verifies both exact executable path and kernel process start timestamp to prevent PID-reuse kills.
    public static func cleanupOrphanedCore(in directory: URL) {
        let url = pidFile(in: directory)
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url),
            let record = try? JSONDecoder().decode(CorePIDRecord.self, from: data),
            record.pid > 1,
            let started = processStartTime(record.pid),
            started.0 == record.startedSec, started.1 == record.startedUsec,
            let actualPath = processPath(record.pid),
            URL(fileURLWithPath: actualPath).resolvingSymlinksInPath().path
                == URL(fileURLWithPath: record.path).resolvingSymlinksInPath().path
        else { return }
        _ = kill(record.pid, SIGTERM)
        for _ in 0..<20 {
            if kill(record.pid, 0) != 0 { return }
            usleep(100_000)
        }
        _ = kill(record.pid, SIGKILL)
    }

    public static func freePort(_ port: Int = 0) throws -> Int {
        guard (0...65535).contains(port) else { throw Problem(L10n.t("error.engine.portOutOfRange")) }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd != -1 else { throw Problem(L10n.t("error.engine.socketFailed")) }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(addr.sin_len)
        let ok = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        guard ok else { throw Problem(L10n.t("error.engine.portInUse", port)) }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    public struct Launch: Sendable {
        let origin: UUID
        public let revision: UUID?
        let port: Int
        let controller: Int
        let secret: String
        let tunnel: Bool
        let directory: URL
        let executablePath: String
        fileprivate let health: TunnelHealth
        public let audit: ConfigurationAudit
        public func reload(_ profile: Profile) async throws {
            // A live settings change may have superseded the launch-time preference.
            let alwaysFindProcess =
                audit.profileProcessMode == nil ? try await api.processMode() == "always" : false
            let result = try Configuration.compile(
                profile, port: port, controller: controller, secret: secret, tunnel: tunnel,
                alwaysFindProcess: alwaysFindProcess)
            try result.audit.requireReady()
            guard profile.id == origin, profile.revision == revision,
                result.audit.listener == audit.listener, result.audit.resolvers == audit.resolvers,
                result.audit.profileProcessMode == audit.profileProcessMode,
                !audit.dynamicResources, !result.audit.dynamicResources
            else {
                throw Problem(L10n.t("error.engine.reloadRestartRequired"))
            }
            try await api.replace(result.yaml)
            try await checkListener()
        }

        public func checkListener() async throws {
            guard process.isRunning else { throw Problem(L10n.t("error.engine.processExited")) }
            if let dns = audit.listener {
                try await dns.verifyOwner(process.processIdentifier)
            }
        }

        public func checkReadiness() async throws -> String {
            let version = try await api.version()
            guard Loopback.acceptsSOCKS(port: port), !tunnel || health.ready else {
                throw Problem(L10n.t("error.engine.notReady"))
            }
            try await checkListener()
            return version
        }

        // Mihomo accepts controller requests and SOCKS greetings during OnInnerLoading.
        // -post-up runs after OnRunning even if a provider failed, so check its data too.
        private func installReadySignal() async throws -> URL? {
            guard audit.dynamicResources else { return nil }
            let help = Process()
            help.executableURL = URL(fileURLWithPath: executablePath)
            help.arguments = ["-h"]
            help.standardInput = FileHandle.nullDevice
            let output = try await ChildProcess(help).runCapturing(timeout: 2, maxBytes: 16384)
            guard String(decoding: output.stdout + output.stderr, as: UTF8.self).contains("-post-up ") else {
                return nil
            }
            // Executed by a shell in the private working directory. Only use a generated
            // basename here, never profile text or the path to the working directory.
            let name = ".clashit-ready-\(UUID().uuidString)"
            process.arguments = (process.arguments ?? []) + ["-post-up", "/usr/bin/touch \(name)"]
            return file.deletingLastPathComponent().appendingPathComponent(name)
        }

        private func hasMissingProviders(_ kind: Provider.Kind, names: Set<String>) async throws -> Bool {
            guard !names.isEmpty else { return false }
            let providers: [Provider]
            do {
                providers = try await api.providers(kind)
            } catch {
                try Task.checkCancellation()
                throw Problem(L10n.t("error.engine.providerStatusFailed"))
            }
            let loaded = providers.filter { provider in
                switch kind {
                case .proxies: return provider.proxies?.isEmpty == false
                case .rules:
                    // A deliberately empty rule list can still have a successful update.
                    return (provider.ruleCount ?? 0) > 0
                        || provider.updatedAt.map { !$0.isEmpty && !$0.hasPrefix("0001-") } == true
                }
            }
            return !names.isSubset(of: loaded.map(\.name))
        }

        private func waitForProviders(signal: URL?, timeout: Duration) async throws {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                guard process.isRunning else { throw Problem(L10n.t("error.engine.earlyExit")) }
                if signal.map({ FileManager.default.fileExists(atPath: $0.path) }) ?? true {
                    // Older external kernels lack -post-up. Poll their provider state instead.
                    let missingProxies = try await hasMissingProviders(.proxies, names: audit.remoteProxies)
                    let missingRules = try await hasMissingProviders(.rules, names: audit.remoteRules)
                    if !missingProxies && !missingRules { return }
                    if signal != nil {
                        let key =
                            missingProxies
                            ? "error.engine.proxyProvidersFailed" : "error.engine.ruleProvidersFailed"
                        throw Problem(L10n.t(key))
                    }
                }
                try await Task.sleep(for: .milliseconds(signal == nil ? 300 : 100))
            }
            throw Problem(L10n.t("error.engine.providerTimeout"))
        }

        public func start() async throws -> String {
            // Mihomo initializes proxy and rule providers in two successive phases.
            try await start(providerTimeout: .seconds(45))
        }

        func start(providerTimeout: Duration) async throws -> String {
            defer { try? FileManager.default.removeItem(at: file) }
            let signal = try await installReadySignal()
            defer { if let signal { try? FileManager.default.removeItem(at: signal) } }
            try Task.checkCancellation()
            try audit.listener?.checkVacant()
            try child.launch()
            let pid = process.processIdentifier
            if let started = Engine.processStartTime(pid) {
                let record = CorePIDRecord(
                    pid: pid, startedSec: started.0, startedUsec: started.1, path: executablePath)
                if let data = try? JSONEncoder().encode(record) {
                    let url = Engine.pidFile(in: directory)
                    _ = FileManager.default.createFile(
                        atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
                }
            }
            do {
                for _ in 0..<150 {
                    try Task.checkCancellation()
                    guard process.isRunning else { throw Problem(L10n.t("error.engine.earlyExit")) }
                    if let version = try? await api.version(), Loopback.acceptsSOCKS(port: port),
                        !tunnel || health.ready
                    {
                        if audit.dynamicResources {
                            try? FileManager.default.removeItem(at: file)
                            try await waitForProviders(signal: signal, timeout: providerTimeout)
                        }
                        try await checkListener()
                        return version
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                throw Problem(L10n.t("error.engine.startupTimeout"))
            } catch {
                stop()
                throw error
            }
        }

        public let api: Controller
        fileprivate let child: ChildProcess
        public var process: Process { child.task }
        public let file: URL

        public func stop() {
            child.stop()
            api.invalidate()
            try? FileManager.default.removeItem(at: file)
            let url = Engine.pidFile(in: directory)
            if let data = try? Data(contentsOf: url),
                let record = try? JSONDecoder().decode(CorePIDRecord.self, from: data),
                record.pid == process.processIdentifier
            {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    static func validate(_ check: Process, timeout: TimeInterval = 30) async throws {
        let result = try await ChildProcess(check).runCapturing(timeout: timeout)
        try Task.checkCancellation()
        guard !result.ok else { return }
        // Only report fixed, localized categories. Neither logs nor profile history may contain parser text.
        let output = String(decoding: result.stdout + result.stderr, as: UTF8.self).lowercased()
        let databases = ["mmdb", "geoip.dat", "geosite.dat", "asn.mmdb"]
        if result.timedOut {
            let downloading = databases.contains { name in
                output.contains("can't find \(name), start download")
                    || output.contains("\(name) invalid, remove and download")
            }
            throw Problem(L10n.t(downloading ? "error.engine.geoTimeout" : "error.engine.validationTimeout"))
        }
        if databases.contains(where: { output.contains("can't download \($0)") }) {
            throw Problem(L10n.t("error.engine.geoDownloadFailed"))
        }
        throw Problem(L10n.t("error.engine.validationFailed"))
    }

    public static func prepare(
        profile: Profile, path: String, directory: URL, port: Int,
        tunnelHandle: FileHandle? = nil, alwaysFindProcess: Bool = false,
        log: @escaping @Sendable (String) -> Void
    ) async throws -> Launch {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw Problem(L10n.t("error.engine.binaryNotFound"))
        }
        var control = try freePort()
        while control == port { control = try freePort() }
        let secret = UUID().uuidString
        let result = try Configuration.compile(
            profile, port: port, controller: control, secret: secret, tunnel: tunnelHandle != nil,
            alwaysFindProcess: alwaysFindProcess)
        try result.audit.requireReady()
        let yaml = result.yaml
        let home =
            profile.revision.map {
                directory.appendingPathComponent("revisions").appendingPathComponent(
                    $0.uuidString, isDirectory: true)
            }
            ?? directory.appendingPathComponent(profile.id.uuidString, isDirectory: true)
        try self.directory(home)
        guard
            home.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(
                directory.resolvingSymlinksInPath().standardizedFileURL.path + "/")
        else {
            throw Problem(L10n.t("error.engine.directoryRedirected"))
        }
        if let template = profile.template {
            for key in template.feeds where !template.disabled.contains(key) {
                try template.packs[key]?.install(in: home)
            }
        }
        let file = home.appendingPathComponent("runtime-\(UUID().uuidString).yaml")
        guard
            FileManager.default.createFile(
                atPath: file.path, contents: Data(yaml.utf8),
                attributes: [.posixPermissions: 0o600])
        else {
            throw Problem(L10n.t("error.engine.tempConfigFailed"))
        }
        let health = TunnelHealth()
        let monitoringTunnel = tunnelHandle != nil
        func makeProcess(_ args: [String]) -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["-d", home.path, "-f", file.path] + args
            process.currentDirectoryURL = home
            process.standardInput = FileHandle.nullDevice
            // The child remains unprivileged. Preserve the owner's utun socket on fd 3.
            if args.isEmpty, let tunnelHandle {
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.standardInput = tunnelHandle
                process.arguments =
                    ["-c", #"exec 3<&0 </dev/null; exec "$@""#, "Clashit", path] + (process.arguments ?? [])
            }
            // Validation uses bounded capture. Never forward parser output, which can contain credentials.
            if !args.isEmpty { return process }
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            let lines = LineBuffer()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    if let tail = lines.flush() {
                        if monitoringTunnel { health.append(tail) }
                        log(tail.replacingOccurrences(of: secret, with: "***"))
                    }
                    return
                }
                let ready = lines.append(data)
                guard !ready.isEmpty else { return }
                let joined = ready.joined(separator: "\n")
                if monitoringTunnel { health.append(joined + "\n") }
                log(joined.replacingOccurrences(of: secret, with: "***"))
            }
            return process
        }
        let check = makeProcess(["-t"])
        do {
            try await validate(check)
            return Launch(
                origin: profile.id, revision: profile.revision, port: port, controller: control, secret: secret,
                tunnel: tunnelHandle != nil, directory: directory, executablePath: path, health: health,
                audit: result.audit,
                api: Controller(port: control, secret: secret),
                child: ChildProcess(makeProcess([])), file: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }
}

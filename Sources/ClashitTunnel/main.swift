import Foundation
import OSLog
import ProcessSupport
import SystemConfiguration
import TunDevice
import TunnelKit

// No executable paths, YAML, commands or controller credentials cross the XPC boundary.
final class TunnelSession: NSObject, TunnelProtocol, @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.clashit.macos.tunnel.session")
    private var descriptor: FileHandle?
    private var name = ""
    private var closed = false
    private var installed = [NetworkPrefix]()

    func prepare(reply: @escaping @Sendable (FileHandle?, String?) -> Void) {
        queue.async { [self] in
            guard !closed, descriptor == nil else {
                reply(nil, TunnelWireError.stateChanged.encoded)
                return
            }
            var buffer = [CChar](repeating: 0, count: Int(IFNAMSIZ))
            let fd = clashit_utun_open(&buffer, UInt32(buffer.count))
            guard fd >= 0 else {
                reply(nil, TunnelWireError.utunDenied.encoded)
                return
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            descriptor = handle
            name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            do {
                guard name.hasPrefix("utun"), Int(name.dropFirst(4)) != nil else {
                    throw TunnelError(.invalidInterface)
                }
                try run(
                    "/sbin/ifconfig",
                    [name, "inet", "198.18.0.1", "198.18.0.2", "netmask", "255.255.255.252", "mtu", "1500", "up"])
                try run("/sbin/ifconfig", [name, "inet6", "fdfe:dcba:9876::1", "prefixlen", "126", "alias"])
                reply(handle, nil)
            } catch {
                cleanup()
                reply(nil, (error as? TunnelError)?.wire?.encoded ?? error.localizedDescription)
            }
        }
    }
    private func run(_ path: String, _ args: [String], detail: String? = nil) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        proc.standardInput = FileHandle.nullDevice
        let result = try ChildProcess(proc).runBlockingCapturing(timeout: 5, maxBytes: 4096)
        guard result.ok else {
            let err = String(decoding: result.stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = [detail, err.isEmpty ? nil : String(err.prefix(160))].compactMap { $0 }.joined(separator: " · ")
            throw TunnelError(.configureFailed(interface: name, detail: suffix.isEmpty ? nil : suffix))
        }
    }
    private func route(_ action: String, _ prefix: NetworkPrefix) throws {
        try run(
            "/sbin/route",
            ["-n", action, prefix.ipv6 ? "-inet6" : "-inet", "-net", prefix.cidr, "-interface", name],
            detail: "\(action) \(prefix.cidr)")
    }
    func activate(exclusions: [String], reply: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            guard descriptor != nil, !closed, installed.isEmpty else {
                reply(TunnelWireError.notReady.encoded)
                return
            }
            do {
                for prefix in try NetworkPrefix.routes(excluding: exclusions) {
                    try route("add", prefix)
                    installed.append(prefix)
                }
                reply(nil)
            } catch {
                cleanup()
                reply((error as? TunnelError)?.wire?.encoded ?? error.localizedDescription)
            }
        }
    }
    private func cleanup() {
        closed = true
        for entry in installed.reversed() { try? route("delete", entry) }
        installed = []
        try? descriptor?.close()
        descriptor = nil
    }
    func releaseRoutes(reply: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            cleanup()
            reply()
        }
    }
    func shutdownSync() {
        queue.sync {
            cleanup()
        }
    }
}

final class Listener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var occupied = false
    private var activeSession: TunnelSession?
    private var idleExit: DispatchWorkItem?
    private let lifecycleQueue = DispatchQueue(label: "app.clashit.macos.tunnel.lifecycle")

    private func scheduleIdleExit() {
        lifecycleQueue.async { [self] in
            idleExit?.cancel()
            let work = DispatchWorkItem { [self] in
                let shouldExit = lock.withLock { !occupied }
                if shouldExit {
                    exit(EXIT_SUCCESS)
                }
            }
            idleExit = work
            lifecycleQueue.asyncAfter(deadline: .now() + 3, execute: work)
        }
    }

    private func cancelIdleExit() {
        lifecycleQueue.async { [self] in
            idleExit?.cancel()
            idleExit = nil
        }
    }

    func terminateActiveSession() {
        let session = lock.withLock { activeSession }
        session?.shutdownSync()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        var console: uid_t = 0
        guard SCDynamicStoreCopyConsoleUser(nil, &console, nil) != nil, console != 0,
            console == connection.effectiveUserIdentifier
        else { return false }
        let session = TunnelSession()
        guard
            lock.withLock({
                if occupied { return false }
                occupied = true
                activeSession = session
                return true
            })
        else { return false }
        cancelIdleExit()
        connection.exportedInterface = NSXPCInterface(with: TunnelProtocol.self)
        connection.exportedObject = session
        connection.invalidationHandler = { [self] in
            session.releaseRoutes { [self] in
                lock.withLock {
                    if activeSession === session { activeSession = nil }
                    occupied = false
                }
                scheduleIdleExit()
            }
        }
        connection.resume()
        return true
    }
}
let delegate = Listener()
let listener = NSXPCListener(machServiceName: TunnelService.name)
do {
    listener.setConnectionCodeSigningRequirement(try TunnelService.requirement(forPeer: "Clashit"))
} catch {
    Logger(subsystem: TunnelService.name, category: "startup").error(
        "Failed to verify main app: \(error.localizedDescription, privacy: .public)")
    exit(EXIT_FAILURE)
}
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let signalSources = [SIGTERM, SIGINT].map { sig -> DispatchSourceSignal in
    let source = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue.global(qos: .userInitiated))
    source.setEventHandler {
        delegate.terminateActiveSession()
        exit(EXIT_SUCCESS)
    }
    source.resume()
    return source
}
_ = signalSources
listener.delegate = delegate
listener.resume()
dispatchMain()

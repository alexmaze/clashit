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
                reply(nil, "服务状态已变化。")
                return
            }
            var buffer = [CChar](repeating: 0, count: Int(IFNAMSIZ))
            let fd = clashit_utun_open(&buffer, UInt32(buffer.count))
            guard fd >= 0 else {
                reply(nil, "macOS 未允许创建 utun 接口。")
                return
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            descriptor = handle
            name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            do {
                guard name.hasPrefix("utun"), Int(name.dropFirst(4)) != nil else { throw TunnelError("虚拟接口名称无效。") }
                try run(
                    "/sbin/ifconfig",
                    [name, "inet", "198.18.0.1", "198.18.0.2", "netmask", "255.255.255.252", "mtu", "1500", "up"])
                try run("/sbin/ifconfig", [name, "inet6", "fdfe:dcba:9876::1", "prefixlen", "126", "alias"])
                reply(handle, nil)
            } catch {
                cleanup()
                reply(nil, error.localizedDescription)
            }
        }
    }
    private func run(_ path: String, _ args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        guard try ChildProcess(proc).runBlocking(timeout: 5) else {
            throw TunnelError("无法配置 \(name)，请检查其他 VPN 的路由占用。")
        }
    }
    private func route(_ action: String, _ prefix: NetworkPrefix) throws {
        try run(
            "/sbin/route",
            ["-n", action, prefix.ipv6 ? "-inet6" : "-inet", "-net", prefix.cidr, "-interface", name])
    }
    func activate(exclusions: [String], reply: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            guard descriptor != nil, !closed, installed.isEmpty else {
                reply("TUN 未就绪。")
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
                reply(error.localizedDescription)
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
}

final class Listener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var occupied = false
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        var console: uid_t = 0
        guard SCDynamicStoreCopyConsoleUser(nil, &console, nil) != nil, console != 0,
            console == connection.effectiveUserIdentifier
        else { return false }
        guard
            lock.withLock({
                if occupied { return false }
                occupied = true
                return true
            })
        else { return false }
        let session = TunnelSession()
        connection.exportedInterface = NSXPCInterface(with: TunnelProtocol.self)
        connection.exportedObject = session
        connection.invalidationHandler = { [self] in
            session.releaseRoutes { [self] in lock.withLock { occupied = false } }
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
        "无法验证主程序：\(error.localizedDescription, privacy: .public)")
    exit(EXIT_FAILURE)
}
listener.delegate = delegate
listener.resume()
dispatchMain()

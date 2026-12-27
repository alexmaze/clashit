import ClashL10n
import Darwin
import Foundation

/// A bounded HTTP CONNECT exercise. Both endpoints are bound to this Mac.
public enum Loopback {
    public struct Report: Sendable {
        public let elapsedMS: Double
        public let bytes: Int
        public let date = Date()
    }

    static func acceptsSOCKS(port: Int) -> Bool {
        do {
            let client = try Endpoint()
            try client.connect(port: port)
            try client.send([0x05, 0x01, 0x00])
            return try client.receive(2) == [0x05, 0x00]
        } catch { return false }
    }

    /// When Mihomo has no process name, identify only the socket pair opened by our own probe.
    public struct Flow: Sendable {
        let source: Int
        let target: Int

        public func attribute(_ snapshot: inout Statistics, executable: String) {
            guard
                let index = snapshot.connections?.firstIndex(where: { connection in
                    let m = connection.metadata
                    return m.sourceIP == "127.0.0.1" && m.sourcePort == String(source)
                        && connection.host == "127.0.0.1" && m.destinationPort == String(target)
                        && (m.process ?? "").isEmpty && (m.processPath ?? "").isEmpty
                })
            else { return }
            snapshot.connections?[index].metadata.process = URL(fileURLWithPath: executable).lastPathComponent
            snapshot.connections?[index].metadata.processPath = executable
        }
    }

    public static func run(
        port: Int, rounds: Int = 48,
        onConnect: @Sendable (Flow) async -> Void = { _ in }
    ) async throws -> Report {
        let listener = try Endpoint()
        let client = try Endpoint()
        let target = try listener.listen()
        let start = ContinuousClock.now
        let source = try client.connect(port: port)
        let host = "127.0.0.1:\(target)"
        try client.send(Array("CONNECT \(host) HTTP/1.1\r\nHost: \(host)\r\n\r\n".utf8))
        var response = [UInt8]()
        while response.count < 2048 && !response.suffix(4).elementsEqual([13, 10, 13, 10]) {
            response += try client.receive(1)
        }
        guard String(decoding: response, as: UTF8.self).hasPrefix("HTTP/1.1 200") else {
            throw Problem(L10n.t("error.loopback.connectRejected"))
        }
        let server = try listener.accept()
        let duration = start.duration(to: .now).components
        await onConnect(Flow(source: source, target: target))
        var count = 0
        for i in 0..<rounds {
            try Task.checkCancellation()
            let sequence = [2048, 8192, 16384, 4096, 32768, 12288]
            let up = [UInt8](repeating: UInt8(truncatingIfNeeded: i), count: sequence[(i / 4) % 6])
            let down = [UInt8](repeating: 0x34, count: sequence[((i / 4) + 2) % 6])
            try client.send(up)
            guard try server.receive(up.count) == up else { throw Problem(L10n.t("error.loopback.uploadMismatch")) }
            try server.send(down)
            guard try client.receive(down.count) == down else {
                throw Problem(L10n.t("error.loopback.downloadMismatch"))
            }
            count += up.count + down.count
            if rounds > 1 { try await Task.sleep(for: .milliseconds(135)) }
        }
        return Report(
            elapsedMS: Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15, bytes: count)
    }

    private final class Endpoint {
        let fd: Int32
        init(_ descriptor: Int32 = socket(AF_INET, SOCK_STREAM, 0)) throws {
            guard descriptor >= 0 else { throw Problem(L10n.t("error.loopback.socketFailed")) }
            fd = descriptor
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
                setsockopt(fd, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout<timeval>.size))
            }
        }
        deinit { close(fd) }
        func address(_ port: Int, _ action: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int {
            guard let p = UInt16(exactly: port) else { throw Problem(L10n.t("error.loopback.invalidPort")) }
            var value = sockaddr_in()
            value.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            value.sin_family = sa_family_t(AF_INET)
            value.sin_port = p.bigEndian
            value.sin_addr.s_addr = inet_addr("127.0.0.1")
            var size = socklen_t(value.sin_len)
            let ok = withUnsafeMutablePointer(to: &value) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    action($0, size) == 0 && getsockname(fd, $0, &size) == 0
                }
            }
            guard ok else { throw Problem(L10n.t("error.loopback.connectFailed")) }
            return Int(UInt16(bigEndian: value.sin_port))
        }
        func listen() throws -> Int {
            let port = try address(0) { bind(fd, $0, $1) }
            guard Darwin.listen(fd, 1) == 0 else { throw Problem(L10n.t("error.loopback.listenFailed")) }
            return port
        }
        @discardableResult func connect(port: Int) throws -> Int {
            try address(port) { Darwin.connect(fd, $0, $1) }
        }
        func accept() throws -> Endpoint {
            var pending = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pending, 1, 3000) == 1 else { throw Problem(L10n.t("error.loopback.timeout")) }
            return try Endpoint(Darwin.accept(fd, nil, nil))
        }
        func send(_ bytes: [UInt8]) throws {
            try bytes.withUnsafeBytes { raw in
                var cursor = 0
                while cursor < bytes.count {
                    let n = Darwin.send(fd, raw.baseAddress! + cursor, bytes.count - cursor, 0)
                    guard n > 0 else { throw Problem(L10n.t("error.loopback.writeFailed")) }
                    cursor += n
                }
            }
        }
        func receive(_ size: Int) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: size)
            guard recv(fd, &bytes, size, MSG_WAITALL) == size else { throw Problem(L10n.t("error.loopback.readFailed")) }
            return bytes
        }
    }
}

import Darwin
import Foundation
import Security

@objc(ClashitTunnelProtocol) public protocol TunnelProtocol {
    func prepare(reply: @escaping @Sendable (FileHandle?, String?) -> Void)
    func activate(exclusions: [String], reply: @escaping @Sendable (String?) -> Void)
    func releaseRoutes(reply: @escaping @Sendable () -> Void)
}

public enum TunnelService {
    public static let name = "app.clashit.macos.tunnel"
    public static let plist = name + ".plist"
    // launchd can leave argv[0] bundle-relative for BundleProgram jobs.
    // Resolve the executable the kernel actually started, never a path relative to /.
    static func executableURL() throws -> URL {
        var bytes = [CChar](repeating: 0, count: 4096)
        let capacity = UInt32(bytes.count)
        guard proc_pidpath(getpid(), &bytes, capacity) > 0, bytes.first == 47 else {
            throw TunnelError("无法定位 Clashit 的运行目录。")
        }
        return URL(fileURLWithFileSystemRepresentation: bytes, isDirectory: false, relativeTo: nil)
            .resolvingSymlinksInPath()
    }

    public static func requirement(forPeer peer: String) throws -> String {
        let executable = try executableURL()
        let url = executable.deletingLastPathComponent().appendingPathComponent(peer)
        guard FileManager.default.isExecutableFile(atPath: url.path),
            url.resolvingSymlinksInPath() == url
        else {
            throw TunnelError("应用内缺少可验证的组件 \(peer)。请检查安装位置。")
        }
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess,
            let details = info as? [String: Any], let hash = details[kSecCodeInfoUnique as String] as? Data,
            !hash.isEmpty
        else { throw TunnelError("无法验证随应用提供的组件签名，请使用完整的 Clashit.app。") }
        return "cdhash H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\""
    }
}

public struct TunnelError: LocalizedError {
    let text: String
    public init(_ message: String) { text = message }
    public var errorDescription: String? { text }
}

public struct NetworkPrefix: Sendable, Hashable {
    private var bytes: [UInt8]
    private var length: Int
    public var ipv6: Bool { bytes.count == 16 }
    public var cidr: String {
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        _ = bytes.withUnsafeBytes {
            inet_ntop(ipv6 ? AF_INET6 : AF_INET, $0.baseAddress, &text, socklen_t(INET6_ADDRSTRLEN))
        }
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) + "/"
            + String(length)
    }
    public init(_ raw: String) throws {
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        let family = raw.contains(":") ? AF_INET6 : AF_INET
        var address = [UInt8](repeating: 0, count: family == AF_INET6 ? 16 : 4)
        guard parts.count == 2, raw.utf8.count < 64, !raw.utf8.contains(0), let size = Int(parts[1]),
            (0...address.count * 8).contains(size),
            inet_pton(family, String(parts[0]), &address) == 1
        else { throw TunnelError("请使用 CIDR 网段，如 203.0.113.0/24。") }
        for bit in size..<(address.count * 8) { address[bit / 8] &= ~(128 >> (bit % 8)) }
        bytes = address
        length = size
    }
    public func contains(_ other: NetworkPrefix) -> Bool {
        guard ipv6 == other.ipv6, length <= other.length else { return false }
        for i in 0..<length where (bytes[i / 8] ^ other.bytes[i / 8]) & (128 >> (i % 8)) != 0 { return false }
        return true
    }
    private func subtract(_ hole: NetworkPrefix) -> [NetworkPrefix] {
        if hole.contains(self) { return [] }
        guard contains(hole) else { return [self] }
        var left = self
        left.length += 1
        var right = left
        right.bytes[length / 8] |= 128 >> (length % 8)
        return left.subtract(hole) + right.subtract(hole)
    }
    // Never replace the default route. Only install more specific public prefixes.
    public static func routes(excluding custom: [String]) throws -> [NetworkPrefix] {
        guard custom.count <= 32 else { throw TunnelError("最多设置 32 个排除网段。") }
        let reserved = [
            "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
            "192.168.0.0/16", "224.0.0.0/3",
        ]
        var routes = try ["0.0.0.0/0", "2000::/3"].map(Self.init)
        for text in reserved + custom {
            let hole = try Self(text)
            routes = routes.flatMap { $0.subtract(hole) }
            guard routes.count <= 512 else { throw TunnelError("排除网段过于分散，请减少网段数。") }
        }
        guard !routes.isEmpty else { throw TunnelError("排除项覆盖了所有互联网地址。") }
        return routes
    }
}

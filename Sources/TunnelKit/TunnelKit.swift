import ClashL10n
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
            throw TunnelError(L10n.t("error.tunnel.noExecutableDir"))
        }
        return URL(fileURLWithFileSystemRepresentation: bytes, isDirectory: false, relativeTo: nil)
            .resolvingSymlinksInPath()
    }

    private static func configuredTeamID(relativeTo executable: URL) -> String? {
        let infoURL = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let team = (plist["ClashitTeamIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !team.isEmpty,
            team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil
        else { return nil }
        return team
    }

    public static func requirement(forPeer peer: String) throws -> String {
        let executable = try executableURL()
        let url = executable.deletingLastPathComponent().appendingPathComponent(peer)
        guard FileManager.default.isExecutableFile(atPath: url.path),
            url.resolvingSymlinksInPath() == url
        else {
            throw TunnelError(L10n.t("error.tunnel.missingPeer", peer))
        }
        let teamID = configuredTeamID(relativeTo: executable)
        let bundleIdentifier = peer == "ClashitTunnel" ? name : "app.clashit.macos"
        var anchorReq: SecRequirement?
        if let teamID {
            let anchorText =
                "identifier \"\(bundleIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
            guard SecRequirementCreateWithString(anchorText as CFString, [], &anchorReq) == errSecSuccess else {
                throw TunnelError(L10n.t("error.tunnel.requirementFailed"))
            }
        }
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecStaticCodeCheckValidity(code, [], anchorReq) == errSecSuccess,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess,
            let details = info as? [String: Any], let hash = details[kSecCodeInfoUnique as String] as? Data,
            !hash.isEmpty
        else { throw TunnelError(L10n.t("error.tunnel.invalidSignature")) }
        let cdhash = "cdhash H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\""
        if let teamID {
            return
                "identifier \"\(bundleIdentifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\" and \(cdhash)"
        }
        return cdhash
    }
}

/// Structured wire error returned across XPC by the root ClashitTunnel daemon so the
/// user-session app can render errors in the user's active in-app language.
public enum TunnelWireError: Sendable, Equatable {
    case stateChanged
    case utunDenied
    case invalidInterface
    case configureFailed(interface: String, detail: String?)
    case notReady
    case invalidCIDR
    case allInternetExcluded
    case tooManyExclusions
    case fragmentedExclusions

    private static let prefix = "clashit.tunnel.err:"

    public var encoded: String {
        switch self {
        case .stateChanged: Self.prefix + "stateChanged"
        case .utunDenied: Self.prefix + "utunDenied"
        case .invalidInterface: Self.prefix + "invalidInterface"
        case .configureFailed(let iface, let detail):
            if let detail, !detail.isEmpty {
                Self.prefix + "configureFailed|\(iface)|\(detail)"
            } else {
                Self.prefix + "configureFailed|\(iface)"
            }
        case .notReady: Self.prefix + "notReady"
        case .invalidCIDR: Self.prefix + "invalidCIDR"
        case .allInternetExcluded: Self.prefix + "allInternetExcluded"
        case .tooManyExclusions: Self.prefix + "tooManyExclusions"
        case .fragmentedExclusions: Self.prefix + "fragmentedExclusions"
        }
    }

    public var localizedMessage: String {
        switch self {
        case .stateChanged: L10n.t("error.tunnel.stateChanged")
        case .utunDenied: L10n.t("error.tunnel.utunDenied")
        case .invalidInterface: L10n.t("error.tunnel.invalidInterface")
        case .configureFailed(let iface, let detail):
            if let detail, !detail.isEmpty {
                L10n.t("error.tunnel.configureFailedDetail", iface, detail)
            } else {
                L10n.t("error.tunnel.configureFailed", iface)
            }
        case .notReady: L10n.t("error.tunnel.notReady")
        case .invalidCIDR: L10n.t("error.tunnel.invalidCIDR")
        case .allInternetExcluded: L10n.t("error.tunnel.allInternetExcluded")
        case .tooManyExclusions: L10n.t("error.tunnel.tooManyExclusions")
        case .fragmentedExclusions: L10n.t("error.tunnel.fragmentedExclusions")
        }
    }

    public static func localize(_ wire: String) -> String {
        guard wire.hasPrefix(prefix) else { return wire }
        let payload = String(wire.dropFirst(prefix.count))
        let parts = payload.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard let code = parts.first else { return wire }
        switch code {
        case "stateChanged": return Self.stateChanged.localizedMessage
        case "utunDenied": return Self.utunDenied.localizedMessage
        case "invalidInterface": return Self.invalidInterface.localizedMessage
        case "configureFailed":
            let iface = parts.count > 1 ? parts[1] : "utun"
            let detail = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil
            return Self.configureFailed(interface: iface, detail: detail).localizedMessage
        case "notReady": return Self.notReady.localizedMessage
        case "invalidCIDR": return Self.invalidCIDR.localizedMessage
        case "allInternetExcluded": return Self.allInternetExcluded.localizedMessage
        case "tooManyExclusions": return Self.tooManyExclusions.localizedMessage
        case "fragmentedExclusions": return Self.fragmentedExclusions.localizedMessage
        default: return wire
        }
    }
}

public struct TunnelError: LocalizedError {
    let text: String
    public let wire: TunnelWireError?
    public init(_ message: String) {
        text = message
        wire = nil
    }
    public init(_ wire: TunnelWireError) {
        self.wire = wire
        text = wire.localizedMessage
    }
    public var errorDescription: String? { wire?.localizedMessage ?? text }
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
        else { throw TunnelError(.invalidCIDR) }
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
    public var sampleHost: String {
        var hostBytes = bytes
        if length < bytes.count * 8 {
            hostBytes[hostBytes.count - 1] |= 1
        }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        _ = hostBytes.withUnsafeBytes {
            inet_ntop(ipv6 ? AF_INET6 : AF_INET, $0.baseAddress, &text, socklen_t(INET6_ADDRSTRLEN))
        }
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public static func samplePublicHost(excluding custom: [String]) throws -> (host: String, ipv6: Bool) {
        let routes = try Self.routes(excluding: custom)
        let preferred = try Self("8.8.8.8/32")
        if routes.contains(where: { $0.contains(preferred) }) {
            return ("8.8.8.8", false)
        }
        if let v4 = routes.first(where: { !$0.ipv6 }) {
            return (v4.sampleHost, false)
        }
        if let v6 = routes.first(where: { $0.ipv6 }) {
            return (v6.sampleHost, true)
        }
        throw TunnelError(.allInternetExcluded)
    }

    // Never replace the default route. Only install more specific public prefixes.
    public static func routes(excluding custom: [String]) throws -> [NetworkPrefix] {
        guard custom.count <= 32 else { throw TunnelError(.tooManyExclusions) }
        let reserved = [
            "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
            "192.168.0.0/16", "224.0.0.0/3",
        ]
        var routes = try ["0.0.0.0/0", "2000::/3"].map(Self.init)
        for text in reserved + custom {
            let hole = try Self(text)
            routes = routes.flatMap { $0.subtract(hole) }
            guard routes.count <= 512 else { throw TunnelError(.fragmentedExclusions) }
        }
        guard !routes.isEmpty else { throw TunnelError(.allInternetExcluded) }
        return routes
    }
}

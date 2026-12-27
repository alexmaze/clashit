import ClashL10n
import Foundation
import Security
import SystemConfiguration

enum ProxySettings {
    static let services = ["HTTP", "HTTPS", "SOCKS"]
    static let exceptionsKey = "ExceptionsList"
    static let keys = services.flatMap { s in ["Enable", "Proxy", "Port"].map { s + $0 } } + [exceptionsKey]
    static let defaultBypass = [
        "127.0.0.1", "localhost", "::1", "*.local",
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16",
    ]

    static func parseBypass(_ raw: String) -> [String] {
        var seen = Set<String>()
        var result = [String]()
        for token in raw.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "，" || $0 == ";" }) {
            let item = String(token).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.isEmpty, item.count <= 253, !item.contains("\0"), seen.insert(item).inserted else { continue }
            result.append(item)
            if result.count >= 128 { break }
        }
        return result
    }

    static func requireInactive(_ settings: [String: Any]) throws {
        let keys = [
            "HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable",
        ]
        guard !keys.contains(where: { settings[$0] as? Int == 1 }) else {
            throw Problem(L10n.t("error.proxy.otherActive"))
        }
    }

    static func enabled(_ current: [String: Any], port: Int, bypass: [String]? = nil) throws -> [String: Any] {
        guard current["ProxyAutoConfigEnable"] as? Int != 1,
            current["ProxyAutoDiscoveryEnable"] as? Int != 1
        else {
            throw Problem(L10n.t("error.proxy.autoProxyActive"))
        }
        var next = current
        for service in services {
            next[service + "Enable"] = 1
            next[service + "Proxy"] = "127.0.0.1"
            next[service + "Port"] = port
        }
        if let bypass, !bypass.isEmpty {
            next[exceptionsKey] = bypass
        }
        return next
    }

    // Other clients may have changed individual protocols while Clashit was running.
    static func restore(_ current: [String: Any], previous: [String: Any], port: Int) -> [String: Any] {
        var next = current
        var ownedCount = 0
        for service in services
        where current[service + "Enable"] as? Int == 1
            && current[service + "Proxy"] as? String == "127.0.0.1"
            && current[service + "Port"] as? Int == port
        {
            ownedCount += 1
            for suffix in ["Enable", "Proxy", "Port"] {
                let key = service + suffix
                next[key] = previous[key]
            }
        }
        if ownedCount == services.count {
            next[exceptionsKey] = previous[exceptionsKey]
        }
        return next
    }
}

public final class SystemProxy {
    private let backup: URL

    // Keep the OS-managed reference only for the current enable / suspend /
    // restore cycle. The system decides when renewed consent is necessary.
    fileprivate final class NetworkAuthorization {
        let value: AuthorizationRef
        init() throws {
            var reference: AuthorizationRef?
            guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let reference else {
                throw Problem(L10n.t("error.proxy.authFailed"))
            }
            value = reference
        }
        deinit { AuthorizationFree(value, []) }
    }

    private var authorization: NetworkAuthorization?
    public var hasBackup: Bool { FileManager.default.fileExists(atPath: backup.path) }

    public init(directory: URL) {
        backup = directory.appendingPathComponent("proxy-backup.plist")
    }

    private func primaryService() throws -> String {
        if let store = SCDynamicStoreCreate(nil, "Clashit" as CFString, nil, nil) {
            for family in ["IPv4", "IPv6"] {
                let key = "State:/Network/Global/\(family)" as CFString
                if let info = SCDynamicStoreCopyValue(store, key) as? [String: Any],
                    let id = info["PrimaryService"] as? String
                {
                    return id
                }
            }
        }
        throw Problem(L10n.t("error.proxy.noPrimaryService"))
    }

    public struct ResumeToken {
        let service: String
        let settings: NSDictionary
        fileprivate let authorization: NetworkAuthorization?
    }

    public func suspendForTunnel(port: Int) throws -> ResumeToken? {
        // No write lock or administrator prompt is needed just to observe an idle proxy.
        guard hasBackup else {
            guard let active = SCDynamicStoreCopyProxies(nil) as? [String: Any] else {
                throw Problem(L10n.t("error.proxy.stateUnreadable"))
            }
            try ProxySettings.requireInactive(active)
            return nil
        }
        let service = try primaryService()
        let saved =
            try PropertyListSerialization.propertyList(from: Data(contentsOf: backup), format: nil)
            as? [String: Any]
        guard saved?["service"] as? String == service, saved?["port"] as? Int == port,
            let prior = saved?["previous"] as? [String: Any]
        else { throw Problem(L10n.t("error.proxy.serviceChanged")) }
        var token: ResumeToken?
        try update(service: service) { current in
            guard
                ProxySettings.services.allSatisfy({ key in
                    current[key + "Enable"] as? Int == 1 && current[key + "Proxy"] as? String == "127.0.0.1"
                        && current[key + "Port"] as? Int == port
                })
            else { throw Problem(L10n.t("error.proxy.modifiedByOther")) }
            let released = ProxySettings.restore(current, previous: prior, port: port)
            try ProxySettings.requireInactive(released)
            token = ResumeToken(service: service, settings: released as NSDictionary, authorization: authorization)
            return released
        }
        try FileManager.default.removeItem(at: backup)
        authorization = nil
        return token
    }

    private func writeBackup(_ data: Data) throws {
        let fm = FileManager.default
        let dir = backup.deletingLastPathComponent()
        try Engine.directory(dir)
        let temp = dir.appendingPathComponent(".proxy-backup-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]),
            rename(temp.path, backup.path) == 0
        else { throw Problem(L10n.t("error.proxy.backupWriteFailed")) }
    }

    public static var defaultBypassList: [String] { ProxySettings.defaultBypass }
    public static func parseBypassList(_ raw: String) -> [String] { ProxySettings.parseBypass(raw) }

    public func enable(port: Int, bypass: [String]? = nil, resuming token: ResumeToken? = nil) throws {
        guard !hasBackup else { throw Problem(L10n.t("error.proxy.restoreFirst")) }
        let service = try primaryService()
        authorization = token?.authorization
        defer { if !hasBackup { authorization = nil } }
        var backupData: Data?
        var alreadyConfigured = false
        try update(service: service) { current in
            if let token, token.service != service || !token.settings.isEqual(to: current) {
                throw Problem(L10n.t("error.proxy.networkChangedKept"))
            }
            let next = try ProxySettings.enabled(current, port: port, bypass: bypass)
            if (current as NSDictionary).isEqual(to: next) {
                alreadyConfigured = true
                return next
            }
            let saved: [String: Any] = [
                "service": service, "port": port,
                "previous": current.filter { ProxySettings.keys.contains($0.key) },
            ]
            backupData = try PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0)
            return next
        }
        guard !alreadyConfigured else {
            throw Problem(L10n.t("error.proxy.alreadyPointing", port))
        }
        if let backupData {
            try writeBackup(backupData)
        }
    }

    public func restore() throws {
        guard hasBackup else { return }
        let data = try Data(contentsOf: backup)
        guard let saved = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let id = saved["service"] as? String, let port = saved["port"] as? Int,
            let previous = saved["previous"] as? [String: Any]
        else {
            throw Problem(L10n.t("error.proxy.backupCorrupt"))
        }
        let found = try update(service: id, allowMissingService: true) {
            ProxySettings.restore($0, previous: previous, port: port)
        }
        _ = found
        try FileManager.default.removeItem(at: backup)
        authorization = nil
    }

    @discardableResult
    private func update(
        service: String, allowMissingService: Bool = false, transform: ([String: Any]) throws -> [String: Any]
    ) throws -> Bool {
        let auth = try authorization ?? NetworkAuthorization()
        authorization = auth
        guard let prefs = SCPreferencesCreateWithAuthorization(nil, "Clashit" as CFString, nil, auth.value),
            SCPreferencesLock(prefs, false)
        else { throw Problem(L10n.t("error.proxy.lockFailed")) }
        defer { SCPreferencesUnlock(prefs) }
        guard let network = SCNetworkServiceCopy(prefs, service as CFString),
            let proxies = SCNetworkServiceCopyProtocol(network, kSCNetworkProtocolTypeProxies)
        else {
            if allowMissingService { return false }
            throw Problem(L10n.t("error.proxy.serviceProxyMissing"))
        }
        let current = SCNetworkProtocolGetConfiguration(proxies) as? [String: Any] ?? [:]
        let next = try transform(current)
        if (current as NSDictionary).isEqual(to: next) { return true }
        do {
            guard SCNetworkProtocolSetConfiguration(proxies, next as CFDictionary),
                SCPreferencesCommitChanges(prefs)
            else { throw Problem(L10n.t("error.proxy.commitFailed")) }
        }
        guard SCPreferencesApplyChanges(prefs) else { throw Problem(L10n.t("error.proxy.applyFailed")) }
        return true
    }
}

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
            throw Problem("检测到其他代理或自动配置，已保留原设置。请先停用后再开启 TUN。")
        }
    }

    static func enabled(_ current: [String: Any], port: Int, bypass: [String]? = nil) throws -> [String: Any] {
        guard current["ProxyAutoConfigEnable"] as? Int != 1,
            current["ProxyAutoDiscoveryEnable"] as? Int != 1
        else {
            throw Problem("当前网络使用自动代理。请先在系统设置中关闭自动代理配置和自动发现。")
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
                throw Problem("无法请求修改网络设置的权限。")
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
        throw Problem("找不到当前网络服务，请检查网络连接。")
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
                throw Problem("无法确认当前系统代理状态。")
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
        else { throw Problem("网络服务已变化，请先恢复系统代理。") }
        var token: ResumeToken?
        try update(service: service) { current in
            guard
                ProxySettings.services.allSatisfy({ key in
                    current[key + "Enable"] as? Int == 1 && current[key + "Proxy"] as? String == "127.0.0.1"
                        && current[key + "Port"] as? Int == port
                })
            else { throw Problem("系统代理已被其他程序修改，已取消切换。") }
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
        else { throw Problem("无法保存系统代理备份。") }
    }

    public static var defaultBypassList: [String] { ProxySettings.defaultBypass }
    public static func parseBypassList(_ raw: String) -> [String] { ProxySettings.parseBypass(raw) }

    public func enable(port: Int, bypass: [String]? = nil, resuming token: ResumeToken? = nil) throws {
        guard !hasBackup else { throw Problem("请先恢复上次的代理设置。") }
        let service = try primaryService()
        authorization = token?.authorization
        defer { if !hasBackup { authorization = nil } }
        var backupData: Data?
        var alreadyConfigured = false
        try update(service: service) { current in
            if let token, token.service != service || !token.settings.isEqual(to: current) {
                throw Problem("网络或代理设置已经变化，已保留新设置。")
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
            throw Problem("当前网络代理已经指向 127.0.0.1:\(port)，请检查是否由其他程序设置。")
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
            throw Problem("代理备份损坏，请检查系统网络设置。")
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
        else { throw Problem("无法锁定网络设置，请确认授权后重试。") }
        defer { SCPreferencesUnlock(prefs) }
        guard let network = SCNetworkServiceCopy(prefs, service as CFString),
            let proxies = SCNetworkServiceCopyProtocol(network, kSCNetworkProtocolTypeProxies)
        else {
            if allowMissingService { return false }
            throw Problem("找不到对应网络服务的代理设置。")
        }
        let current = SCNetworkProtocolGetConfiguration(proxies) as? [String: Any] ?? [:]
        let next = try transform(current)
        if (current as NSDictionary).isEqual(to: next) { return true }
        do {
            guard SCNetworkProtocolSetConfiguration(proxies, next as CFDictionary),
                SCPreferencesCommitChanges(prefs)
            else { throw Problem("未能写入系统代理设置，请检查授权。") }
        }
        guard SCPreferencesApplyChanges(prefs) else { throw Problem("未能应用代理设置，请尝试恢复。") }
        return true
    }
}

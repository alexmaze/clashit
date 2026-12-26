import ClashCore
import Foundation
import ServiceManagement
import TunnelKit

/// Registration has no dependency on a running Mihomo instance or on the profile store.
@MainActor
enum TunnelRegistration {
    typealias Status = SMAppService.Status
    static var service: SMAppService { .daemon(plistName: TunnelService.plist) }

    static func describe(_ status: Status) -> String {
        switch status {
        case .enabled: return "已授权"
        case .requiresApproval: return "等待系统批准"
        case .notRegistered: return "尚未注册"
        case .notFound: return "未找到注册记录"
        @unknown default: return "未知状态 \(status.rawValue)"
        }
    }

    static func validate(bundle: URL) throws {
        let contents = bundle.appendingPathComponent("Contents")
        let url = contents.appendingPathComponent("Library/LaunchDaemons/" + TunnelService.plist)
        guard let data = try? Data(contentsOf: url),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            plist["Label"] as? String == TunnelService.name,
            plist["BundleProgram"] as? String == "Contents/MacOS/ClashitTunnel",
            (plist["MachServices"] as? [String: Bool])?[TunnelService.name] == true
        else { throw Problem("应用包内的 TUN 服务描述文件缺失或无效。请重新安装完整的 Clashit.app。") }
        let helper = contents.appendingPathComponent("MacOS/ClashitTunnel")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw Problem("应用包中找不到可执行的 ClashitTunnel。请重新安装完整的 Clashit.app。")
        }
    }

    static func detail(_ error: NSError) -> String {
        var parts = ["\(error.domain) \(error.code)"]
        if let reason = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("\(reason.domain) \(reason.code)")
        }
        let tip: String
        if ["SMAppServiceErrorDomain", "kSMErrorDomainFramework"].contains(error.domain) {
            switch error.code {
            case Int(EPERM), kSMErrorAuthorizationFailure:
                tip = "系统未允许注册辅助服务。请在「登录项与扩展」中允许 Clashit 后重试。"
            case kSMErrorInvalidSignature: tip = "macOS 拒绝了应用签名。"
            case kSMErrorLaunchDeniedByUser, kSMErrorJobMustBeEnabled:
                tip = "请在系统设置的「登录项与扩展」中允许 Clashit。"
            case kSMErrorJobPlistNotFound, kSMErrorInvalidPlist: tip = "请检查应用内的辅助服务描述文件。"
            case kSMErrorAlreadyRegistered: tip = "系统已有注册记录，请检查是否同时安装了其他版本。"
            default: tip = ""
            }
        } else {
            tip = ""
        }
        return "\(tip)\(error.localizedDescription)（\(parts.joined(separator: " / "))）"
    }

    /// A fresh installation can return .notFound even with a valid embedded daemon.
    /// Try once on explicit request. Only a fresh .enabled permits a privileged XPC connection.
    static func ensure(status: () -> Status, confirm: () -> Bool, register: () throws -> Void) throws -> Status {
        let before = status()
        switch before {
        case .enabled, .requiresApproval: return before
        case .notRegistered, .notFound: break
        @unknown default: throw Problem("无法识别 TUN 服务状态（\(before.rawValue)）。")
        }
        guard confirm() else { throw CancellationError() }
        do {
            try register()
        } catch {
            let after = status()
            if after == .requiresApproval { return after }
            let ns = error as NSError
            if after == .enabled, ["SMAppServiceErrorDomain", "kSMErrorDomainFramework"].contains(ns.domain),
                ns.code == kSMErrorAlreadyRegistered
            {
                return after
            }
            throw Problem("TUN 服务注册失败。\(detail(ns))")
        }
        let after = status()
        guard after == .enabled || after == .requiresApproval else {
            throw Problem(
                "已请求注册，但系统仍显示「\(describe(after))」（SMAppService.status \(after.rawValue)）。请确认打开的是「应用程序」中的 Clashit。")
        }
        return after
    }

    static func install(confirm: () -> Bool) throws -> Status {
        try validate(bundle: Bundle.main.bundleURL)
        _ = try TunnelService.requirement(forPeer: "ClashitTunnel")
        let daemon = service
        return try ensure(status: { daemon.status }, confirm: confirm, register: { try daemon.register() })
    }

    // The command performs only its named ServiceManagement operation. It never starts the core or installs routes.
    static func command(_ arguments: [String]) -> Int32 {
        guard arguments.count == 3, ["status", "register", "unregister"].contains(arguments[2]) else {
            print("Usage: Clashit --tun-service status|register|unregister|verify|verify-proxy")
            return 64
        }
        let before = service.status
        print("SMAppService.status=\(before.rawValue) \(describe(before))")
        if arguments[2] == "unregister" {
            do {
                try service.unregister()
                print("SMAppService.status=\(service.status.rawValue) \(describe(service.status))")
                return 0
            } catch {
                print(detail(error as NSError))
                return 1
            }
        }
        guard arguments[2] == "register" else { return 0 }
        do {
            let after = try install { true }
            print("SMAppService.status=\(after.rawValue) \(describe(after))")
            return after == .enabled ? 0 : 2
        } catch {
            print(error.localizedDescription)
            return 1
        }
    }
}

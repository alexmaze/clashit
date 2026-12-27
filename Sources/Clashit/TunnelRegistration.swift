import ClashCore
import ClashL10n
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
        case .enabled: return L10n.t("tun.status.enabled")
        case .requiresApproval: return L10n.t("tun.status.requiresApproval")
        case .notRegistered: return L10n.t("tun.status.notRegistered")
        case .notFound: return L10n.t("tun.status.notFound")
        @unknown default: return L10n.t("tun.status.unknown", status.rawValue)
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
        else { throw Problem(L10n.t("error.tunnel.plistInvalid")) }
        let helper = contents.appendingPathComponent("MacOS/ClashitTunnel")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw Problem(L10n.t("error.tunnel.helperMissing"))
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
                tip = L10n.t("error.tunnel.sm.authFailure")
            case kSMErrorInvalidSignature: tip = L10n.t("error.tunnel.sm.invalidSignature")
            case kSMErrorLaunchDeniedByUser, kSMErrorJobMustBeEnabled:
                tip = L10n.t("error.tunnel.sm.deniedByUser")
            case kSMErrorJobPlistNotFound, kSMErrorInvalidPlist: tip = L10n.t("error.tunnel.sm.invalidPlist")
            case kSMErrorAlreadyRegistered: tip = L10n.t("error.tunnel.sm.alreadyRegistered")
            default: tip = ""
            }
        } else {
            tip = ""
        }
        let codeList = parts.joined(separator: " / ")
        return Localization.shared.isChinese
            ? "\(tip)\(error.localizedDescription)（\(codeList)）"
            : "\(tip)\(error.localizedDescription) (\(codeList))"
    }

    /// A fresh installation can return .notFound even with a valid embedded daemon.
    /// Try once on explicit request. Only a fresh .enabled permits a privileged XPC connection.
    static func ensure(status: () -> Status, confirm: () -> Bool, register: () throws -> Void) throws -> Status {
        let before = status()
        switch before {
        case .enabled, .requiresApproval: return before
        case .notRegistered, .notFound: break
        @unknown default: throw Problem(L10n.t("error.tunnel.unknownStatus", before.rawValue))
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
            throw Problem(L10n.t("error.tunnel.registerFailed", detail(ns)))
        }
        let after = status()
        guard after == .enabled || after == .requiresApproval else {
            throw Problem(L10n.t("error.tunnel.stillUnregistered", describe(after), after.rawValue))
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

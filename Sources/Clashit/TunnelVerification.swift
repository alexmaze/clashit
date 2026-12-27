import ClashCore
import ClashL10n
import Foundation
import ProcessSupport
import ServiceManagement
import SystemConfiguration

/// Explicit local acceptance test. Use the signed app's real XPC identity, an
/// empty profile store and the built-in DIRECT profile. No user YAML is read.
@MainActor
enum TunnelVerification {
    private static func run(_ path: String, _ args: [String]) async throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        let result = try await ChildProcess(task).runCapturing(timeout: 6)
        guard result.ok else {
            throw Problem(L10n.t("error.verify.commandFailed", task.executableURL!.lastPathComponent))
        }
        return String(decoding: result.stdout, as: UTF8.self)
    }

    static func route(_ ip: String, ipv6: Bool = false) async throws -> String {
        let args = ipv6 ? ["-n", "get", "-inet6", ip] : ["-n", "get", ip]
        let data = try await run("/sbin/route", args)
        guard
            let name = data.split(separator: "\n").first(where: { $0.contains("interface:") })?
                .split(separator: " ").last
        else { throw Problem(L10n.t("error.verify.noInterface")) }
        return String(name)
    }

    private static func proxyState() throws -> NSDictionary {
        guard let value = SCDynamicStoreCopyProxies(nil) else { throw Problem(L10n.t("error.verify.proxyUnreadable")) }
        return value as NSDictionary
    }

    static func assertProxy(port: Int?) async throws {
        for _ in 0..<20 {
            let state = try proxyState()
            let matches = ["HTTP", "HTTPS", "SOCKS"].allSatisfy { key in
                let enabled = state[key + "Enable"] as? Int == 1
                guard let port else { return !enabled }
                return enabled && state[key + "Port"] as? Int == port
                    && state[key + "Proxy"] as? String == "127.0.0.1"
            }
            if matches { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Problem(L10n.t("error.verify.proxyMismatch"))
    }

    static func perform(withProxy: Bool) async throws {
        guard TunnelRegistration.service.status == .enabled else {
            throw Problem(L10n.t("error.verify.authorizeFirst"))
        }
        let baseline = try proxyState()
        guard
            !["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
                .contains(where: { baseline[$0] as? Int == 1 })
        else { throw Problem(L10n.t("error.verify.otherProxyExists")) }
        let external = "8.8.8.8"
        let local = "192.168.8.1"
        let normal = try await route(external)
        let lan = try await route(local)
        guard !normal.hasPrefix("utun"), !lan.hasPrefix("utun") else {
            throw Problem(L10n.t("error.verify.vpnRouteExists"))
        }
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let client = Client(directory: dir)
        defer {
            if !client.proxy.hasBackup { try? FileManager.default.removeItem(at: dir) }
        }
        guard client.builtIn, client.kernel.managed, client.kernel.selected.bundled,
            client.kernel.store.bundledURL == Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/mihomo"),
            client.canSave
        else {
            throw Problem(L10n.t("error.verify.requiresDefault"))
        }
        do {
            try await client.start()
            print("DIRECT core ready · \(client.version)")
            if withProxy {
                try client.proxy.enable(port: client.port)
                client.proxyEnabled = true
                try await assertProxy(port: client.port)
                print("Proxy enabled · loopback")
            }
            try await client.startTunnel()
            guard client.tunnel.active, client.running else { throw Problem(L10n.t("error.verify.tunNotActive")) }
            try await assertProxy(port: nil)
            let routed = try await route(external)
            let bypass = try await route(local)
            print("TUN · public \(normal) → \(routed) · LAN \(lan) → \(bypass) · proxy off")
            guard routed.hasPrefix("utun"), bypass == lan else { throw Problem(L10n.t("error.verify.routingFailed")) }
            let result = try await run(
                "/usr/bin/curl",
                [
                    "-q", "--ipv4", "--noproxy", "*", "--silent", "--max-time", "4", "--output", "/dev/null",
                    "--write-out", "%{http_code}", "https://www.gstatic.com/generate_204",
                ])
            guard result == "204" else { throw Problem(L10n.t("error.verify.httpsStatus", result)) }
            print("HTTPS 204")
            try await client.stopTunnel()
            try await assertProxy(port: withProxy ? client.port : nil)
            guard !client.tunnel.active, client.running, try await route(external) == normal,
                try await route(local) == lan
            else {
                throw Problem(L10n.t("error.verify.routesNotRestored"))
            }
            print("TUN off · routes restored · proxy \(withProxy ? "resumed" : "off")")
            try client.stop()
            try await assertProxy(port: nil)
            guard try proxyState().isEqual(baseline) else {
                throw Problem(L10n.t("error.verify.proxyBaselineMismatch"))
            }
            print("Original proxy configuration restored")
        } catch {
            let issue = error
            if client.tunnel.active { await client.tunnel.finishRouting() }
            do { try client.stop() } catch {
                throw Problem(L10n.t("error.verify.proxyRestoreFailed", dir.path, error.localizedDescription))
            }
            for line in client.logs.map(\.text) where line.localizedCaseInsensitiveContains("tun") {
                print(String(line.prefix(260)))
            }
            throw issue
        }
    }
}

import ClashCore
import ServiceManagement
import SwiftUI
import TunnelKit

// A launchd job may never reply if it fails during startup. A late reply must
// not resume the same continuation twice or leak a descriptor into a later session.
final class TunnelReply<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?

    init(_ continuation: CheckedContinuation<Value, Error>, seconds: Double, timeout: String) {
        self.continuation = continuation
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [self] in
            resolve(.failure(Problem(timeout)))
        }
    }

    func resolve(_ result: Result<Value, Error>) {
        let waiting = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
    }
}

@MainActor @Observable final class TunnelCoordinator {
    private static var service: SMAppService { TunnelRegistration.service }
    var status = service.status
    var exclusions = UserDefaults.standard.string(forKey: "tunExclusions") ?? "" {
        didSet { UserDefaults.standard.set(exclusions, forKey: "tunExclusions") }
    }
    var networks: [String] { exclusions.split { $0.isWhitespace || $0 == "," || $0 == "，" }.map(String.init) }
    private(set) var connection: NSXPCConnection?
    var previous: SystemProxy.ResumeToken?
    var adapter: Adapter?
    var active: Bool { connection != nil }
    var summary: String { TunnelRegistration.describe(status) }
    var registrationError: String?
    func refresh() {
        status = Self.service.status
        if status == .enabled { registrationError = nil }
    }
    func authorize() throws {
        defer { refresh() }
        registrationError = nil
        let result: SMAppService.Status
        do {
            result = try TunnelRegistration.install {
                let dialog = NSAlert()
                dialog.messageText = "允许 Clashit 管理 TUN 网络接口？"
                dialog.informativeText = "辅助服务用于创建虚拟网卡并配置路由。关闭 TUN 后保留注册，可在设置中移除。订阅和内核仍由普通用户运行。"
                dialog.addButton(withTitle: "继续授权")
                dialog.addButton(withTitle: "取消")
                return dialog.runModal() == .alertFirstButtonReturn
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            registrationError = error.localizedDescription
            throw error
        }
        if result == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            throw Problem("请在系统设置的「登录项与扩展」中允许 Clashit 后再开启 TUN。当前网络设置未变。")
        }
        guard result == .enabled else { throw Problem("TUN 服务尚未获得系统授权。") }
    }
    nonisolated private static func unregisterDaemonSync() throws {
        try SMAppService.daemon(plistName: TunnelService.plist).unregister()
    }

    nonisolated private static func unregisterDaemon() async throws {
        try await Task.detached(priority: .userInitiated) {
            try unregisterDaemonSync()
        }.value
    }

    func remove() async throws {
        guard !active else { throw Problem("请先关闭 TUN。") }
        defer { refresh() }
        try await Self.unregisterDaemon()
    }
    func reregister() async throws {
        guard !active else { throw Problem("请先关闭 TUN。") }
        defer { refresh() }
        try? await Self.unregisterDaemon()
        refresh()
        try authorize()
    }

    func open() throws -> NSXPCConnection {
        let requirement = try TunnelService.requirement(forPeer: "ClashitTunnel")
        try authorize()
        let channel = NSXPCConnection(machServiceName: TunnelService.name, options: .privileged)
        channel.setCodeSigningRequirement(requirement)
        channel.remoteObjectInterface = NSXPCInterface(with: TunnelProtocol.self)
        channel.resume()
        return channel
    }
    func prepare(_ channel: NSXPCConnection) async throws -> FileHandle {
        try await withCheckedThrowingContinuation { continuation in
            let pending = TunnelReply(continuation, seconds: 8, timeout: "等待 TUN 辅助服务响应超时。请在设置中检查服务状态。")
            let remote =
                channel.remoteObjectProxyWithErrorHandler { @Sendable error in
                    let issue = error as NSError
                    pending.resolve(
                        .failure(Problem("无法连接 TUN 辅助服务（\(issue.domain) \(issue.code)）。请检查授权或在设置中重新注册。")))
                } as! TunnelProtocol
            remote.prepare { handle, message in
                if let handle {
                    pending.resolve(.success(handle))
                } else {
                    pending.resolve(.failure(Problem(message ?? "无法创建 TUN 接口。")))
                }
            }
        }
    }
    func activate(_ channel: NSXPCConnection, networks: [String], client: Client) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let pending = TunnelReply(continuation, seconds: 20, timeout: "TUN 设置路由超时，正在恢复原连接。")
            let remote =
                channel.remoteObjectProxyWithErrorHandler { @Sendable _ in
                    pending.resolve(.failure(Problem("辅助服务断开，正在恢复原连接。")))
                } as! TunnelProtocol
            remote.activate(exclusions: networks) { message in
                if let message {
                    pending.resolve(.failure(Problem(message)))
                } else {
                    pending.resolve(.success(()))
                }
            }
        }
        connection = channel
        let session = ObjectIdentifier(channel)
        let lost: @Sendable () -> Void = { [weak client] in
            Task { @MainActor in
                guard let client, let current = client.tunnel.connection, session == ObjectIdentifier(current)
                else { return }
                client.forceStop()
                client.report(Problem("TUN 服务意外断开，已停止接管，请检查辅助服务状态。"))
            }
        }
        channel.interruptionHandler = lost
        channel.invalidationHandler = lost
    }
    func finishRouting() async {
        guard let channel = connection else { return }
        channel.interruptionHandler = nil
        channel.invalidationHandler = nil
        try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let pending = TunnelReply(continuation, seconds: 20, timeout: "释放 TUN 路由超时。")
            let remote =
                channel.remoteObjectProxyWithErrorHandler { @Sendable _ in pending.resolve(.success(())) }
                as! TunnelProtocol
            remote.releaseRoutes { pending.resolve(.success(())) }
        }
        if connection === channel {
            connection = nil
            previous = nil
            adapter = nil
        }
        channel.invalidate()
    }

    func release() {
        let channel = connection
        connection = nil
        previous = nil
        adapter = nil
        channel?.interruptionHandler = nil
        channel?.invalidationHandler = nil
        channel?.invalidate()
    }
}

extension Client {
    func toggleTunnel() {
        guard running, !busy else { return }
        let turnOn = !tunnel.active
        job(turnOn ? "开启 TUN" : "关闭 TUN") {
            do {
                if turnOn {
                    try await self.startTunnel()
                    self.lastTakeover = .tun
                } else {
                    try await self.stopTunnel()
                    self.lastTakeover = self.proxyEnabled ? .proxy : .none
                }
            } catch is CancellationError {}
        }
    }
    private func restart(_ mode: Mode, handle: FileHandle? = nil) async throws {
        try await start(tunnelHandle: handle)
        guard let item = launch else { throw Problem("内核尚未就绪。") }
        try await item.api.changeMode(mode)
        self.mode = mode
    }
    func resumeProxy(_ token: SystemProxy.ResumeToken?, adapter: Adapter?) throws {
        guard let token else { return }
        guard adapter?.sameNetwork(.current()) == true else { throw Problem("网络已经变化，已保留当前代理设置。") }
        defer { proxyEnabled = proxy.hasBackup }
        do { try proxy.enable(port: port, bypass: proxyBypassList, resuming: token) } catch {
            if proxy.hasBackup { try proxy.restore() }
            throw error
        }
    }
    func startTunnel() async throws {
        let exclusions = tunnel.networks
        _ = try NetworkPrefix.routes(excluding: exclusions)
        try Configuration.audit(active, port: port, tunnel: true).requireReady()
        guard running, launch?.process.isRunning == true else { throw Problem("请先启动内核。") }
        let original = mode
        let adapter = Adapter.current()
        let token = try proxy.suspendForTunnel(port: port)
        proxyEnabled = false
        forceStop()
        do {
            try await launchTunnel(mode: original, exclusions: exclusions, token: token, adapter: adapter)
            toast("TUN 已开启 · 局域网直连")
        } catch {
            let cause = error
            await tunnel.finishRouting()
            forceStop()
            // An outer profile or kernel trial owns recovery. Never retry a failing candidate here.
            if kernel.state.trial != nil || trialProfile != nil || library.trial != nil { throw cause }
            do {
                try await restart(original)
                try resumeProxy(token, adapter: adapter)
            } catch {
                throw Problem("\(cause.localizedDescription) 恢复原连接时出错：\(error.localizedDescription)")
            }
            throw cause
        }
    }
    func launchTunnel(
        mode desired: Mode, exclusions: [String], token: SystemProxy.ResumeToken?, adapter: Adapter
    ) async throws {
        _ = try NetworkPrefix.routes(excluding: exclusions)
        try Configuration.audit(active, port: port, tunnel: true).requireReady()
        let channel = try tunnel.open()
        defer { if tunnel.connection !== channel { channel.invalidate() } }
        let file: FileHandle
        do {
            file = try await tunnel.prepare(channel)
        } catch {
            tunnel.refresh()
            if tunnel.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
                throw Problem("系统要求重新批准 TUN 辅助服务。请在「登录项与扩展」中允许 Clashit 后重试，当前网络设置未变。")
            }
            throw error
        }
        defer { try? file.close() }
        try await restart(desired, handle: file)
        guard running, adapter.sameNetwork(.current()) else { throw Problem("网络已变化，请重试。") }
        try await tunnel.activate(channel, networks: exclusions, client: self)
        guard running, launch?.process.isRunning == true else { throw Problem("内核意外退出。") }
        tunnel.previous = token
        tunnel.adapter = adapter
    }
    func stopTunnel() async throws {
        let token = tunnel.previous
        let adapter = tunnel.adapter
        let original = mode
        await tunnel.finishRouting()
        try stop()
        try await restart(original)
        try resumeProxy(token, adapter: adapter)
        toast(token == nil ? "已关闭 TUN" : "已关闭 TUN，系统代理已恢复")
    }
}

struct TunnelSwitch: View {
    let client: Client
    var body: some View {
        Toggle("TUN", isOn: Binding(get: { client.tunnel.active }, set: { _ in client.toggleTunnel() }))
            .toggleStyle(.switch).controlSize(.small)
            .disabled(!client.running || client.busy)
            .help("接管本机互联网流量，绕过局域网。切换会重启内核并中断当前连接。")
    }
}

struct TunnelSettings: View {
    let client: Client
    @Environment(\.scenePhase) private var phase
    var body: some View {
        @Bindable var tunnel = client.tunnel
        Section("TUN 智能接管") {
            HStack {
                TunnelSwitch(client: client)
                Spacer()
                Text(tunnel.summary).foregroundStyle(.secondary)
                if tunnel.status == .notFound || tunnel.status == .notRegistered {
                    Button("注册辅助服务") {
                        do { try tunnel.authorize() } catch is CancellationError {} catch {
                            if tunnel.status != .requiresApproval { client.report(error) }
                        }
                    }.disabled(client.busy)
                }
                if tunnel.status == .requiresApproval {
                    Button("前往授权") { SMAppService.openSystemSettingsLoginItems() }
                }
                if tunnel.status == .enabled {
                    Button("重新注册") {
                        client.job("重新注册辅助服务") {
                            if tunnel.active { try await client.stopTunnel() }
                            try await tunnel.reregister()
                            client.toast("已重新注册辅助服务")
                        }
                    }.disabled(client.busy)
                }
                if tunnel.status == .enabled || tunnel.status == .requiresApproval {
                    Button("移除辅助服务") {
                        client.job("移除辅助服务") {
                            if tunnel.active { try await client.stopTunnel() }
                            try await tunnel.remove()
                            client.toast("已移除辅助服务")
                        }
                    }.disabled(client.busy)
                }
            }
            if let problem = tunnel.registrationError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(problem).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                    Button("查看登录项与扩展") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            TextField("额外排除网段", text: $tunnel.exclusions, prompt: Text("203.0.113.0/24"))
                .disabled(tunnel.active || client.busy)
            Text("默认绕过本机和局域网。多个 CIDR 用逗号分隔。切换 TUN 会重启内核，原有连接将断开。")
                .font(.callout).foregroundStyle(.secondary)
        }.onAppear { tunnel.refresh() }.onChange(of: phase) { tunnel.refresh() }
    }
}

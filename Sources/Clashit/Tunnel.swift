import ClashCore
import ClashL10n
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
                dialog.messageText = L10n.t("tun.alert.authorizeTitle")
                dialog.informativeText = L10n.t("tun.alert.authorizeMessage")
                dialog.addButton(withTitle: L10n.t("tun.alert.continue"))
                dialog.addButton(withTitle: L10n.t("common.cancel"))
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
            throw Problem(L10n.t("error.tunnel.needsApproval"))
        }
        guard result == .enabled else { throw Problem(L10n.t("error.tunnel.notAuthorized")) }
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
        guard !active else { throw Problem(L10n.t("error.tunnel.disableFirst")) }
        defer { refresh() }
        try await Self.unregisterDaemon()
    }
    func reregister() async throws {
        guard !active else { throw Problem(L10n.t("error.tunnel.disableFirst")) }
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
            let pending = TunnelReply(continuation, seconds: 8, timeout: L10n.t("error.tunnel.prepareTimeout"))
            let remote =
                channel.remoteObjectProxyWithErrorHandler { @Sendable error in
                    let issue = error as NSError
                    pending.resolve(
                        .failure(Problem(L10n.t("error.tunnel.xpcConnectFailed", issue.domain, issue.code))))
                } as! TunnelProtocol
            remote.prepare { handle, message in
                if let handle {
                    pending.resolve(.success(handle))
                } else {
                    let localized = message.map(TunnelWireError.localize) ?? L10n.t("error.tunnel.createFailed")
                    pending.resolve(.failure(Problem(localized)))
                }
            }
        }
    }
    func activate(_ channel: NSXPCConnection, networks: [String], client: Client) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let pending = TunnelReply(continuation, seconds: 20, timeout: L10n.t("error.tunnel.activateTimeout"))
            let remote =
                channel.remoteObjectProxyWithErrorHandler { @Sendable _ in
                    pending.resolve(.failure(Problem(L10n.t("error.tunnel.xpcDisconnected"))))
                } as! TunnelProtocol
            remote.activate(exclusions: networks) { message in
                if let message {
                    pending.resolve(.failure(Problem(TunnelWireError.localize(message))))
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
                client.report(Problem(L10n.t("error.tunnel.lostConnection")))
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
            let pending = TunnelReply(continuation, seconds: 20, timeout: L10n.t("error.tunnel.releaseTimeout"))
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
        job(turnOn ? L10n.t("tun.job.enable") : L10n.t("tun.job.disable")) {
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
        guard let item = launch else { throw Problem(L10n.t("activation.error.coreNotReady")) }
        try await item.api.changeMode(mode)
        self.mode = mode
    }
    func resumeProxy(_ token: SystemProxy.ResumeToken?, adapter: Adapter?) throws {
        guard let token else { return }
        guard adapter?.sameNetwork(.current()) == true else {
            throw Problem(L10n.t("error.proxy.networkChangedKept"))
        }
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
        guard running, launch?.process.isRunning == true else {
            throw Problem(L10n.t("error.tunnel.startCoreFirst"))
        }
        let original = mode
        let adapter = Adapter.current()
        let token = try proxy.suspendForTunnel(port: port)
        proxyEnabled = false
        forceStop()
        do {
            try await launchTunnel(mode: original, exclusions: exclusions, token: token, adapter: adapter)
            toast(L10n.t("tun.toast.enabled"))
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
                throw Problem(
                    L10n.t("error.tunnel.restoreError", cause.localizedDescription, error.localizedDescription))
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
                throw Problem(L10n.t("error.tunnel.reapprovalNeeded"))
            }
            throw error
        }
        defer { try? file.close() }
        try await restart(desired, handle: file)
        guard running, adapter.sameNetwork(.current()) else {
            throw Problem(L10n.t("error.tunnel.networkChangedRetry"))
        }
        try await tunnel.activate(channel, networks: exclusions, client: self)
        guard running, launch?.process.isRunning == true else { throw Problem(L10n.t("error.tunnel.coreExited")) }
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
        toast(token == nil ? L10n.t("tun.toast.disabled") : L10n.t("tun.toast.disabledProxyRestored"))
    }
}

struct TunnelSwitch: View {
    let client: Client
    var body: some View {
        Toggle("TUN", isOn: Binding(get: { client.tunnel.active }, set: { _ in client.toggleTunnel() }))
            .toggleStyle(CompactSwitchStyle())
            .disabled(!client.running || client.busy)
            .help(L10n.t("tun.switchHelp"))
    }
}

struct TunnelSettings: View {
    let client: Client
    @Environment(\.scenePhase) private var phase
    var body: some View {
        @Bindable var tunnel = client.tunnel
        Section(L10n.t("tun.settings.section")) {
            HStack {
                TunnelSwitch(client: client)
                Spacer()
                Text(tunnel.summary).foregroundStyle(.secondary)
                if tunnel.status == .notFound || tunnel.status == .notRegistered {
                    Button(L10n.t("tun.settings.register")) {
                        do { try tunnel.authorize() } catch is CancellationError {} catch {
                            if tunnel.status != .requiresApproval { client.report(error) }
                        }
                    }.disabled(client.busy)
                }
                if tunnel.status == .requiresApproval {
                    Button(L10n.t("tun.settings.authorize")) { SMAppService.openSystemSettingsLoginItems() }
                }
                if tunnel.status == .enabled {
                    Button(L10n.t("tun.settings.reregister")) {
                        client.job(L10n.t("tun.job.reregister")) {
                            if tunnel.active { try await client.stopTunnel() }
                            try await tunnel.reregister()
                            client.toast(L10n.t("tun.toast.reregistered"))
                        }
                    }.disabled(client.busy)
                }
                if tunnel.status == .enabled || tunnel.status == .requiresApproval {
                    Button(L10n.t("tun.settings.remove")) {
                        client.job(L10n.t("tun.job.remove")) {
                            if tunnel.active { try await client.stopTunnel() }
                            try await tunnel.remove()
                            client.toast(L10n.t("tun.toast.removed"))
                        }
                    }.disabled(client.busy)
                }
            }
            if let problem = tunnel.registrationError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(problem).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                    Button(L10n.t("tun.settings.openLoginItems")) { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            TextField(
                L10n.t("tun.settings.exclusionsLabel"), text: $tunnel.exclusions, prompt: Text("203.0.113.0/24")
            )
            .disabled(tunnel.active || client.busy)
            Text(L10n.t("tun.settings.exclusionsNote"))
                .font(.callout).foregroundStyle(.secondary)
        }.onAppear { tunnel.refresh() }.onChange(of: phase) { tunnel.refresh() }
    }
}

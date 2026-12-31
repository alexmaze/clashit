import ClashCore
import ClashL10n
import Foundation
import TunnelKit

extension Client {
    func applyResources(_ revision: UUID) async throws {
        guard let profile = library.current, profile.revision == revision, active == profile,
            trialProfile == nil, kernel.state.trial == nil, library.trial == nil, canSave,
            !ruleResources.isUpdating, refreshingTemplate == nil, running || !proxyEnabled
        else { throw Problem(L10n.t("geo.changed")) }
        resourceUpdates.restart = nil
        let storage = ResourceStaging(directory: directory, revision: revision)
        let original = launch?.process
        let items = try storage.entries()
        let wasRunning = running
        let hadTunnel = tunnel.active
        let hadProxy = proxyEnabled
        let origin = Adapter.current()
        let oldMode = mode
        let choices = currentSelections
        try await Task.detached { try storage.verify(items, profile: profile) }.value
        guard profile == active, original === launch?.process, wasRunning == running,
            hadTunnel == tunnel.active, hadProxy == proxyEnabled,
            !wasRunning || (origin.sameNetwork(.current()) && mode == oldMode && choices == currentSelections)
        else { throw Problem(L10n.t("geo.changed")) }

        var token = tunnel.previous
        if hadProxy {
            token = try proxy.suspendForTunnel(port: port)
            proxyEnabled = false
        }
        if hadTunnel { await tunnel.finishRouting() }
        if wasRunning { forceStop() }
        func resume() async throws {
            if wasRunning {
                try await startChecked(
                    mode: oldMode, selections: choices, proxyToken: token, restoreTunnel: hadTunnel, origin: origin)
            } else {
                try await start()
            }
        }
        defer { resourceUpdates.refreshPending(self) }
        do {
            try await Task.detached { try storage.install(items, profile: profile) }.value
            try await resume()
            guard let launch, owns(launch, revision) else { throw Problem(L10n.t("geo.changed")) }
            let records = items.contains(where: { $0.count != nil }) ? try await launch.api.providers(.rules) : []
            try await Task.detached { try storage.checkInstalled(items, providers: records) }.value
            guard owns(launch, revision) else { throw Problem(L10n.t("geo.changed")) }
            try storage.finish()
            toast(L10n.t("updateProxy.applied"))
        } catch {
            if tunnel.active { await tunnel.finishRouting() }
            var canRestore = true
            if proxyEnabled {
                do {
                    token = try proxy.suspendForTunnel(port: port)
                    proxyEnabled = false
                } catch { canRestore = false }
            }
            forceStop()
            do {
                _ = try await Task.detached { try storage.recover() }.value
                guard canRestore, active == profile else { throw Problem(L10n.t("geo.changed")) }
                try await resume()
            } catch {
                throw Problem(L10n.t("updateProxy.restoreFailed", error.localizedDescription))
            }
            throw Problem(L10n.t("updateProxy.restored"))
        }
    }
}

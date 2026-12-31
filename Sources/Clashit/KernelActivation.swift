import ClashCore
import ClashL10n
import Foundation

extension Client {
    func checkKernel(force: Bool = false, now: Date = .now) {
        guard kernel.managed, !kernel.readOnly, !kernel.working, kernel.state.trial == nil,
            kernel.state.pending == nil, force || (kernel.state.due(at: now) && now >= nextKernelAttempt)
        else { return }
        kernel.checking = true
        nextKernelAttempt = now.addingTimeInterval(3600)
        kernelTask = Task {
            defer {
                kernel.checking = false
                kernelTask = nil
            }
            do {
                let release = try await updater.latest(newerThan: kernel.state.current.version)
                try Task.checkCancellation()
                guard kernel.state.pending == nil else { return }
                try kernel.checked(release, force: force, now: now)
                if !force, let release = kernel.release {
                    toast(L10n.t("kernel.notice.availableToast", release.version.description))
                }
            } catch {
                if !Task.isCancelled { kernel.notice = L10n.t("kernel.notice.checkFailed", error.localizedDescription) }
            }
        }
    }

    func downloadKernel() {
        guard let offered = kernel.offered, !kernel.working, !kernel.readOnly, !busy else { return }
        kernel.progress = 0
        kernel.notice = nil
        kernelTask = Task {
            defer {
                kernel.progress = nil
                kernelTask = nil
            }
            do {
                // A badge can survive an app restart. Always fetch fresh trusted metadata
                // before using a persisted suggestion, never a stored download URL.
                let release: KernelRelease
                if let known = kernel.release {
                    release = known
                } else {
                    let latest = try await updater.latest(newerThan: kernel.state.current.version)
                    try kernel.checked(latest, force: true)
                    guard let latest, latest.version == offered else {
                        kernel.notice = L10n.t("kernel.notice.releaseChanged")
                        return
                    }
                    release = latest
                }
                let candidate = try await updater.download(release, store: kernel.store) { [weak self] fraction in
                    Task { @MainActor in
                        guard let kernel = self?.kernel, let previous = kernel.progress else { return }
                        kernel.progress = max(fraction, previous)
                    }
                }
                defer { kernel.discardUnused(candidate) }
                try Task.checkCancellation()
                guard !busy else {
                    kernel.notice = L10n.t("kernel.notice.busyDuringDownload")
                    return
                }
                if !hasUnselectedProfiles {
                    let file = try await kernel.store.verifiedURL(candidate)
                    try await preflight(active, executable: file.path)
                }
                try Task.checkCancellation()
                try kernel.stage(candidate)
                kernelChoice = running && !busy && settingsVisible
                kernel.notice = L10n.t("kernel.notice.staged", candidate.version.description)
                if !settingsVisible {
                    toast(L10n.t("kernel.notice.readyToast", candidate.version.description))
                }
            } catch {
                kernel.notice =
                    Task.isCancelled
                    ? L10n.t("kernel.notice.downloadCancelled")
                    : L10n.t("kernel.notice.notReplaced", error.localizedDescription)
            }
        }
    }

    // Network evidence is advisory and comes strictly after the local commit.
    func checkKernelExit(_ item: Engine.Launch) {
        let target = probeTarget
        let outMode = mode
        let groups = proxies
        Task {
            do {
                _ = try await ExitProof.verify(
                    .http, item: item, target: target,
                    mode: outMode, proxies: groups, requireProxy: false)
            } catch {
                guard item.process === launch?.process, mode == outMode, probeTarget == target,
                    kernel.state.trial == nil, kernel.state.pending == nil
                else { return }
                kernel.notice = L10n.t("kernel.notice.exitUnconfirmed")
                toast(L10n.t("kernel.notice.exitUnconfirmedToast"))
            }
        }
    }

    func chooseRollback(_ item: KernelArtifact) {
        guard !busy, !kernel.working else { return }
        do {
            try kernel.stage(item, rollback: true)
            kernel.notice = L10n.t("kernel.notice.rollbackSelected", item.version.description)
            kernelChoice = running && settingsVisible
        } catch { kernel.notice = error.localizedDescription }
    }

    func restartWithPendingKernel() {
        guard running, !busy else { return }
        job(L10n.t("kernel.job.switching")) { try await self.applyPendingKernel() }
    }

    // This is the only implicit entry point for a pending update. Internal
    // starts (profile trials, TUN, loopback tests) keep the selected binary.
    func startRequested() async throws {
        if !running, let revision = library.current?.revision, resourceUpdates.pending[revision] != nil {
            try await kernel.recoverInvalidDownload()
            do { try await applyResources(revision) } catch {
                let staging = ResourceStaging(directory: directory, revision: revision)
                if !running, !proxyEnabled, !staging.applying {
                    try await start()
                }
                guard running else { throw error }
                report(error)
            }
            return
        }
        guard kernel.managed, kernel.state.pending != nil, !hasUnselectedProfiles else {
            try await kernel.recoverInvalidDownload()
            return try await startFollowingTemplate()
        }
        try await applyPendingKernel()
    }

    func applyPendingKernel(observation: Duration = .seconds(10)) async throws {
        guard let candidate = kernel.state.pending, kernel.managed, kernel.state.trial == nil,
            trialProfile == nil, canSave, !hasUnselectedProfiles, running || !proxyEnabled
        else { throw Problem(L10n.t("activation.error.preflightRequired")) }
        let profile = active
        let original = launch?.process
        let origin = Adapter.current()
        let wasRunning = running
        let hadTunnel = tunnel.active
        let hadProxy = proxyEnabled
        let exclusions = tunnel.networks
        let oldMode = mode
        let choices = Dictionary(
            uniqueKeysWithValues: proxies.values.compactMap { group -> (String, String)? in
                guard group.type == "Selector", let choice = group.now else { return nil }
                return (group.name, choice)
            })
        kernel.notice = L10n.t("kernel.notice.preflighting", candidate.version.description)
        do {
            let file = try await kernel.store.verifiedURL(candidate)
            try await preflight(profile, executable: file.path)
        } catch {
            try kernel.cancelPending()
            kernel.notice = L10n.t("kernel.notice.preflightFailed", error.localizedDescription)
            if !wasRunning { try await start() }
            throw Problem(kernel.notice ?? L10n.t("activation.error.preflightFailed"))
        }
        guard kernel.state.pending == candidate, profile == active, launch?.process === original,
            hadTunnel == tunnel.active, hadProxy == proxyEnabled, origin.sameNetwork(.current()),
            oldMode == mode, wasRunning == running, !hadTunnel || exclusions == tunnel.networks
        else {
            kernel.notice = L10n.t("kernel.notice.deferredChanged")
            throw Problem(L10n.t("activation.error.confirmKernelSwitch"))
        }
        let id = try kernel.beginTrial()
        var token = tunnel.previous
        var stopped = false
        do {
            if hadProxy {
                token = try proxy.suspendForTunnel(port: port)
                proxyEnabled = false
            }
            if hadTunnel { await tunnel.finishRouting() }
            if wasRunning { forceStop() }
            stopped = true
            kernel.notice = L10n.t("kernel.notice.trying", candidate.version.description)
            if wasRunning {
                try await startChecked(
                    mode: oldMode, selections: choices, proxyToken: token,
                    restoreTunnel: hadTunnel, origin: origin)
            } else {
                try await start()
            }
            guard let item = launch, KernelVersion(version) == candidate.version else {
                throw Problem(L10n.t("activation.error.versionMismatch"))
            }
            let deadline = ContinuousClock.now + observation
            repeat {
                try await Task.sleep(for: .milliseconds(250))
                guard item.process.isRunning, launch?.process === item.process else {
                    throw Problem(L10n.t("activation.error.trialExited"))
                }
            } while ContinuousClock.now < deadline
            let actual = try await item.checkReadiness()
            guard KernelVersion(actual) == candidate.version, launch?.process === item.process,
                item.process.isRunning, hadTunnel == tunnel.active, hadProxy == proxyEnabled
            else {
                throw Problem(L10n.t("activation.error.controllerAbnormal"))
            }
            if hadProxy || hadTunnel {
                guard origin.sameNetwork(.current()) else {
                    throw Problem(L10n.t("activation.error.networkChangedCheckTakeover"))
                }
                try await TunnelVerification.assertProxy(port: hadProxy ? port : nil)
            }
            try kernel.finish(id, commit: true)
            startMonitor(item)
            kernel.notice = L10n.t("kernel.notice.activated", candidate.version.description)
            toast(L10n.t("kernel.notice.activatedToast", candidate.version.description))
            if active.revision != nil {
                checkKernelExit(item)
            }
        } catch {
            let cause = error.localizedDescription
            var canRestore = origin.sameNetwork(.current())
            if stopped {
                if tunnel.active { await tunnel.finishRouting() }
                if proxyEnabled {
                    if canRestore {
                        do {
                            token = try proxy.suspendForTunnel(port: port)
                            proxyEnabled = false
                        } catch { canRestore = false }
                    } else if proxy.hasBackup {
                        try? proxy.restore()
                        proxyEnabled = proxy.hasBackup
                    }
                }
                forceStop()
            }
            do {
                try kernel.finish(id, commit: false)
                if stopped {
                    guard canRestore, origin.sameNetwork(.current()) else {
                        throw Problem(L10n.t("activation.error.networkOrProxyOwnershipChanged"))
                    }
                    if wasRunning {
                        try await startChecked(
                            mode: oldMode, selections: choices, proxyToken: token,
                            restoreTunnel: hadTunnel, origin: origin)
                    } else {
                        try await start()
                    }
                }
                kernel.notice = L10n.t("kernel.notice.restoredPrevious", cause)
            } catch {
                kernel.notice = L10n.t("kernel.notice.restoreFailed", cause, error.localizedDescription)
            }
            throw Problem(kernel.notice ?? cause)
        }
    }
}

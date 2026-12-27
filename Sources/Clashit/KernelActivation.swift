import ClashCore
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
                let release = try await updater.latest()
                try Task.checkCancellation()
                guard kernel.state.pending == nil else { return }
                try kernel.checked(release, force: force, now: now)
                if !force, kernel.release != nil { toast("Mihomo \(release.version) 可用，请在设置中升级") }
            } catch {
                if !Task.isCancelled { kernel.notice = "检查更新失败。\(error.localizedDescription)" }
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
                    release = try await updater.latest()
                    try kernel.checked(release, force: true)
                    guard release.version == offered else {
                        kernel.notice = "正式版已变化，请重新确认版本。"
                        return
                    }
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
                    kernel.notice = "下载期间有其他操作正在进行，请稍后重试。"
                    return
                }
                if !hasUnselectedProfiles {
                    let file = try await kernel.store.verifiedURL(candidate)
                    try await preflight(active, executable: file.path)
                }
                try Task.checkCancellation()
                try kernel.stage(candidate)
                kernelChoice = running && !busy && settingsVisible
                kernel.notice = "已下载 \(candidate.version)，下次手动启动时应用。"
                if !settingsVisible {
                    toast("Mihomo \(candidate.version) 已就绪，可在设置中应用")
                }
            } catch {
                kernel.notice = Task.isCancelled ? "已取消下载。" : "未更换内核。\(error.localizedDescription)"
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
                kernel.notice = "本机内核正常，外网连接未确认。可在网络诊断中重试或手动回退。"
                toast("外网连接未确认，已保留当前内核")
            }
        }
    }

    func chooseRollback(_ item: KernelArtifact) {
        guard !busy, !kernel.working else { return }
        do {
            try kernel.stage(item, rollback: true)
            kernel.notice = "已选择 \(item.version)，下次手动启动时应用。"
            kernelChoice = running && settingsVisible
        } catch { kernel.notice = error.localizedDescription }
    }

    func restartWithPendingKernel() {
        guard running, !busy else { return }
        job("正在切换内核") { try await self.applyPendingKernel() }
    }

    // This is the only implicit entry point for a pending update. Internal
    // starts (profile trials, TUN, loopback tests) keep the selected binary.
    func startRequested() async throws {
        guard kernel.managed, kernel.state.pending != nil, !hasUnselectedProfiles else {
            try await kernel.recoverInvalidDownload()
            return try await start()
        }
        try await applyPendingKernel()
    }

    func applyPendingKernel(observation: Duration = .seconds(10)) async throws {
        guard let candidate = kernel.state.pending, kernel.managed, kernel.state.trial == nil,
            trialProfile == nil, canSave, !hasUnselectedProfiles, running || !proxyEnabled
        else { throw Problem("请先完成配置审查并核对系统代理状态。") }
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
        kernel.notice = "正在预检 Mihomo \(candidate.version)…"
        do {
            let file = try await kernel.store.verifiedURL(candidate)
            try await preflight(profile, executable: file.path)
        } catch {
            try kernel.cancelPending()
            kernel.notice = "预检未通过，已保留原版本。\(error.localizedDescription)"
            if !wasRunning { try await start() }
            throw Problem(kernel.notice ?? "预检失败。")
        }
        guard kernel.state.pending == candidate, profile == active, launch?.process === original,
            hadTunnel == tunnel.active, hadProxy == proxyEnabled, origin.sameNetwork(.current()),
            oldMode == mode, wasRunning == running, !hadTunnel || exclusions == tunnel.networks
        else {
            kernel.notice = "网络或配置已变化，已推迟切换。"
            throw Problem("请重新确认后再切换内核。")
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
            kernel.notice = "正在试用 Mihomo \(candidate.version)…"
            if wasRunning {
                try await startChecked(
                    mode: oldMode, selections: choices, proxyToken: token,
                    restoreTunnel: hadTunnel, origin: origin)
            } else {
                try await start()
            }
            guard let item = launch, KernelVersion(version) == candidate.version else {
                throw Problem("控制器报告的内核版本不符。")
            }
            let deadline = ContinuousClock.now + observation
            repeat {
                try await Task.sleep(for: .milliseconds(250))
                guard item.process.isRunning, launch?.process === item.process else {
                    throw Problem("试用内核意外退出。")
                }
            } while ContinuousClock.now < deadline
            let actual = try await item.checkReadiness()
            guard KernelVersion(actual) == candidate.version, launch?.process === item.process,
                item.process.isRunning, hadTunnel == tunnel.active, hadProxy == proxyEnabled
            else {
                throw Problem("内核控制器或接管状态异常。")
            }
            if hadProxy || hadTunnel {
                guard origin.sameNetwork(.current()) else { throw Problem("网络已经变化，请核对接管状态。") }
                try await TunnelVerification.assertProxy(port: hadProxy ? port : nil)
            }
            try kernel.finish(id, commit: true)
            startMonitor(item)
            kernel.notice = "已启用 Mihomo \(candidate.version)。"
            toast("内核已切换到 \(candidate.version)")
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
                        throw Problem("网络或代理归属已变化，未改写网络设置。")
                    }
                    if wasRunning {
                        try await startChecked(
                            mode: oldMode, selections: choices, proxyToken: token,
                            restoreTunnel: hadTunnel, origin: origin)
                    } else {
                        try await start()
                    }
                }
                kernel.notice = "切换未完成，已恢复原版本。\(cause)"
            } catch {
                kernel.notice = "切换失败。\(cause) 恢复未完成。\(error.localizedDescription) 请检查系统代理和 TUN。"
            }
            throw Problem(kernel.notice ?? cause)
        }
    }
}

import ClashCore
import ClashL10n
import Foundation
import TunnelKit

extension Adapter {
    var identity: String { ([name, ip, router] + dns).joined(separator: "|") }
}

extension Client {
    private var currentSelections: [String: String] {
        Dictionary(
            uniqueKeysWithValues: proxies.values.compactMap { entry -> (String, String)? in
                guard entry.type == "Selector", let current = entry.now else { return nil }
                return (entry.name, current)
            })
    }

    func apply(
        _ selected: Profile, consent: DNSAuthorization?, mode desired: Mode, globalNode: String?,
        replacements: [String: String] = [:], reset: Bool = false
    ) {
        guard let id = selected.revision, !busy else { return }
        guard (try? library.proposed(id)) == selected else {
            report(Problem(L10n.t("error.profile.changedRetry")))
            return
        }
        review = nil
        job(L10n.t("activation.job.checking")) {
            do {
                try await self.applyVersion(
                    id, consent: consent, desired: desired, globalNode: globalNode, replacements: replacements,
                    reset: reset)
            } catch {
                self.page = .profiles
                throw error
            }
        }
    }

    // Run -t with the same renderer but a disposable home. No bind, no
    // controller reload, and no mutation of either revision's live cache.
    func preflight(_ profile: Profile, executable: String? = nil) async throws {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file: String
        if let executable { file = executable } else { file = try await kernel.verifiedPath() }
        let cache = PreflightCache(directory: directory, temporary: dir, profile: profile)
        await cache?.seed()
        let item = try await Engine.prepare(
            profile: profile, path: file, directory: dir, port: port, alwaysFindProcess: alwaysFindProcess
        ) { _ in }
        item.stop()
        if tunnel.active { try Configuration.audit(profile, port: port, tunnel: true).requireReady() }
        if let listener = item.audit.listener, launch?.audit.listener?.address != listener.address {
            try listener.checkVacant()
        }
        if let activeListener = launch?.audit.listener,
            item.audit.externalResolvers.contains(activeListener.host + ":" + String(activeListener.port))
        {
            throw Problem(L10n.t("activation.error.externalDNSFromStoppingCore"))
        }
        // Profile DNS reachability is checked with traffic after startup. Keep kernel preflight unchanged.
        if executable != nil, let host = probeTarget.url.host {
            try await item.audit.checkExternalResolvers(host)
        }
        if executable == nil, library.pending.contains(where: { $0.id == profile.revision }) {
            await cache?.saveDownloads()
        }
    }

    func applyVersion(
        _ id: UUID, consent: DNSAuthorization?, desired: Mode, globalNode: String?,
        replacements: [String: String] = [:], reset: Bool = false, automaticTemplate: Bool = false
    ) async throws {
        let previousOperation = operation
        defer { operation = previousOperation }
        cancelExitCheck()
        let before = library
        let previous = library.current
        var p = try library.proposed(id)
        let audit: ConfigurationAudit
        do { audit = try Configuration.audit(p, port: port, tunnel: tunnel.active) } catch {
            recordTemplateFailure(p)
            throw error
        }
        if audit.blocked { try audit.requireReady() }
        if audit.needsConsent {
            guard let consent, consent == audit.listener else {
                throw Problem(L10n.t("activation.error.dnsScopeChanged"))
            }
        }
        if p.template == nil { p.dnsAuthorization = audit.listener }
        if automaticTemplate, probeTarget.url.scheme?.lowercased() != "https" {
            throw Problem(L10n.t("error.exit.httpsRequired"))
        }
        let origin = Adapter.current()
        let wasRunning = running
        let priorTunnel = tunnel.active
        let priorProxy = proxyEnabled
        let priorProcess = launch?.process
        guard !(priorProxy && !wasRunning) else { throw Problem(L10n.t("error.proxy.restoreFirst")) }
        do { try await preflight(p) } catch {
            if let problem = error as? Problem, library == before {
                var next = library
                next.recordPreflightFailure(id, reason: problem.message)
                if next != library { try persist(next) }
                if problem.message == L10n.t("error.engine.validationFailed") && !audit.dynamicResources {
                    recordTemplateFailure(p)
                }
            }
            throw error
        }
        let oldMode = mode
        let selections = currentSelections
        guard before == library, origin.sameNetwork(.current()), priorProcess === launch?.process,
            priorTunnel == tunnel.active, priorProxy == proxyEnabled, wasRunning == running
        else {
            throw Problem(L10n.t("activation.error.networkOrProfileChanged"))
        }
        var state = library
        try state.begin(
            .init(
                revision: id, previous: previous?.revision, running: wasRunning, mode: oldMode.rawValue,
                selections: selections, network: origin.identity, proxy: priorProxy, tunnel: priorTunnel,
                exclusions: tunnel.networks, version: version, baseline: false))
        try persist(state)
        var token = tunnel.previous
        var detached = false
        var oldStopped = false
        do {
            if priorProxy {
                token = try proxy.suspendForTunnel(port: port)
                proxyEnabled = false
                detached = true
            }
            if priorTunnel { await tunnel.finishRouting() }
            if wasRunning { forceStop() }
            oldStopped = true
            trialProfile = p
            operation = L10n.t("state.starting")
            var preferred =
                wasRunning && p.selectionKey == previous?.selectionKey ? selections : library.remembered(p)
            if library.history.contains(where: { $0.revision == id }),
                let historical = library.selections(for: id)
            {
                preferred = historical
            }
            if reset { preferred = [:] } else { preferred.merge(replacements) { _, new in new } }
            if let node = globalNode { preferred["GLOBAL"] = node }
            try await startChecked(
                mode: desired, selections: preferred, proxyToken: token,
                restoreTunnel: priorTunnel, origin: origin)
            // Unattended template updates still require proof before replacing a user's selection.
            let proof: Verification?
            if automaticTemplate {
                operation = L10n.t("activation.job.verifyingExit")
                proof = try await verifyTraffic(origin: origin)
            } else {
                proof = nil
            }
            guard origin.sameNetwork(.current()), running, launch?.process.isRunning == true,
                library.trial?.revision == id,
                tunnel.active == priorTunnel, proxyEnabled == priorProxy
            else { throw Problem(L10n.t("activation.error.takeoverChanged")) }
            var next = library
            if let proof {
                try next.commit(p, verification: proof)
            } else {
                try next.commit(p, mode: desired.rawValue, selections: currentSelections)
            }
            try persist(next)
            trialProfile = nil
            recoveryProblem = nil
            toast(L10n.t("activation.toast.activated", p.displayName))
            if !automaticTemplate { checkExit(id, origin: origin) }
        } catch {
            var cause = (error as? Problem)?.message ?? L10n.t("common.operationFailed")
            if dnsFailureHost != nil && p.template != nil && audit.dynamicResources && p.inheritHosts != true {
                cause += " " + L10n.t("template.probeHint")
            }
            var recovery: String?
            var status = L10n.t("activation.status.notActivated")
            if oldStopped {
                operation = L10n.t("activation.job.checkingRecovery")
                if tunnel.active { await tunnel.finishRouting() }
                if proxyEnabled {
                    if origin.sameNetwork(.current()) {
                        do {
                            token = try proxy.suspendForTunnel(port: port)
                            proxyEnabled = false
                        } catch { recovery = L10n.t("activation.recovery.proxyChanged") }
                    } else if proxy.hasBackup {
                        try? proxy.restore()
                        proxyEnabled = proxy.hasBackup
                    }
                }
                forceStop()
                trialProfile = nil
                if !origin.sameNetwork(.current()) {
                    recovery = L10n.t("activation.recovery.networkChanged")
                } else if wasRunning && previous != nil && recovery == nil {
                    do {
                        try await startChecked(
                            mode: oldMode, selections: selections, proxyToken: token,
                            restoreTunnel: priorTunnel, origin: origin)
                        guard proxyEnabled == priorProxy, tunnel.active == priorTunnel, mode == oldMode else {
                            throw Problem(L10n.t("activation.recovery.takeoverNotRestored"))
                        }
                        status = L10n.t("activation.status.restoredPrevious")
                    } catch {
                        recovery = L10n.t("activation.recovery.previousFailed")
                    }
                } else if wasRunning {
                    recovery = L10n.t("activation.recovery.noBaseline")
                }
            } else if detached {
                do { try resumeProxy(token, adapter: origin) } catch {
                    recovery = L10n.t("activation.recovery.proxyNotRestored")
                }
            } else {
                status = L10n.t("activation.status.notSwitched")
            }
            let attribution =
                !origin.sameNetwork(.current())
                ? L10n.t("activation.attribution.networkChanged")
                : L10n.t("activation.attribution.unverified")
            var next = library
            next.abort("\(attribution) · \(cause)", warning: recovery)
            if let template = p.template, p.selectionKey == previous?.selectionKey,
                template.version > (previous?.template?.version ?? 0),
                cause == L10n.t("activation.error.nodeMissingFromGroup") || cause == L10n.t("template.validation")
            {
                next.skip(template, for: p)
            }
            do { try persist(next) } catch {
                recoveryProblem = L10n.t("activation.error.cannotPersistRecovery")
                throw Problem(recoveryProblem!)
            }
            throw Problem("\(cause) \(recovery ?? status)")
        }
    }

    func startChecked(
        mode desired: Mode, selections: [String: String], proxyToken: SystemProxy.ResumeToken?,
        restoreTunnel: Bool, origin: Adapter
    ) async throws {
        guard origin.sameNetwork(.current()) else { throw Problem(L10n.t("activation.error.networkChanged")) }
        if restoreTunnel {
            try await launchTunnel(mode: desired, exclusions: tunnel.networks, token: proxyToken, adapter: origin)
        } else {
            try await start()
        }
        guard let item = launch, origin.sameNetwork(.current()) else {
            throw Problem(L10n.t("activation.error.coreOrNetworkChanged"))
        }
        for (group, choice) in selections where proxies[group]?.type == "Selector" {
            guard proxies[group]?.all?.contains(choice) == true else {
                if group == "GLOBAL" && desired != .global { continue }
                throw Problem(L10n.t("activation.error.nodeMissingFromGroup"))
            }
            if proxies[group]?.now != choice { try await item.api.select(group: group, name: choice) }
        }
        try await item.api.changeMode(desired)
        try await synchronize(item)
        guard mode == desired else { throw Problem(L10n.t("activation.error.modeNotApplied")) }
        if !restoreTunnel { try resumeProxy(proxyToken, adapter: origin) }
    }

    func cancelExitCheck() {
        exitCheck?.cancel()
        exitCheck = nil
        exitIssue = nil
    }

    func recheck() {
        guard running, !busy, let id = active.revision else { return }
        checkExit(id, origin: .current())
    }

    // The profile is already committed. A late result must never affect another
    // launch, overwrite a newer selection, or enter activation recovery.
    private func checkExit(_ id: UUID, origin: Adapter) {
        cancelExitCheck()
        guard let item = launch else { return }
        let target = probeTarget
        let expectedMode = mode
        let selections = currentSelections
        let hadProxy = proxyEnabled
        let hadTunnel = tunnel.active
        exitCheck = Task {
            defer { if !Task.isCancelled { exitCheck = nil } }
            let result: Result<Verification, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await verifyTraffic(origin: origin))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, !busy, item.process === launch?.process, item.process.isRunning,
                library.current?.revision == id, library.trial == nil, origin.sameNetwork(.current()),
                probeTarget == target, mode == expectedMode, currentSelections == selections,
                proxyEnabled == hadProxy, tunnel.active == hadTunnel
            else { return }
            switch result {
            case .success(let proof):
                do {
                    var db = library
                    try db.rechecked(id, proof: proof)
                    try persist(db)
                    toast(L10n.t("activation.toast.exitVerified"))
                } catch { report(error) }
            case .failure(let error):
                var reason = (error as? Problem)?.message ?? L10n.t("activation.error.exitVerifyFailed")
                if dnsFailureHost != nil, active.template != nil, item.audit.dynamicResources,
                    active.inheritHosts != true
                {
                    reason += " " + L10n.t("template.probeHint")
                }
                exitIssue = reason
                append("level=warning msg=\"\(reason)\"")
                toast(L10n.t("activation.toast.exitUnverified"))
            }
        }
    }

    // Keep the transport error. A simultaneous provider fetch may have used the
    // same node, so report the handshake as an observation, not proof of the route.
    func sawRealityFailure(since start: Date, profile: OfflineProfile) -> Bool {
        guard profile.providerNames.isEmpty, profile.servers.count == 1,
            let server = profile.servers.values.first, !server.isEmpty
        else { return false }
        return logs.reversed().prefix { $0.date >= start }.contains { entry in
            entry.text.contains("error: \(server):") && entry.text.contains("connect error:")
                && ProbeFailure.classify(Problem(entry.text)) == .reality
        }
    }

    func verifyTraffic(origin: Adapter) async throws -> Verification {
        guard let item = launch, let targetHost = probeTarget.url.host else {
            throw Problem(L10n.t("activation.error.coreNotReady"))
        }
        guard probeTarget.url.scheme?.lowercased() == "https" else {
            throw Problem(L10n.t("error.exit.httpsRequired"))
        }
        let snapshot = try OfflineProfile(active)
        if let template = active.template {
            guard template.groups.allSatisfy({ proxies[$0.name]?.all?.isEmpty == false }),
                rules.count == snapshot.rules.count,
                rules.last?.proxy == template.groups.first(where: { $0.kind == .final })?.name
            else { throw Problem(L10n.t("template.validation")) }
        }
        let needsProxy = !snapshot.servers.isEmpty || !snapshot.providerNames.isEmpty
        if needsProxy && mode == .direct { throw Problem(L10n.t("activation.error.directCannotVerifyProxy")) }
        var checks = ["Mihomo \(version) · \(mode.title) · 127.0.0.1:\(port)"]
        var paths: [ExitProof.Path] = [.http, .socks]
        if proxyEnabled {
            try await TunnelVerification.assertProxy(port: port)
            paths.append(.system)
        }
        if tunnel.active {
            try await TunnelVerification.assertProxy(port: nil)
            let sample = try NetworkPrefix.samplePublicHost(excluding: tunnel.networks)
            let external = try await TunnelVerification.route(sample.host, ipv6: sample.ipv6)
            let lan = try await TunnelVerification.route(origin.router.isEmpty ? "192.168.8.1" : origin.router)
            guard external.hasPrefix("utun"), lan == origin.name else {
                throw Problem(L10n.t("activation.error.tunRoutingCheckFailed"))
            }
            checks.append(L10n.t("activation.check.tunRouting"))
            if active.template != nil {
                try await item.audit.checkTunnelDNS(destination: sample.host, domain: "www.gstatic.com")
                checks.append(L10n.t("template.dnsChecked"))
            }
            paths.append(.tun)
        }
        var tested = Set<String>()
        let probe = probeTarget
        let expectedMode = mode
        for path in paths {
            let start = Date()
            for attempt in 1...3 {
                try Task.checkCancellation()
                guard origin.sameNetwork(.current()), item.process === launch?.process, item.process.isRunning
                else {
                    throw Problem(L10n.t("activation.error.abortedChanged"))
                }
                do {
                    let sample = try await ExitProof.verify(
                        path, item: item, target: probe, mode: expectedMode,
                        proxies: proxies, requireProxy: needsProxy)
                    if !tested.contains(sample.node) {
                        let server = snapshot.usesIPAddress(sample.node) ? nil : snapshot.servers[sample.node]
                        try await item.audit.checkDNS(target: targetHost, server: server, sample: sample)
                        if sample.checkedPeer { checks.append(L10n.t("activation.check.dnsPeerMatch")) }
                        tested.insert(sample.node)
                    }
                    let ordinal =
                        snapshot.servers.keys.sorted().firstIndex(of: sample.node).map { " #\($0+1)" } ?? ""
                    let route =
                        needsProxy
                        ? L10n.t("activation.check.proxyNode") + ordinal : L10n.t("activation.check.directProfile")
                    checks.append("\(path.title) · HTTPS · \(route)" + (sample.rule.map { " · " + $0 } ?? ""))
                    break
                } catch {
                    if attempt == 3 {
                        if let problem = error as? Problem,
                            problem.message == L10n.t("error.exit.connectionIncomplete", path.title),
                            sawRealityFailure(since: start, profile: snapshot)
                        {
                            throw Problem(problem.message + " " + L10n.t("activation.error.realityObserved"))
                        }
                        throw error
                    }
                    try await Task.sleep(for: .milliseconds(300))
                }
            }
        }
        if paths.contains(.system) {
            guard proxy.hasBackup, proxyEnabled else {
                throw Problem(L10n.t("activation.error.proxyOwnershipChanged"))
            }
            try await TunnelVerification.assertProxy(port: port)
        }
        if paths.contains(.tun) {
            guard tunnel.active else { throw Problem(L10n.t("activation.error.tunClosed")) }
            try await TunnelVerification.assertProxy(port: nil)
        }
        try await item.checkListener()
        if let dns = item.audit.listener { checks.append(L10n.t("activation.check.dnsOwnership", dns.address)) }
        guard probeTarget == probe, expectedMode == mode, item.process === launch?.process,
            origin.sameNetwork(.current()), try await item.api.mode() == expectedMode
        else {
            throw Problem(L10n.t("activation.error.changedDuringVerify"))
        }
        return Verification(
            checks: checks, network: origin.identity, mode: mode.rawValue,
            selections: currentSelections)
    }
}

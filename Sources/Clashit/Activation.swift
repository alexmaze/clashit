import ClashCore
import Foundation
import TunnelKit

extension Adapter {
    var identity: String { ([name, ip, router] + dns).joined(separator: "|") }
}

extension Client {
    func apply(_ selected: Profile, consent: DNSAuthorization?, mode desired: Mode, globalNode: String?) {
        guard let id = selected.revision, !busy else { return }
        review = nil
        job("检查配置与网络") {
            do { try await self.applyVersion(id, consent: consent, desired: desired, globalNode: globalNode) } catch
            {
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
        let item = try await Engine.prepare(profile: profile, path: file, directory: dir, port: port) { _ in }
        item.stop()
        if tunnel.active { try Configuration.audit(profile, port: port, tunnel: true).requireReady() }
        if let listener = item.audit.listener, launch?.audit.listener?.address != listener.address {
            try listener.checkVacant()
        }
        if let activeListener = launch?.audit.listener,
            item.audit.externalResolvers.contains(activeListener.host + ":" + String(activeListener.port))
        {
            throw Problem("新版的外部 DNS 依赖由将要停止的内核提供，无法保持解析。")
        }
        if let host = probeTarget.url.host { try await item.audit.checkExternalResolvers(host) }
    }

    func applyVersion(_ id: UUID, consent: DNSAuthorization?, desired: Mode, globalNode: String?) async throws {
        let before = library
        let previous = library.current
        var p = try library.proposed(id)
        let audit = try Configuration.audit(p, port: port, tunnel: tunnel.active)
        if audit.blocked { try audit.requireReady() }
        if audit.needsConsent {
            guard let consent, consent == audit.listener else { throw Problem("本机 DNS 授权范围已变化。") }
        }
        p.dnsAuthorization = audit.listener
        guard probeTarget.url.scheme?.lowercased() == "https" else { throw Problem("请先在网络诊断中设置 HTTPS 测速地址。") }
        let origin = Adapter.current()
        let wasRunning = running
        let priorTunnel = tunnel.active
        let priorProxy = proxyEnabled
        let priorProcess = launch?.process
        guard !(priorProxy && !wasRunning) else { throw Problem("请先恢复上次的系统代理。") }
        try await preflight(p)
        let oldMode = mode
        let selections = Dictionary(
            uniqueKeysWithValues: proxies.values.compactMap { entry -> (String, String)? in
                guard entry.type == "Selector", let current = entry.now else { return nil }
                return (entry.name, current)
            })
        var baseline = false
        if wasRunning, previous != nil, let item = launch {
            baseline =
                (try? await ExitProof.verify(
                    .http, item: item, target: probeTarget, mode: oldMode,
                    proxies: proxies, requireProxy: true)) != nil
        }
        guard before == library, origin.sameNetwork(.current()), priorProcess === launch?.process,
            priorTunnel == tunnel.active, priorProxy == proxyEnabled, wasRunning == running
        else {
            throw Problem("预检期间网络或配置已变化，未切换。")
        }
        var state = library
        try state.begin(
            .init(
                revision: id, previous: previous?.revision, running: wasRunning, mode: oldMode.rawValue,
                selections: selections, network: origin.identity, proxy: priorProxy, tunnel: priorTunnel,
                exclusions: tunnel.networks, version: version, baseline: baseline))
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
            operation = "验证实际出口"
            var preferred = p.id == previous?.id ? selections : [:]
            if globalNode != nil && desired == .global { preferred.removeAll() }
            if let node = globalNode { preferred["GLOBAL"] = node }
            try await startChecked(
                mode: desired, selections: preferred, proxyToken: token,
                restoreTunnel: priorTunnel, origin: origin)
            let proof = try await verifyTraffic(origin: origin)
            guard origin.sameNetwork(.current()), running, library.trial?.revision == id,
                tunnel.active == priorTunnel, proxyEnabled == priorProxy
            else { throw Problem("接管状态已变化。") }
            var next = library
            try next.commit(p, verification: proof)
            try persist(next)
            trialProfile = nil
            recoveryProblem = nil
            toast("已验证并启用「\(p.name)」")
        } catch {
            let cause = (error as? Problem)?.message ?? "未能完成实际出口验证。"
            let nodeDNSFailure = dnsFailureHost != nil
            var recovery: String?
            var status = "未启用"
            if oldStopped {
                operation = "核对恢复状态"
                if tunnel.active { await tunnel.finishRouting() }
                if proxyEnabled {
                    if origin.sameNetwork(.current()) {
                        do {
                            token = try proxy.suspendForTunnel(port: port)
                            proxyEnabled = false
                        } catch { recovery = "系统代理已变化，未覆盖当前设置。" }
                    } else if proxy.hasBackup {
                        try? proxy.restore()
                        proxyEnabled = proxy.hasBackup
                    }
                }
                forceStop()
                trialProfile = nil
                if !origin.sameNetwork(.current()) {
                    recovery = "网络已变化，未重写网络设置。请核对当前系统代理和 TUN。"
                } else if wasRunning && previous != nil && recovery == nil {
                    do {
                        try await startChecked(
                            mode: oldMode, selections: selections, proxyToken: token,
                            restoreTunnel: priorTunnel, origin: origin)
                        _ = try await verifyTraffic(origin: origin)
                        guard proxyEnabled == priorProxy, tunnel.active == priorTunnel, mode == oldMode else {
                            throw Problem("接管方式未恢复。")
                        }
                        status = "已恢复原版本并复核"
                    } catch {
                        recovery = "原版本恢复未通过。请检查网络、原节点和接管状态后重新验证。"
                    }
                } else if wasRunning {
                    recovery = "没有经验证的恢复点。已停止本次试用，请重新审查。"
                }
            } else if detached {
                do { try resumeProxy(token, adapter: origin) } catch { recovery = "系统代理未恢复，请检查网络设置。" }
            } else {
                status = "未切换"
            }
            let attribution =
                !origin.sameNetwork(.current()) ? "网络变化，未验证" : (baseline && nodeDNSFailure ? "节点解析失败" : "未验证")
            var next = library
            next.abort("\(attribution) · \(cause)", warning: recovery)
            do { try persist(next) } catch {
                recoveryProblem = "无法保存恢复状态。上次提交仍有效，请检查磁盘空间和钥匙串并重启。"
                throw Problem(recoveryProblem!)
            }
            throw Problem("\(cause) \(recovery ?? status)")
        }
    }

    func startChecked(
        mode desired: Mode, selections: [String: String], proxyToken: SystemProxy.ResumeToken?,
        restoreTunnel: Bool, origin: Adapter
    ) async throws {
        guard origin.sameNetwork(.current()) else { throw Problem("网络已变化。") }
        if restoreTunnel {
            try await launchTunnel(mode: desired, exclusions: tunnel.networks, token: proxyToken, adapter: origin)
        } else {
            try await start()
        }
        guard let item = launch, origin.sameNetwork(.current()) else { throw Problem("内核或网络状态已变化。") }
        for (group, choice) in selections where proxies[group]?.type == "Selector" {
            guard proxies[group]?.all?.contains(choice) == true else {
                if group == "GLOBAL" && desired != .global { continue }
                throw Problem("先前所选节点已不在策略组中，未自动改走其他出口。")
            }
            if proxies[group]?.now != choice { try await item.api.select(group: group, name: choice) }
        }
        try await item.api.changeMode(desired)
        try await synchronize(item)
        guard mode == desired else { throw Problem("运行模式未生效。") }
        if !restoreTunnel { try resumeProxy(proxyToken, adapter: origin) }
    }

    func recheck() {
        guard running, !busy, let id = active.revision else { return }
        job("复核当前接管与出口") {
            let proof = try await self.verifyTraffic(origin: .current())
            var db = self.library
            try db.rechecked(id, proof: proof)
            try self.persist(db)
            self.toast("当前出口验证通过")
        }
    }

    func verifyTraffic(origin: Adapter) async throws -> Verification {
        guard let item = launch, let targetHost = probeTarget.url.host else { throw Problem("内核尚未就绪。") }
        let snapshot = try OfflineProfile(active)
        let needsProxy = !snapshot.servers.isEmpty || !snapshot.providerNames.isEmpty
        if needsProxy && mode == .direct { throw Problem("直连无法验证代理，请选择规则或全局模式。") }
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
            guard external.hasPrefix("utun"), lan == origin.name else { throw Problem("公网路由或局域网绕过未通过。") }
            checks.append("TUN 公网路由与局域网绕过")
            paths.append(.tun)
        }
        var tested = Set<String>()
        let probe = probeTarget
        let expectedMode = mode
        for path in paths {
            for attempt in 1...3 {
                try Task.checkCancellation()
                guard origin.sameNetwork(.current()), item.process === launch?.process, item.process.isRunning
                else {
                    throw Problem("网络或内核已变化，验证中止。")
                }
                do {
                    let sample = try await ExitProof.verify(
                        path, item: item, target: probe, mode: expectedMode,
                        proxies: proxies, requireProxy: needsProxy)
                    if !tested.contains(sample.node) {
                        let server = snapshot.usesIPAddress(sample.node) ? nil : snapshot.servers[sample.node]
                        try await item.audit.checkDNS(target: targetHost, server: server, sample: sample)
                        if sample.checkedPeer { checks.append("节点拨号与本机 DNS 应答相符") }
                        tested.insert(sample.node)
                    }
                    let ordinal =
                        snapshot.servers.keys.sorted().firstIndex(of: sample.node).map { " #\($0+1)" } ?? ""
                    let route = needsProxy ? "代理节点" + ordinal : "直连配置"
                    checks.append("\(path.rawValue) · HTTPS · \(route)" + (sample.rule.map { " · " + $0 } ?? ""))
                    break
                } catch {
                    if attempt == 3 { throw error }
                    try await Task.sleep(for: .milliseconds(300))
                }
            }
        }
        if paths.contains(.system) {
            guard proxy.hasBackup, proxyEnabled else { throw Problem("系统代理归属已变化。") }
            try await TunnelVerification.assertProxy(port: port)
        }
        if paths.contains(.tun) {
            guard tunnel.active else { throw Problem("TUN 已关闭。") }
            try await TunnelVerification.assertProxy(port: nil)
        }
        try await item.checkListener()
        if let dns = item.audit.listener { checks.append("DNS \(dns.address) · TCP / UDP 归属与应答") }
        guard probeTarget == probe, expectedMode == mode, item.process === launch?.process,
            origin.sameNetwork(.current()), try await item.api.mode() == expectedMode
        else {
            throw Problem("验证期间网络或模式已变化。")
        }
        let choices = proxies.values.compactMap { item -> (String, String)? in
            guard item.type == "Selector", let current = item.now else { return nil }
            return (item.name, current)
        }
        return Verification(
            checks: checks, network: origin.identity, mode: mode.rawValue,
            selections: Dictionary(uniqueKeysWithValues: choices))
    }
}

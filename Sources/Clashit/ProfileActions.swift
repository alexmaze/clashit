import AppKit
import ClashCore
import UniformTypeIdentifiers

extension Client {
    func prepare(_ profile: Profile, tunnelHandle: FileHandle? = nil) async throws -> Engine.Launch {
        try await Engine.prepare(
            profile: profile, path: try await kernel.verifiedPath(), directory: directory, port: port, tunnelHandle: tunnelHandle
        ) {
            [weak self] text in
            Task { @MainActor in self?.append(text) }
        }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.yaml]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { importFile(url) }
    }

    func importFile(_ url: URL) {
        guard url.isFileURL else { return }
        do {
            let source = try SubscriptionLoader.read(url)
            install(Profile(name: url.deletingPathExtension().lastPathComponent, yaml: source))
        } catch { report(error) }
    }

    func persist(_ next: ProfileLibrary) throws {
        guard canSave else { throw Problem("配置库不可读，已阻止覆盖。请检查钥匙串。") }
        let stale = library.revisions.subtracting(next.revisions)
        try store.saveLibrary(next)
        library = next
        for revision in stale {
            let cache = directory.appendingPathComponent("revisions").appendingPathComponent(revision.uuidString)
            if FileManager.default.fileExists(atPath: cache.path),
                cache.resolvingSymlinksInPath().path.hasPrefix(
                    directory.resolvingSymlinksInPath().path + "/revisions/")
            {
                do { try FileManager.default.removeItem(at: cache) } catch {
                    recoveryProblem = "旧版本缓存未能清理，请检查配置库目录权限。"
                }
            }
        }
    }

    func subscribe(_ url: URL, replacing old: Profile? = nil) {
        job("正在同步订阅") { try await self.download(url, replacing: old, manual: true) }
    }

    func download(_ url: URL, replacing old: Profile?, manual: Bool) async throws {
        let prior =
            old ?? profiles.first { $0.subscription == url }
            ?? library.pending.first { $0.profile.subscription == url }?.profile
        var next = library
        if let prior {
            guard !next.full(prior.id) else { throw Problem("已有 3 份待处理版本，清理后可继续下载。") }
            next.attempts[prior.id] = Date()
            try persist(next)
        }
        let fresh: Profile
        do { fresh = try await SubscriptionLoader.fetch(url, replacing: prior) } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem("未收到可用的订阅原文，当前版本未变。请稍后重试。")
        }
        guard library == next else { throw Problem("下载期间配置已变，结果未采用。") }
        try await stage(fresh, downloaded: true, manual: manual)
    }

    func install(_ profile: Profile) {
        job("正在检查原文") { try await self.stage(profile, downloaded: false, manual: true) }
    }

    func stage(_ profile: Profile, downloaded: Bool, manual: Bool) async throws {
        let snapshot = library
        try await Task.detached { try Configuration.checkSource(profile.yaml) }.value
        guard snapshot == library else { throw Problem("配置已变化，请重试。") }
        var next = library
        let id = try next.stage(profile, downloadedAt: downloaded ? Date() : nil)
        try persist(next)
        guard manual else { return }
        composer = nil
        ruleTarget = nil
        showSubscription = false
        page = .profiles
        if let id {
            review = try library.proposed(id)
        } else {
            toast("配置内容未变化，当前连接保持不变")
        }
    }

    func activate(_ profile: Profile) {
        guard !busy, let revision = profile.revision else { return }
        do {
            page = .profiles
            review = try library.proposed(revision)
        } catch { report(error) }
    }

    func discard(_ item: Candidate) {
        guard !busy else { return }
        var next = library
        next.discard(item.id)
        do { try persist(next) } catch { report(error) }
    }

    func revoke(_ profile: Profile) {
        guard !busy, !(running && active.id == profile.id) else { return }
        var next = library
        next.revoke(profile.id)
        do {
            try persist(next)
            review = nil
            toast("已撤销该配置的监听授权")
        } catch { report(error) }
    }

    func delete(_ profile: Profile) {
        guard !busy, !(running && active.id == profile.id) else { return }
        var next = library
        next.remove(profile.id)
        do {
            try persist(next)
            toast("已移除配置")
        } catch { report(error) }
    }

    func editRules(_ newRules: [String]) {
        var profile = active
        profile.overrides = newRules
        install(profile)
    }

    func schedule(_ profile: Profile, hours: Int) {
        guard !busy else { return }
        var next = library
        next.schedule(profile.id, hours: hours == 0 ? nil : hours)
        do { try persist(next) } catch { report(error) }
    }

    func rename(_ profile: Profile, to name: String) {
        guard !busy else { return }
        var next = library
        do {
            try next.rename(profile.id, to: name)
            try persist(next)
            toast("已重命名为「\(name.trimmingCharacters(in: .whitespacesAndNewlines))」")
        } catch { report(error) }
    }

    func updateSubscriptionURL(_ profile: Profile, to url: URL) {
        guard !busy else { return }
        var updated = profile
        updated.subscription = url
        subscribe(url, replacing: updated)
    }

    func checkSubscriptions(now: Date = .now) {
        guard canSave, !busy, composer == nil, review == nil, ruleTarget == nil, !showSubscription, !palette,
            let item = profiles.first(where: { p in
                guard !library.full(p.id) else { return false }
                var copy = p
                copy.updated = library.downloaded[p.id] ?? p.updated
                return copy.dueForRefresh(at: now, lastAttempt: library.attempts[p.id])
            }), let url = item.subscription
        else { return }
        job("同步订阅") {
            do { try await self.download(url, replacing: item, manual: false) } catch {
                self.append("level=warning msg=\"订阅同步未完成，原有版本已保留。\"")
            }
        }
    }
}

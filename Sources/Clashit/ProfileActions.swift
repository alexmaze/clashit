import AppKit
import ClashCore
import ClashL10n
import UniformTypeIdentifiers

extension Client {
    func prepare(_ profile: Profile, tunnelHandle: FileHandle? = nil) async throws -> Engine.Launch {
        try await Engine.prepare(
            profile: profile, path: try await kernel.verifiedPath(), directory: directory, port: port,
            tunnelHandle: tunnelHandle, alwaysFindProcess: alwaysFindProcess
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
        guard canSave else { throw Problem(L10n.t("error.profile.libraryUnreadable")) }
        let stale = library.revisions.subtracting(next.revisions)
        try store.saveLibrary(next)
        library = next
        if !stale.isEmpty {
            Task {
                do { try await ruleResources.store.remove(stale) } catch {
                    recoveryProblem = L10n.t("error.profile.staleCacheCleanup")
                }
            }
        }
        for revision in stale {
            try? ResourceStaging(directory: directory, revision: revision).discard()
            resourceUpdates.pending[revision] = nil
            let cache = directory.appendingPathComponent("revisions").appendingPathComponent(revision.uuidString)
            if FileManager.default.fileExists(atPath: cache.path),
                cache.resolvingSymlinksInPath().path.hasPrefix(
                    directory.resolvingSymlinksInPath().path + "/revisions/")
            {
                do { try FileManager.default.removeItem(at: cache) } catch {
                    recoveryProblem = L10n.t("error.profile.staleCacheCleanup")
                }
            }
        }
    }

    func subscribe(_ url: URL, replacing old: Profile? = nil) {
        job(L10n.t("providers.job.update")) {
            self.updatingProfile = old?.id
            defer { self.updatingProfile = nil }
            try await self.download(url, replacing: old, manual: true)
        }
    }

    func download(_ url: URL, replacing old: Profile?, manual: Bool) async throws {
        let prior =
            old ?? profiles.first { $0.subscription == url }
            ?? library.pending.first { $0.profile.subscription == url }?.profile
        var next = library
        if let prior {
            guard !next.full(prior.id) else { throw Problem(L10n.t("error.profile.pendingFull")) }
            next.attempts[prior.id] = Date()
            try persist(next)
        }
        let fresh: Profile
        do {
            fresh = try await SubscriptionLoader.fetch(url, replacing: prior)
        } catch {
            let problem = error as? Problem ?? Problem(L10n.t("error.profile.downloadUnavailable"))
            guard manual, let old else { throw problem }
            reportInline(problem, source: .subscription(old.id))
            return
        }
        if let prior { resolve(.subscription(prior.id)) }
        guard library == next else { throw Problem(L10n.t("error.profile.changedDuringDownload")) }
        try await stage(fresh, downloaded: true, manual: manual)
    }

    func install(_ profile: Profile) {
        job(L10n.t("activation.job.checking")) { try await self.stage(profile, downloaded: false, manual: true) }
    }

    func stage(_ profile: Profile, downloaded: Bool, manual: Bool) async throws {
        let snapshot = library
        try await Task.detached { try Configuration.checkSource(profile.yaml) }.value
        guard snapshot == library else { throw Problem(L10n.t("error.profile.changedRetry")) }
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
            toast(L10n.t("error.profile.noChangesToast"))
        }
    }

    func activate(_ profile: Profile, retry: Bool = false) {
        guard !busy, let revision = profile.revision else { return }
        do {
            page = .profiles
            if profiles.contains(profile), library.following(profile, retry: retry) != profile {
                var db = library
                let target = library.following(profile, retry: retry)
                let staged = try db.stageUpdate(target)
                try persist(db)
                review = try library.proposed(staged ?? revision)
            } else {
                review = try library.proposed(revision)
            }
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
            toast(L10n.t("error.profile.revokedToast"))
        } catch { report(error) }
    }

    func delete(_ profile: Profile) {
        guard !busy, !(running && active.id == profile.id) else { return }
        var next = library
        next.remove(profile.id)
        do {
            try persist(next)
            toast(L10n.t("error.profile.deletedToast"))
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
            toast(L10n.t("error.profile.renamedToast", name.trimmingCharacters(in: .whitespacesAndNewlines)))
        } catch { report(error) }
    }

    func updateSubscriptionURL(_ profile: Profile, to url: URL) {
        guard !busy else { return }
        var updated = profile
        updated.subscription = url
        subscribe(url, replacing: updated)
    }

    func checkSubscriptions(now: Date = .now) {
        guard canSave, !busy, composer == nil, review == nil, ruleTarget == nil, !showSubscription,
            let item = profiles.first(where: { p in
                guard !library.full(p.id) else { return false }
                var copy = p
                copy.updated = library.downloaded[p.id] ?? p.updated
                return copy.dueForRefresh(at: now, lastAttempt: library.attempts[p.id])
            }), let url = item.subscription
        else { return }
        job(L10n.t("providers.job.update")) {
            do { try await self.download(url, replacing: item, manual: false) } catch {
                self.append("level=warning msg=\"\(L10n.t("error.profile.syncFailedLog"))\"")
            }
        }
    }
}

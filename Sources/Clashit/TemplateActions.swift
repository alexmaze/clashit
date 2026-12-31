import ClashCore
import ClashL10n
import Foundation

extension Client {
    func reviewMode(_ source: Profile, template: RuleTemplate?, inheritHosts: Bool) throws -> Profile {
        guard !busy else { throw Problem(L10n.t("error.profile.switching")) }
        var db = library
        let candidate = try db.stageMode(source, template: template, inheritHosts: inheritHosts)
        try persist(db)
        return candidate
    }

    func publish(_ template: RuleTemplate, apply: Bool) throws {
        guard !busy else { throw Problem(L10n.t("error.profile.switching")) }
        var db = library
        try db.publish(template)
        try persist(db)
        if apply && active.template?.id == template.id {
            activate(active, retry: true)
        } else {
            toast(L10n.t("template.saved"))
        }
    }

    func addSharedRule(_ line: String) {
        do {
            guard var target = library.templates.first(where: { $0.id == active.template?.id }) else {
                throw Problem(L10n.t("error.profile.changedRetry"))
            }
            target.rules.removeAll { $0.line == line }
            target.rules.insert(try SharedRule(line: line), at: 0)
            try publish(target, apply: true)
            ruleTarget = nil
        } catch { report(error) }
    }

    func checkRulePacks(now: Date = .now) {
        guard canSave, !busy, review == nil, ruleTarget == nil, composer == nil, !editingTemplates,
            let draft = library.templates.first(where: { t in
                t.updateHours > 0 && profiles.contains(where: { $0.template?.id == t.id })
                    && t.feeds.contains { !t.disabled.contains($0) }
                    && now.timeIntervalSince(library.feedChecks?[t.id] ?? .distantPast) >= Double(t.updateHours)
                        * 3600
            })
        else { return }
        refreshPacks(draft)
    }

    func refreshPacks(
        _ draft: RuleTemplate,
        download: @escaping @Sendable (String) async throws -> RulePack = RulePack.download
    ) {
        guard refreshingTemplate == nil, !busy, !draft.readOnly, library.templates.contains(draft) else { return }
        refreshingTemplate = draft.id
        Task {
            defer { refreshingTemplate = nil }
            let results = await withTaskGroup(of: (String, RulePack?).self) { group in
                for key in draft.feeds where !draft.disabled.contains(key) {
                    group.addTask { (key, try? await download(key)) }
                }
                var values = [(String, RulePack?)]()
                for await value in group { values.append(value) }
                return values
            }
            guard !busy, library.templates.contains(draft), review == nil, ruleTarget == nil else { return }
            do { try savePacks(draft, results: results) } catch { report(error) }
        }
    }

    func savePacks(_ draft: RuleTemplate, results: [(String, RulePack?)]) throws {
        guard library.templates.contains(draft), !draft.readOnly else { throw Problem(L10n.t("geo.changed")) }
        var updated = draft
        var failed = [String]()
        for (key, pack) in results {
            guard let pack, (try? updated.update(key, with: pack)) != nil else {
                failed.append(key)
                continue
            }
        }
        var db = library
        if db.feedChecks == nil { db.feedChecks = [:] }
        if db.feedFailures == nil { db.feedFailures = [:] }
        db.feedChecks?[draft.id] = Date()
        db.feedFailures?[draft.id] = failed.sorted()
        try db.publish(updated)
        // A new snapshot changes the revision and its file providers.
        // Keep the live home intact until activation.
        try persist(db)
        toast(
            !failed.isEmpty
                ? L10n.t("resources.failed", L10n.listJoin(failed.sorted()))
                : (updated == draft ? L10n.t("error.profile.noChangesToast") : L10n.t("template.saved")))
    }

    func startFollowingTemplate() async throws {
        let previous = active
        let target = library.following(previous)
        guard target != previous, !proxyEnabled, library.warning == nil else {
            return try await start()
        }
        var db = library
        guard let revision = try? db.stageUpdate(target) else { return try await start() }
        try persist(db)
        let desired =
            previous.revision.flatMap { library.mode(for: $0) }.flatMap(Mode.init(rawValue:)) ?? .rule
        do {
            try await applyVersion(
                revision, consent: nil, desired: desired, globalNode: nil, automaticTemplate: true)
        } catch {
            if !running, library.trial == nil, active.revision == previous.revision, library.warning == nil {
                try await start()
                report(error)
                return
            }
            throw error
        }
    }

    func recordTemplateFailure(_ p: Profile) {
        guard let template = p.template,
            library.verified.contains(where: {
                $0.selectionKey == p.selectionKey && ($0.template?.version ?? 0) < template.version
            })
        else { return }
        var db = library
        db.skip(template, for: p)
        do { try persist(db) } catch { report(error) }
    }
}

extension Client {
    func ruleSource(_ row: RouteRule) -> String {
        let count = active.overrides?.count ?? 0
        if row.index < count { return L10n.t("template.only", active.displayName) }
        guard let template = active.template else { return L10n.t("template.full") }
        if row.index < count + template.rules.filter(\.enabled).count { return template.title }
        if row.payload.hasPrefix("clashit-") { return L10n.t("template.sourcePack") }
        return L10n.t("template.seeds")
    }
}

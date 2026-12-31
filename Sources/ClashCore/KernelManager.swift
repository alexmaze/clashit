import ClashL10n
import Foundation
import Observation

@MainActor @Observable public final class KernelManager {
    public let store: KernelStore
    public private(set) var state: KernelState
    public private(set) var readOnly = false
    public var notice: String?
    public private(set) var release: KernelRelease?
    public var offered: KernelVersion? {
        guard managed, state.pending == nil else { return nil }
        if let release { return release.version }
        guard let version = state.lastOffered, version > state.current.version,
            state.mutedThrough.map({ version > $0 }) ?? true
        else { return nil }
        return version
    }
    public var checking = false
    public var progress: Double?
    public var working: Bool { checking || progress != nil }
    public var managed: Bool { state.source == .managed }
    public var selected: KernelArtifact { state.trial?.to ?? state.current }
    public var path: String { managed ? store.url(for: selected).path : state.externalPath }
    public var alternatives: [KernelArtifact] {
        var options: [KernelArtifact] = []
        for item in [state.previous, store.bundled].compactMap({ $0 })
        where item != state.current && store.available(item) && !options.contains(item) {
            options.append(item)
        }
        return options
    }

    public init(store: KernelStore, legacyPath: String? = nil) {
        self.store = store
        state = KernelState(externalPath: legacyPath ?? Engine.defaultPath, current: store.bundled)
        do {
            let saved = try store.read()
            var next = saved ?? state
            if let trial = next.trial {
                next.current = trial.from
                next.trial = nil
                next.pending = nil
                next.pendingRollback = false
                notice = L10n.t("kernel.notice.trialInterrupted")
            }
            if !store.available(next.current) {
                let wasBundled = next.current.bundled
                next.current = next.previous.flatMap { store.available($0) ? $0 : nil } ?? store.bundled
                if wasBundled { next.current = store.bundled }
                if !wasBundled { notice = L10n.t("kernel.notice.recoveredFallback") }
            }
            if let previous = next.previous, !store.available(previous) || previous == next.current {
                next.previous = nil
            }
            if let pending = next.pending,
                !store.available(pending) || pending == next.current
                    || (!next.pendingRollback && pending.version <= next.current.version)
            {
                next.pending = nil
                next.pendingRollback = false
                notice = L10n.t("kernel.notice.pendingInvalidated")
            }
            if saved != next { try store.save(next) }
            state = next
            if let saved { clean(saved.artifacts) }
        } catch {
            readOnly = true
            notice = L10n.t("kernel.notice.readOnly", error.localizedDescription)
        }
    }

    private func clean(_ items: Set<KernelArtifact>) {
        let kept = Set(state.artifacts.compactMap(\.downloadID))
        for item in items {
            guard let id = item.downloadID, !kept.contains(id) else { continue }
            let external = URL(fileURLWithPath: state.externalPath).resolvingSymlinksInPath()
            if external.path != store.url(for: item).path { store.remove(item) }
        }
    }

    private func change(_ edit: (inout KernelState) -> Void) throws {
        guard !readOnly else { throw Problem(L10n.t("error.kernel.readOnly")) }
        var next = state
        edit(&next)
        try store.save(next)
        let old = state
        state = next
        clean(old.artifacts)
    }

    public func select(_ source: KernelState.Source, externalPath: String? = nil) throws {
        guard !working, state.trial == nil else { throw Problem(L10n.t("error.kernel.busy")) }
        try change {
            $0.source = source
            if let externalPath { $0.externalPath = externalPath }
        }
        release = nil
        notice = nil
    }

    public func verifiedPath() async throws -> String {
        guard managed else { return state.externalPath }
        let item = selected
        let file = try await store.verifiedURL(item)
        guard managed, selected == item else { throw Problem(L10n.t("error.kernel.changedRetry")) }
        return file.path
    }

    // Only an idle, explicit launch can replace a damaged download.
    public func recoverInvalidDownload() async throws {
        guard managed, !state.current.bundled, state.trial == nil else { return }
        let current = state.current
        do { _ = try await store.verifiedURL(current) } catch {
            var fallback = store.bundled
            if let previous = state.previous, (try? await store.verifiedURL(previous)) != nil {
                fallback = previous
            }
            guard state.current == current, managed, state.trial == nil else {
                throw Problem(L10n.t("error.kernel.stateChanged"))
            }
            try change {
                $0.current = fallback
                $0.previous = nil
            }
            notice = L10n.t("kernel.notice.downloadDamagedFallback", fallback.version.description)
        }
    }

    public func setAutoCheck(_ enabled: Bool) throws { try change { $0.autoCheck = enabled } }

    public func checked(_ latest: KernelRelease?, force: Bool, now: Date = .now) throws {
        try change {
            $0.lastCheckedAt = now
            $0.lastOffered = latest?.version
        }
        let newer = latest.map { $0.version > state.current.version } ?? false
        let muted = latest.map { $0.version <= (state.mutedThrough ?? state.current.version) } ?? false
        release = newer && (force || !muted) ? latest : nil
        let failedPrefix = L10n.t("kernel.notice.checkFailed", "")
        if force || (!failedPrefix.isEmpty && notice?.hasPrefix(failedPrefix) == true) {
            notice = newer ? nil : L10n.t("kernel.notice.upToDate")
        }
    }

    public func discardUnused(_ item: KernelArtifact) { clean([item]) }

    public func stage(_ item: KernelArtifact, rollback: Bool = false) throws {
        guard managed, state.trial == nil, item != state.current, store.available(item),
            rollback ? alternatives.contains(item) : item.version > state.current.version
        else { throw Problem(L10n.t("error.kernel.pendingInvalid")) }
        try change {
            $0.pending = item
            $0.pendingRollback = rollback
        }
        release = nil
    }

    public func cancelPending() throws {
        guard state.trial == nil else { throw Problem(L10n.t("error.kernel.trialActive")) }
        try change {
            $0.pending = nil
            $0.pendingRollback = false
        }
    }

    public func beginTrial() throws -> UUID {
        guard managed, let candidate = state.pending, state.trial == nil else {
            throw Problem(L10n.t("error.kernel.noPending"))
        }
        let trial = KernelState.Trial(
            id: UUID(), from: state.current, to: candidate,
            rollback: state.pendingRollback, startedAt: Date())
        try change { $0.trial = trial }
        return trial.id
    }

    public func finish(_ id: UUID, commit: Bool) throws {
        guard let trial = state.trial, trial.id == id else { throw Problem(L10n.t("error.kernel.trialChanged")) }
        do {
            try change {
                if !commit { $0.lastOffered = nil }
                if commit {
                    $0.current = trial.to
                    $0.previous = trial.from
                    if trial.rollback {
                        $0.mutedThrough = max($0.mutedThrough ?? trial.from.version, trial.from.version)
                    }
                }
                $0.trial = nil
                $0.pending = nil
                $0.pendingRollback = false
            }
        } catch {
            // A failed abort must never make the uncommitted candidate the next executable.
            // Keep the journal on disk for restart recovery.
            if !commit {
                state.trial = nil
                state.pending = nil
                state.pendingRollback = false
                readOnly = true
            }
            throw error
        }
        release = nil
    }
}

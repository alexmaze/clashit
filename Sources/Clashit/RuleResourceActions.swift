import ClashCore
import ClashL10n
import Foundation
import Observation

@MainActor @Observable final class RuleResources {
    let store: RuleResourceStore
    private(set) var live: RuleSnapshot?
    private(set) var loadIssue: String?
    private(set) var updating: String?
    private(set) var total = 0
    private(set) var failedCount = 0
    private(set) var failures = [String: String]()
    private(set) var submitted = Set<String>()
    private(set) var interrupted: UUID?
    private(set) var batchIssue: String?
    private(set) var generation = 0
    @ObservationIgnored private var capture: Task<Void, Never>?
    private var batch: Task<Void, Never>?
    var isUpdating: Bool { batch != nil }
    @ObservationIgnored private var sequence = 0

    init(directory: URL) { store = RuleResourceStore(directory: directory) }

    func disconnect() {
        if isUpdating { interrupted = live?.revision }
        batch?.cancel()
        batch = nil
        updating = nil
        sequence += 1
        capture?.cancel()
        capture = nil
        live = nil
        loadIssue = nil
        failures = [:]
        resetResults()
        generation += 1
    }

    private func resetResults() {
        total = 0
        failedCount = 0
        submitted = []
        batchIssue = nil
    }

    // Coalesce startup and page reads. A write invalidates even an in-flight pre-update read.
    @discardableResult
    func refresh(_ client: Client, replacing: Bool = false, timeout: TimeInterval = 8) -> Task<Void, Never>? {
        guard let item = client.launch, let revision = item.revision, client.running,
            client.active.revision == revision, item.process.isRunning
        else { return nil }
        if !replacing {
            if updating != nil { return nil }
            if let capture { return capture }
        }
        capture?.cancel()
        sequence += 1
        let request = sequence
        let task = Task {
            defer { if sequence == request { capture = nil } }
            do {
                try Task.checkCancellation()
                guard request == sequence, client.owns(item, revision) else { return }
                let providers = try await item.api.providers(.rules, timeout: timeout)
                guard request == sequence, client.owns(item, revision) else { return }
                let snapshot = RuleSnapshot(revision: revision, providers: providers)
                live = snapshot
                loadIssue = nil
                if interrupted == revision { interrupted = nil }
                if !snapshot.records.isEmpty || !item.audit.remoteRules.isEmpty {
                    do { try await store.save(snapshot) } catch {
                        guard request == sequence else { return }
                        loadIssue = L10n.t("resources.saveFailed")
                    }
                }
            } catch {
                guard request == sequence, client.owns(item, revision) else { return }
                live = nil
                loadIssue = L10n.t(submitted.isEmpty ? "providers.loadFailed" : "resources.unconfirmed")
            }
            if request == sequence { generation += 1 }
        }
        capture = task
        return task
    }

    @discardableResult
    func update(_ client: Client, revision: UUID, names: [String], process: Process) -> Task<Void, Never>? {
        guard let item = client.launch, item.process === process, client.owns(item, revision),
            let snapshot = live, snapshot.revision == revision, client.active.template == nil,
            !client.busy, batch == nil, !names.isEmpty, Set(names).count == names.count,
            names.allSatisfy({ item.audit.remoteRules.contains($0) && snapshot.records[$0] != nil })
        else { return nil }
        let profile = client.active
        let port = client.port
        let tunnel = client.tunnel.active
        capture?.cancel()
        capture = nil
        sequence += 1
        resetResults()
        for name in names { failures[name] = nil }
        total = names.count
        updating = names[0]
        let task = Task {
            defer {
                if !Task.isCancelled {
                    updating = nil
                    batch = nil
                }
            }
            do {
                try await Task.detached {
                    try Configuration.audit(profile, port: port, tunnel: tunnel).requireReady()
                }.value
                for name in names {
                    try Task.checkCancellation()
                    guard client.owns(item, revision) else { throw CancellationError() }
                    updating = name
                    try await item.checkListener()
                    try Task.checkCancellation()
                    guard client.owns(item, revision) else { throw CancellationError() }
                    do {
                        try await item.api.update(.rules, name: name)
                        guard !Task.isCancelled, client.owns(item, revision) else { return }
                        submitted.insert(name)
                    } catch {
                        guard !Task.isCancelled, client.owns(item, revision) else { return }
                        failedCount += 1
                        failures[name] = LogEntry(error.localizedDescription).text
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                batchIssue = LogEntry(error.localizedDescription).text
            }
            guard client.owns(item, revision), !Task.isCancelled else { return }
            let read = refresh(client, replacing: true)
            await client.updateRules(item)
            await read?.value
        }
        batch = task
        return task
    }
}

extension Client {
    func owns(_ item: Engine.Launch, _ revision: UUID) -> Bool {
        running && launch?.process === item.process && item.process.isRunning
            && item.revision == revision && active.revision == revision
    }

    func showRuleResources() {
        geoRevision = active.revision
        resourceTab = .rules
        page = .geo
    }
}

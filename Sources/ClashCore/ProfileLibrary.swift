import ClashL10n
import Foundation

public struct Candidate: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var profile: Profile
    public var needsSource: Bool
    public var reason: String?
    public var received: Date
}

public struct Activation: Codable, Equatable, Sendable {
    public let revision: UUID
    public let previous: UUID?
    public let running: Bool
    public let mode: String
    public let selections: [String: String]
    public let network: String
    public let proxy: Bool
    public let tunnel: Bool
    public let exclusions: [String]
    public let version: String
    public let baseline: Bool
    public init(
        revision: UUID, previous: UUID?, running: Bool, mode: String, selections: [String: String],
        network: String, proxy: Bool, tunnel: Bool, exclusions: [String], version: String, baseline: Bool
    ) {
        self.revision = revision
        self.previous = previous
        self.running = running
        self.mode = mode
        self.selections = selections
        self.network = network
        self.proxy = proxy
        self.tunnel = tunnel
        self.exclusions = exclusions
        self.version = version
        self.baseline = baseline
    }
}

public struct Verification: Codable, Equatable, Sendable {
    public let when: Date
    public let checks: [String]
    public let network: String
    public let mode: String?
    public let selections: [String: String]?
    public init(checks: [String], network: String, mode: String? = nil, selections: [String: String]? = nil) {
        self.mode = mode
        self.selections = selections
        when = Date()
        self.checks = checks
        self.network = network
    }
}

/// A single encrypted commit contains the journal and all revisions it references.
/// The running trial never changes the committed pointer.
public struct ProfileLibrary: Codable, Equatable, Sendable {
    public private(set) var verified: [Profile] = []
    public private(set) var currentID: UUID?
    public private(set) var pending: [Candidate] = []
    public private(set) var history: [Profile] = []
    public private(set) var evidence: [UUID: Verification] = [:]
    public private(set) var trial: Activation?
    public var attempts: [UUID: Date] = [:]
    public var downloaded: [UUID: Date] = [:]
    public var warning: String?
    public var revisions: Set<UUID> { Set((verified + history + pending.map(\.profile)).compactMap(\.revision)) }
    public var current: Profile? { verified.first { $0.id == currentID } }
    public init() {}
    public func full(_ id: UUID) -> Bool { pending.filter { $0.profile.id == id }.count >= 3 }

    public mutating func recoverSources(_ old: [Profile]) {
        for p in old {
            var copy = p
            let revision = UUID()
            copy.revision = revision
            copy.dnsAuthorization = nil
            pending.append(
                .init(
                    id: revision, profile: copy, needsSource: true,
                    reason: p.subscription == nil
                        ? L10n.t("error.profile.reimportLocal")
                        : L10n.t("error.profile.refetchSource"), received: p.updated))
        }
    }

    /// Local modifications are independent of the subscription body. Only a
    /// permit from the same committed identity can be proposed for reuse.
    @discardableResult public mutating func stage(_ input: Profile, downloadedAt: Date? = nil) throws -> UUID? {
        guard trial == nil else { throw Problem(L10n.t("error.profile.switching")) }
        let old = verified.first { $0.id == input.id }
        var p = input
        p.dnsAuthorization = old?.dnsAuthorization
        if let time = downloadedAt {
            downloaded[p.id] = time
            pending.removeAll {
                $0.needsSource && $0.profile.id == p.id && $0.profile.subscription == p.subscription
            }
        }
        func same(_ item: Profile) -> Bool {
            item.id == p.id && item.subscription == p.subscription && item.yaml.utf8.elementsEqual(p.yaml.utf8)
                && item.overrides == p.overrides && item.name == p.name
        }
        if let index = verified.firstIndex(where: same) {
            if downloadedAt != nil {
                verified[index].updated = p.updated
                verified[index].quota = p.quota
            }
            return nil
        }
        if let prior = pending.first(where: { !$0.needsSource && same($0.profile) }) { return prior.id }
        guard !full(p.id) else { throw Problem(L10n.t("error.profile.pendingFull")) }
        let id = UUID()
        p.revision = id
        pending.insert(.init(id: id, profile: p, needsSource: false, reason: nil, received: Date()), at: 0)
        return id
    }

    public mutating func schedule(_ id: UUID, hours: Int?) {
        guard trial == nil else { return }
        for i in verified.indices where verified[i].id == id { verified[i].refreshHours = hours }
        for i in pending.indices where pending[i].profile.id == id { pending[i].profile.refreshHours = hours }
    }

    public mutating func rename(_ id: UUID, to rawName: String) throws {
        guard trial == nil else { throw Problem(L10n.t("error.profile.switchingRename")) }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Problem(L10n.t("error.profile.emptyName")) }
        for i in verified.indices where verified[i].id == id { verified[i].name = name }
        for i in history.indices where history[i].id == id { history[i].name = name }
        for i in pending.indices where pending[i].profile.id == id { pending[i].profile.name = name }
    }
    public mutating func discard(_ id: UUID) {
        guard trial == nil else { return }
        pending.removeAll { $0.id == id }
    }
    public mutating func remove(_ id: UUID) {
        guard trial == nil else { return }
        if currentID == id { currentID = nil }
        verified.removeAll { $0.id == id }
        history.removeAll { $0.id == id }
        pending.removeAll { $0.profile.id == id }
        attempts[id] = nil
        downloaded[id] = nil
        prune()
    }
    public mutating func revoke(_ id: UUID) {
        guard trial == nil else { return }
        if currentID == id { currentID = nil }
        for i in verified.indices where verified[i].id == id { verified[i].dnsAuthorization = nil }
        for i in history.indices where history[i].id == id { history[i].dnsAuthorization = nil }
        for i in pending.indices where pending[i].profile.id == id { pending[i].profile.dnsAuthorization = nil }
    }
    public func proposed(_ revision: UUID) throws -> Profile {
        guard
            var p = pending.first(where: { $0.id == revision && !$0.needsSource })?.profile ?? verified.first(
                where: { $0.revision == revision }) ?? history.first(where: { $0.revision == revision })
        else { throw Problem(L10n.t("error.profile.unconfirmedRevision")) }
        if let latest = verified.first(where: { $0.id == p.id }) {
            p.dnsAuthorization = latest.dnsAuthorization
            p.refreshHours = latest.refreshHours
        }
        return p
    }
    public mutating func begin(_ record: Activation) throws {
        guard trial == nil, record.previous == current?.revision else {
            throw Problem(L10n.t("error.profile.currentChanged"))
        }
        _ = try proposed(record.revision)
        trial = record
    }
    public mutating func abort(_ message: String, warning: String? = nil) {
        if let index = pending.firstIndex(where: { $0.id == trial?.revision }) { pending[index].reason = message }
        trial = nil
        self.warning = warning
    }
    public mutating func rechecked(_ id: UUID, proof: Verification) throws {
        guard trial == nil, current?.revision == id, !proof.checks.isEmpty else {
            throw Problem(L10n.t("error.profile.verificationExpired"))
        }
        evidence[id] = proof
        warning = nil
    }

    public mutating func commit(_ profile: Profile, verification: Verification) throws {
        guard let id = profile.revision, trial?.revision == id, trial?.previous == current?.revision,
            !verification.checks.isEmpty
        else { throw Problem(L10n.t("error.profile.versionMismatch")) }
        var reviewed = try proposed(id)
        reviewed.dnsAuthorization = profile.dnsAuthorization
        guard reviewed == profile else { throw Problem(L10n.t("error.profile.contentChanged")) }
        if let prior = verified.first(where: { $0.id == profile.id }), prior.revision != id {
            history.insert(prior, at: 0)
        }
        history.removeAll { $0.revision == id }
        verified.removeAll { $0.id == profile.id }
        verified.append(profile)
        currentID = profile.id
        evidence[id] = verification
        pending.removeAll { $0.id == id }
        trial = nil
        warning = nil
        prune()
    }
    private mutating func prune() {
        var counts = [UUID: Int]()
        history = history.filter {
            counts[$0.id, default: 0] += 1
            return counts[$0.id, default: 0] <= 3
        }
        let retained = Set((verified + history).compactMap(\.revision))
        evidence = evidence.filter { retained.contains($0.key) }
    }
}

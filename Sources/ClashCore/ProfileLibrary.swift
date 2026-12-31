import ClashL10n
import Foundation

public struct Candidate: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var profile: Profile
    public var needsSource: Bool
    public var reason: String?
    public var received: Date
    var templateUpdate: Bool?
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
    // Keep the legacy archive key for applied profiles. Only evidence records successful exit checks.
    public private(set) var verified: [Profile] = []
    public private(set) var currentID: UUID?
    public private(set) var pending: [Candidate] = []
    public private(set) var history: [Profile] = []
    public private(set) var evidence: [UUID: Verification] = [:]
    public private(set) var trial: Activation?
    public var attempts: [UUID: Date] = [:]
    public var downloaded: [UUID: Date] = [:]
    public var warning: String?
    var schemaVersion: Int? = 2
    private var catalog: [RuleTemplate]?
    private var packData: [String: Data]?
    private var choices: [String: [String: String]]?
    private var savedRules: [String: [String]]?
    private var lastTemplate: [UUID: UUID]?
    private var trust: [UUID: String]?
    private var skipped: [String: Int]?
    public var feedChecks: [UUID: Date]?
    public var feedFailures: [UUID: [String]]?
    public var revisions: Set<UUID> { Set((verified + history + pending.map(\.profile)).compactMap(\.revision)) }
    public var current: Profile? { verified.first { $0.id == currentID } }
    public init() {}
    public func full(_ id: UUID) -> Bool { pending.filter { $0.profile.id == id }.count >= 3 }

    // Older archives keep these preferences in the last successful check.
    private struct Preferences: Codable, Equatable, Sendable {
        let mode: String
        let selections: [String: String]
    }
    private var preferences: [UUID: Preferences]?

    public func mode(for revision: UUID) -> String? {
        preferences?[revision]?.mode ?? evidence[revision]?.mode
    }

    public func selections(for revision: UUID) -> [String: String]? {
        preferences?[revision]?.selections ?? evidence[revision]?.selections
    }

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
        if downloadedAt != nil, let old, old.subscription != p.subscription { p.inheritHosts = nil }
        if let time = downloadedAt {
            downloaded[p.id] = time
            pending.removeAll {
                $0.needsSource && $0.profile.id == p.id && $0.profile.subscription == p.subscription
            }
        }
        if downloadedAt != nil, let old, p.template != nil, old.template == p.template,
            old.subscription == p.subscription, old.inheritHosts == p.inheritHosts, old.overrides == p.overrides,
            old.yaml != p.yaml, let prior = try? Configuration.effectiveRoot(old),
            let replacement = try? Configuration.effectiveRoot(p), prior == replacement,
            let index = verified.firstIndex(where: { $0.id == p.id })
        {
            verified[index].yaml = p.yaml
            verified[index].updated = p.updated
            verified[index].quota = p.quota
            return nil
        }
        func same(_ item: Profile) -> Bool {
            item.id == p.id && item.subscription == p.subscription && item.yaml.utf8.elementsEqual(p.yaml.utf8)
                && item.template == p.template && item.inheritHosts == p.inheritHosts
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
        choices = choices?.filter { !$0.key.hasPrefix(id.uuidString + "/") }
        savedRules = savedRules?.filter { !$0.key.hasPrefix(id.uuidString + "/") }
        skipped = skipped?.filter { !$0.key.hasPrefix(id.uuidString + "/") }
        lastTemplate?[id] = nil
        clearTrust(id)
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
        if record.running, let current { remember(record.selections, for: current) }
        trial = record
    }
    public mutating func recordPreflightFailure(_ revision: UUID, reason: String) {
        guard trial == nil, let index = pending.firstIndex(where: { $0.id == revision && !$0.needsSource })
        else { return }
        pending[index].reason = reason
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
        if proof.mode != nil, proof.selections != nil { preferences?[id] = nil }
        warning = nil
    }

    public mutating func commit(_ profile: Profile, verification: Verification) throws {
        guard !verification.checks.isEmpty else { throw Problem(L10n.t("error.profile.versionMismatch")) }
        try commit(profile, verification: verification, preferences: nil)
    }

    public mutating func commit(_ profile: Profile, mode: String, selections: [String: String]) throws {
        try commit(profile, verification: nil, preferences: Preferences(mode: mode, selections: selections))
    }

    private mutating func commit(
        _ profile: Profile, verification: Verification?, preferences applied: Preferences?
    ) throws {
        guard let id = profile.revision, trial?.revision == id, trial?.previous == current?.revision
        else { throw Problem(L10n.t("error.profile.versionMismatch")) }
        var reviewed = try proposed(id)
        reviewed.dnsAuthorization = profile.dnsAuthorization
        guard reviewed == profile else { throw Problem(L10n.t("error.profile.contentChanged")) }
        if let prior = verified.first(where: { $0.id == profile.id }), prior.revision != id {
            history.insert(prior, at: 0)
        }
        let old = verified.first { $0.id == profile.id }
        if let old { rememberRules(old) }
        if let old, old.subscription != profile.subscription { clearTrust(profile.id) }
        if let template = profile.template {
            if lastTemplate == nil { lastTemplate = [:] }
            lastTemplate?[profile.id] = template.id
            if profile.inheritHosts == true {
                if trust == nil { trust = [:] }
                trust?[profile.id] = profile.subscription?.absoluteString ?? "local"
            } else {
                clearTrust(profile.id)
            }
            if let latest = templates.first(where: { $0.id == template.id }), latest.version > template.version,
                history.contains(where: { $0.revision == id })
            {
                skip(latest, for: profile)
            } else if skipped?[profile.selectionKey] == template.version
                || latestVersion(profile) == template.version
            {
                skipped?[profile.selectionKey] = nil
            }
        }
        rememberRules(profile)
        if let selections = applied?.selections ?? verification?.selections { remember(selections, for: profile) }
        history.removeAll { $0.revision == id }
        verified.removeAll { $0.id == profile.id }
        verified.append(profile)
        currentID = profile.id
        if applied != nil, preferences == nil { preferences = [:] }
        preferences?[id] = applied
        evidence[id] = verification
        pending.removeAll { $0.id == id || ($0.templateUpdate == true && $0.profile.id == profile.id) }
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
        preferences = preferences?.filter { retained.contains($0.key) }
    }
}

extension ProfileLibrary {
    public var templates: [RuleTemplate] { catalog ?? [] }

    public func linked(_ id: UUID) -> [Profile] {
        verified.filter { $0.template?.id == id || lastTemplate?[$0.id] == id }
    }

    @discardableResult public mutating func publish(_ draft: RuleTemplate) throws -> RuleTemplate {
        guard trial == nil, !draft.readOnly else { throw Problem(L10n.t("error.profile.switching")) }
        try draft.validate()
        var saved = draft
        if catalog == nil { catalog = [] }
        if let index = catalog?.firstIndex(where: { $0.id == draft.id }), let old = catalog?[index] {
            guard old.version == draft.version else { throw Problem(L10n.t("error.profile.changedRetry")) }
            if old == draft { return old }
            saved.version += 1
            catalog?[index] = saved
        } else {
            catalog?.append(saved)
        }
        return saved
    }

    public mutating func removeTemplate(_ id: UUID) throws {
        guard trial == nil, linked(id).isEmpty,
            !(pending.map(\.profile) + history).contains(where: { $0.template?.id == id })
        else { throw Problem(L10n.t("template.inUse")) }
        catalog?.removeAll { $0.id == id }
        feedChecks?[id] = nil
        feedFailures?[id] = nil
        for key in Array(choices?.keys ?? [:].keys) where key.hasSuffix("/" + id.uuidString) {
            choices?[key] = nil
        }
    }
    public func suggested(for profile: Profile) -> RuleTemplate {
        let id = profile.template?.id ?? lastTemplate?[profile.id] ?? RuleTemplate.personalID
        return templates.first { $0.id == id } ?? RuleTemplate.balanced.copy(personal: true)
    }
    public func trusts(_ profile: Profile) -> Bool {
        trust?[profile.id] == (profile.subscription?.absoluteString ?? "local")
    }

    private mutating func clearTrust(_ id: UUID) {
        trust?[id] = nil
        for i in history.indices where history[i].id == id { history[i].inheritHosts = nil }
        for i in pending.indices where pending[i].profile.id == id { pending[i].profile.inheritHosts = nil }
    }

    private mutating func rememberRules(_ p: Profile) {
        if savedRules == nil { savedRules = [:] }
        savedRules?[p.id.uuidString + (p.template == nil ? "/full" : "/custom")] = p.overrides
    }

    public mutating func remember(_ selections: [String: String], for profile: Profile) {
        if choices == nil { choices = [:] }
        choices?[profile.selectionKey] = selections
    }

    public func remembered(_ profile: Profile) -> [String: String] {
        if let saved = choices?[profile.selectionKey] { return saved }
        let prior = (verified + history).first { $0.selectionKey == profile.selectionKey }
        return prior?.revision.flatMap { selections(for: $0) } ?? [:]
    }

    public func configured(_ source: Profile, template: RuleTemplate?, inheritHosts: Bool) -> Profile {
        var p = source
        if (template == nil) != (source.template == nil) {
            if let current = verified.first(where: { $0.id == p.id && ($0.template == nil) == (template == nil) }) {
                p.overrides = current.overrides
            } else {
                p.overrides = savedRules?[p.id.uuidString + (template == nil ? "/full" : "/custom")]
            }
        }
        p.template = template
        p.inheritHosts = template != nil && inheritHosts ? true : nil
        return p
    }

    /// Automatic follow attempts must never fill the pending queue with
    /// obsolete template snapshots or evict a user edit or source download.
    public mutating func stageUpdate(_ target: Profile) throws -> UUID? {
        guard trial == nil else { throw Problem(L10n.t("error.profile.switching")) }
        let previous = pending.map(\.id)
        pending.removeAll {
            $0.templateUpdate == true && $0.profile.id == target.id && $0.profile.template != target.template
        }
        let revision = try stage(target)
        if let revision, !previous.contains(revision), let index = pending.firstIndex(where: { $0.id == revision })
        {
            pending[index].templateUpdate = true
        }
        return revision
    }

    public func latestVersion(_ p: Profile) -> Int? {
        templates.first { $0.id == p.template?.id }?.version
    }

    public func isSkipped(_ p: Profile) -> Bool {
        guard let latest = latestVersion(p) else { return false }
        return skipped?[p.selectionKey] == latest
    }
    public mutating func skip(_ version: RuleTemplate, for p: Profile) {
        guard p.template?.id == version.id else { return }
        if skipped == nil { skipped = [:] }
        skipped?[p.selectionKey] = version.version
    }

    public func following(_ p: Profile, retry: Bool = false) -> Profile {
        guard let current = p.template, let latest = templates.first(where: { $0.id == current.id }),
            current.version < latest.version, retry || !isSkipped(p)
        else { return p }
        var candidate = p
        candidate.template = latest
        return candidate
    }

    public mutating func stageMode(_ source: Profile, template: RuleTemplate?, inheritHosts: Bool) throws -> Profile
    {
        guard let id = source.revision, try proposed(id) == source else {
            throw Problem(L10n.t("error.profile.changedRetry"))
        }
        var copy = self
        if let template {
            if !templates.contains(where: { $0.id == template.id }), template.id == RuleTemplate.personalID {
                try copy.publish(template)
            }
            guard copy.templates.contains(template) else { throw Problem(L10n.t("error.profile.changedRetry")) }
        }
        let target = configured(source, template: template, inheritHosts: inheritHosts)
        if source == target { return source }
        copy.discard(id)
        let staged = try copy.stage(target)
        guard let revision = staged ?? copy.verified.first(where: { $0.id == source.id })?.revision
        else { throw Problem(L10n.t("error.profile.changedRetry")) }
        let result = try copy.proposed(revision)
        self = copy
        return result
    }
}

// Archive each compressed feed once across all subscriptions and revisions.
// The live value always contains the exact data its revision can materialize.
// Rebuilding the index on save drops only data with no remaining references.
extension ProfileLibrary {
    private mutating func visitPacks(_ visit: (inout RulePack) throws -> Void) rethrows {
        func walk(_ t: inout RuleTemplate) throws {
            for key in t.packs.keys { try visit(&t.packs[key]!) }
        }
        if catalog != nil {
            for index in catalog!.indices { try walk(&catalog![index]) }
        }
        for index in verified.indices where verified[index].template != nil { try walk(&verified[index].template!) }
        for index in history.indices where history[index].template != nil { try walk(&history[index].template!) }
        for index in pending.indices where pending[index].profile.template != nil {
            try walk(&pending[index].profile.template!)
        }
    }
    func archiveData() throws -> Data {
        var copy = self
        var blobs = [String: Data]()
        copy.visitPacks { pack in
            blobs[pack.digest] = pack.compressed
            pack.compressed = Data()
        }
        if !blobs.isEmpty { copy.packData = blobs }
        return try JSONEncoder().encode(copy)
    }
    static func openArchive(_ data: Data) throws -> ProfileLibrary {
        var value = try JSONDecoder().decode(Self.self, from: data)
        if let blobs = value.packData {
            try value.visitPacks { pack in
                guard let content = blobs[pack.digest] else { throw Problem(L10n.t("template.invalidPack")) }
                pack.compressed = content
            }
            value.packData = nil
        }
        return value
    }
}

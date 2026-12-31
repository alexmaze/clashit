import ClashCore
import ClashL10n
import Foundation

struct RuleSnapshot: Codable, Sendable, Equatable {
    struct Record: Codable, Sendable, Equatable {
        let count: Int?
        let updated: Date?
    }

    let schema: Int
    let revision: UUID
    let captured: Date
    let records: [String: Record]

    init(revision: UUID, providers: [Provider]) {
        schema = 1
        self.revision = revision
        captured = Date()
        var entries = [String: Record]()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        for provider in providers {
            let updated = provider.updatedAt.flatMap { value -> Date? in
                guard !value.hasPrefix("0001-") else { return nil }
                return (try? fractional.parse(value)) ?? (try? Date.ISO8601FormatStyle().parse(value))
            }
            entries[provider.name] = Record(count: provider.ruleCount, updated: updated)
        }
        records = entries
    }
}

enum RuleCache: Equatable, Sendable {
    case none, unknown, missing
    case file(GeoStore.Info)

    static func inspect(_ source: OfflineProfile.RuleSource, directory: URL, revision: UUID) -> Self {
        if source.type == "inline" { return .none }
        guard source.type == "http" || source.packCount != nil, let path = source.cachePath,
            !GeoDatabase.allCases.contains(where: { $0.rawValue.lowercased() == path.lowercased() })
        else { return .unknown }
        let home = directory.resolvingSymlinksInPath().appendingPathComponent("revisions/\(revision.uuidString)")
        let file = home.appendingPathComponent(path)
        guard file.standardizedFileURL.path.hasPrefix(home.path + "/"),
            file.resolvingSymlinksInPath().path == file.path
        else { return .unknown }
        do {
            guard let info = try GeoStore.inspect(file) else { return .missing }
            return .file(info)
        } catch { return .unknown }
    }
}

// Keep snapshots out of the kernel's working directory: provider paths are configuration-controlled.
actor RuleResourceStore {
    let directory: URL
    init(directory: URL) { self.directory = directory }

    private func file(_ revision: UUID) throws -> URL {
        let folder = directory.resolvingSymlinksInPath().appendingPathComponent("RuleSnapshots")
        let url = folder.appendingPathComponent(revision.uuidString + ".json")
        guard folder.resolvingSymlinksInPath().path == folder.path,
            url.resolvingSymlinksInPath().path == url.path
        else { throw Problem(L10n.t("geo.unsafe")) }
        return url
    }

    func save(_ snapshot: RuleSnapshot) throws {
        let url = try file(snapshot.revision)
        try Engine.directory(url.deletingLastPathComponent())
        _ = try GeoStore.inspect(url)
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func read(_ revision: UUID) -> RuleSnapshot? {
        guard let url = try? file(revision), let info = try? GeoStore.inspect(url),
            info.size <= 16 * 1024 * 1024, let data = try? Data(contentsOf: url),
            let snapshot = try? JSONDecoder().decode(RuleSnapshot.self, from: data),
            snapshot.schema == 1, snapshot.revision == revision
        else { return nil }
        return snapshot
    }

    func remove(_ revisions: Set<UUID>) throws {
        for id in revisions {
            let url = try file(id)
            if try GeoStore.inspect(url) != nil { try FileManager.default.removeItem(at: url) }
        }
    }

    struct Inventory: Sendable {
        let revision: UUID
        let sources: [OfflineProfile.RuleSource]
        let caches: [String: RuleCache]
        let snapshot: RuleSnapshot?
    }

    func inventory(_ profile: Profile, revision: UUID, previous: Inventory? = nil) throws -> Inventory {
        guard profile.revision == revision else { throw Problem(L10n.t("geo.changed")) }
        // A revision pins the source definitions. Only disk metadata changes on a provider refresh.
        let sources: [OfflineProfile.RuleSource]
        if let previous, previous.revision == revision {
            sources = previous.sources
        } else {
            sources = try OfflineProfile(profile).ruleSources.sorted {
                $0.id.localizedStandardCompare($1.id) == .orderedAscending
            }
        }
        var caches = [String: RuleCache]()
        for source in sources {
            try Task.checkCancellation()
            caches[source.id] = .inspect(source, directory: directory, revision: revision)
        }
        return Inventory(revision: revision, sources: sources, caches: caches, snapshot: read(revision))
    }
}

import ClashCore
import ClashL10n
import CryptoKit
import Foundation

// The manifest contains no URLs, node choices, authentication or subscription data.
// The journal is created after all backups and before the first live replacement.
struct ResourceStaging: Sendable {
    struct Entry: Codable, Sendable {
        let key: String
        let path: String
        let old: GeoStore.Info?
        let digest: Data
        let count: Int?
        let id: UUID
    }

    let directory: URL
    let revision: UUID
    var folder: URL {
        directory.resolvingSymlinksInPath().appendingPathComponent("ResourceUpdates/\(revision.uuidString)")
    }
    private var manifest: URL { folder.appendingPathComponent("pending.json") }
    private var journal: URL { folder.appendingPathComponent("applying.json") }
    var applying: Bool { FileManager.default.fileExists(atPath: journal.path) }
    private func staged(_ e: Entry) -> URL { folder.appendingPathComponent(e.id.uuidString) }
    private func backup(_ e: Entry) -> URL { staged(e).appendingPathExtension("old") }
    private func file(_ path: String) throws -> URL { try ResourceFeed.file(directory, revision, path) }
    private var changed: Problem { Problem(L10n.t("updateProxy.changed")) }

    private func checkFolder() throws {
        guard folder.resolvingSymlinksInPath().path == folder.path else { throw Problem(L10n.t("geo.unsafe")) }
    }

    func entries() throws -> [Entry] {
        try checkFolder()
        guard try GeoStore.inspect(manifest) != nil else { return [] }
        return try JSONDecoder().decode([Entry].self, from: Data(contentsOf: manifest))
    }

    func info(_ path: String) throws -> GeoStore.Info? { try GeoStore.inspect(file(path)) }

    func stage(_ data: Data, key: String, path: String, old: GeoStore.Info?, count: Int?) throws {
        var next = try entries()
        guard try GeoStore.inspect(journal) == nil, try info(path) == old else { throw changed }
        try Engine.directory(folder)
        let entry = Entry(
            key: key, path: path, old: old, digest: Data(SHA256.hash(data: data)), count: count, id: UUID())
        let replaced = next.filter { $0.path.lowercased() == path.lowercased() }
        next.removeAll { $0.path.lowercased() == path.lowercased() }
        next.append(entry)
        try data.write(to: staged(entry), options: .withoutOverwriting)
        do { try JSONEncoder().encode(next).write(to: manifest, options: .atomic) } catch {
            try? FileManager.default.removeItem(at: staged(entry))
            throw error
        }
        for obsolete in replaced { try? FileManager.default.removeItem(at: staged(obsolete)) }
    }

    func verify(_ items: [Entry], profile: Profile) throws {
        guard !items.isEmpty, profile.revision == revision else { throw changed }
        let remote = items.filter { $0.count != nil }
        let feeds = remote.isEmpty ? [] : try ResourceFeed.read(profile, names: remote.map(\.key))
        for entry in items {
            if entry.count != nil {
                guard feeds.contains(where: { $0.name == entry.key && $0.path == entry.path }) else {
                    throw changed
                }
            } else {
                guard GeoDatabase(rawValue: entry.path) != nil, entry.key == entry.path else { throw changed }
            }
            guard try info(entry.path) == entry.old, try matches(staged(entry), entry) else { throw changed }
        }
    }

    private func matches(_ url: URL, _ entry: Entry) throws -> Bool {
        guard let info = try GeoStore.inspect(url), info.size <= 128 * 1024 * 1024 else { return false }
        return Data(SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))) == entry.digest
    }

    func install(_ items: [Entry], profile: Profile) throws {
        try checkFolder()
        guard try GeoStore.inspect(journal) == nil else { throw changed }
        try verify(items, profile: profile)
        for e in items where e.old != nil {
            let copy = backup(e)
            if try GeoStore.inspect(copy) != nil { try FileManager.default.removeItem(at: copy) }
            try FileManager.default.copyItem(at: file(e.path), to: copy)
        }
        try JSONEncoder().encode(items).write(to: journal, options: .atomic)
        for e in items {
            let target = try file(e.path)
            try Engine.directory(target.deletingLastPathComponent())
            guard try info(e.path) == e.old else { throw changed }
            try replace(target, from: staged(e), replacing: e.old != nil)
        }
    }

    private func replace(_ target: URL, from source: URL, replacing: Bool = true) throws {
        let fm = FileManager.default
        let scratch = target.deletingLastPathComponent().appendingPathComponent(".install-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: scratch) }
        try fm.copyItem(at: source, to: scratch)
        try fm.setAttributes([.posixPermissions: 0o600, .modificationDate: Date()], ofItemAtPath: scratch.path)
        guard renamex_np(scratch.path, target.path, replacing ? 0 : UInt32(RENAME_EXCL)) == 0 else { throw changed }
    }

    func checkInstalled(_ items: [Entry], providers: [Provider]) throws {
        for entry in items {
            guard try matches(file(entry.path), entry) else { throw changed }
            if let count = entry.count {
                guard providers.contains(where: { $0.name == entry.key && $0.ruleCount == count }) else {
                    throw changed
                }
            }
        }
    }

    @discardableResult func recover() throws -> Bool {
        try checkFolder()
        guard try GeoStore.inspect(journal) != nil else { return false }
        let items = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: journal))
        for e in items {
            let target = try file(e.path)
            if e.old != nil {
                guard try GeoStore.inspect(backup(e)) != nil else { throw changed }
                try replace(target, from: backup(e))
            } else if try GeoStore.inspect(target) != nil {
                try FileManager.default.removeItem(at: target)
            }
        }
        try finish()
        return true
    }

    func finish() throws {
        try checkFolder()
        let retired = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: folder, to: retired)
        try? FileManager.default.removeItem(at: retired)
    }

    func discard() throws {
        try checkFolder()
        guard try GeoStore.inspect(journal) == nil else { throw changed }
        if FileManager.default.fileExists(atPath: folder.path) { try finish() }
    }
}

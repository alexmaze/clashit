import ClashCore
import ClashL10n
import Foundation
import Observation

extension GeoDatabase {
    var downloadURL: URL {
        let filename: String
        switch self {
        case .site: filename = "geosite.dat"
        case .country: filename = "geoip.metadb"
        case .ip: filename = "geoip.dat"
        case .asn: filename = "GeoLite2-ASN.mmdb"
        }
        return URL(string: "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/")!
            .appendingPathComponent(filename)
    }
}

struct ResourceRequest: Identifiable, Sendable {
    enum Target: Sendable {
        case geo([GeoDatabase], live: Bool)
        case rules([String])
        case template(RuleTemplate)
    }
    var id = UUID()
    let revision: UUID
    let target: Target
    let title: String
    let message: String
    let standard: (@MainActor () -> Void)?
    var keys: [String] {
        switch target {
        case .rules(let names): return names
        case .geo(let files, _): return files.map(\.rawValue)
        case .template(let draft):
            var seen = Set<String>()
            return draft.feeds.filter { !draft.disabled.contains($0) && seen.insert($0).inserted }
        }
    }

    func validate(_ profile: Profile) throws {
        guard profile.revision == revision, !keys.isEmpty else { throw Problem(L10n.t("geo.changed")) }
        if case .rules(let names) = target { _ = try ResourceFeed.read(profile, names: names) }
    }
}

@MainActor @Observable final class ResourceUpdates {
    var prompt: ResourceRequest?
    var restart: UUID?
    var pending = [UUID: Int]()
    var task: Task<Void, Never>?
    var status: String?
    var retry: ResourceRequest?
    private var completed = Set<String>()
    private var packs = [String: RulePack]()
    private var batch: UUID?

    func refreshPending(_ client: Client) {
        var values = [UUID: Int]()
        for profile in client.profiles {
            guard let revision = profile.revision else { continue }
            let storage = ResourceStaging(directory: client.directory, revision: revision)
            if let items = try? storage.entries(), !items.isEmpty { values[revision] = items.count }
        }
        pending = values
    }

    func clear() {
        status = nil
        completed = []
        packs = [:]
        retry = nil
        batch = nil
    }

    func start(_ client: Client, _ request: ResourceRequest, node: ResourceNode) {
        guard !client.busy, task == nil, !client.ruleResources.isUpdating, client.refreshingTemplate == nil,
            client.canSave, client.managesGeo(request.revision)
        else {
            client.toast(L10n.t("geo.changed"))
            return
        }
        if request.id != batch {
            clear()
            batch = request.id
        }
        retry = nil
        client.operation = L10n.t("updateProxy.preparing")
        status = client.operation
        task = Task {
            defer {
                task = nil
                client.operation = nil
                refreshPending(client)
            }
            do {
                try await run(client, request, node: node)
                clear()
            } catch {
                let remaining = request.keys.filter { !completed.contains($0) }
                let errorText =
                    Task.isCancelled
                    ? L10n.t("updateProxy.cancelled")
                    : (error as? Problem)?.message ?? L10n.t("updateProxy.disconnected")
                status = errorText + "\n" + L10n.t("updateProxy.remaining", completed.count, remaining.count)
                if !remaining.isEmpty {
                    retry = ResourceRequest(
                        id: request.id, revision: request.revision, target: request.target,
                        title: L10n.t("common.retry"),
                        message: L10n.t("updateProxy.remaining", completed.count, remaining.count),
                        standard: nil)
                }
            }
        }
    }

    private func run(_ client: Client, _ request: ResourceRequest, node: ResourceNode) async throws {
        let revision = request.revision
        let directory = client.directory
        let storage = ResourceStaging(directory: directory, revision: revision)
        let profile = try client.library.proposed(revision)
        let original = client.launch?.process
        let network = Adapter.current()
        let port = client.port
        guard let source = client.profiles.first(where: { $0.revision == node.id.revision }) else {
            throw Problem(L10n.t("geo.changed"))
        }
        func check() throws {
            try Task.checkCancellation()
            guard !client.tunnel.active, network.sameNetwork(.current()) else {
                throw Problem(L10n.t("updateProxy.network"))
            }
            guard client.launch?.process === original, original?.isRunning != false,
                client.managesGeo(revision), (try? client.library.proposed(revision)) == profile,
                client.profiles.contains(source)
            else { throw Problem(L10n.t("geo.changed")) }
            switch request.target {
            case .rules, .geo(_, true):
                guard let launch = client.launch, client.owns(launch, revision) else {
                    throw Problem(L10n.t("geo.changed"))
                }
            case .template(let draft):
                guard client.library.templates.contains(draft), profile.template == draft, !draft.readOnly else {
                    throw Problem(L10n.t("geo.changed"))
                }
            case .geo(_, false): break
            }
        }
        try check()
        let keys = request.keys
        let feeds = try await Task.detached {
            try request.validate(profile)
            guard try ResourceNode.list(source, directory: directory, port: port).contains(node), node.issue == nil
            else {
                throw Problem(L10n.t("updateProxy.changed"))
            }
            if case .rules = request.target {
                try Configuration.audit(profile, port: port).requireReady()
                return try ResourceFeed.read(profile, names: keys)
            }
            return [ResourceFeed]()
        }.value
        let core = try await client.kernel.verifiedPath()
        try check()
        let route = try await ResourceTransport.open(node, core: core)
        defer { route.close() }
        var failures = [String]()
        var needsRestart = false
        for key in keys where !completed.contains(key) {
            try check()
            status = L10n.t("updateProxy.progress", completed.count, keys.count, key)
            do {
                switch request.target {
                case .template(let draft):
                    let data = try await route.download(RulePack.source(key), limit: 4_194_304, redirects: false)
                    let pack = try await Task.detached {
                        do {
                            let pack = try RulePack(key: key, data: data)
                            var copy = draft
                            try copy.update(key, with: pack)
                            return pack
                        } catch { throw InvalidResourceResponse() }
                    }.value
                    try check()
                    packs[key] = pack
                case .geo(_, let live):
                    guard let db = GeoDatabase(rawValue: key) else { throw Problem(L10n.t("geo.changed")) }
                    let store = GeoStore(directory: directory, revision: revision)
                    let old = try store.info(db)
                    let downloaded = try await route.download(db.downloadURL, limit: 128 * 1024 * 1024)
                    let data = try await Self.validateGeo(downloaded, store: store, db: db, core: core)
                    try check()
                    if live || (client.launch?.revision == revision && old != nil) {
                        try await Task.detached {
                            try storage.stage(data, key: key, path: key, old: old, count: nil)
                        }.value
                        needsRestart = true
                    } else {
                        try store.install(data, database: db, replacing: old)
                    }
                case .rules:
                    guard let feed = feeds.first(where: { $0.name == key }) else {
                        throw Problem(L10n.t("updateProxy.unsupported"))
                    }
                    let old = try storage.info(feed.path)
                    let data = try await route.download(feed.url, headers: feed.headers, limit: feed.limit)
                    let count = try await feed.validate(data, core: core)
                    try check()
                    try await Task.detached {
                        try storage.stage(data, key: key, path: feed.path, old: old, count: count)
                    }.value
                    needsRestart = true
                }
                completed.insert(key)
            } catch is InvalidResourceResponse {
                try check()
                failures.append(key)
            }
        }
        try check()
        if !failures.isEmpty { throw Problem(L10n.t("resources.failed", L10n.listJoin(failures))) }
        if case .template(let draft) = request.target {
            try client.savePacks(draft, results: keys.map { ($0, packs[$0]) })
        } else if needsRestart {
            restart = revision
        } else {
            client.toast(L10n.t("geo.saved", keys.joined(separator: ", ")))
        }
    }

    nonisolated static func validateGeo(_ data: Data, store: GeoStore, db: GeoDatabase, core: String) async throws
        -> Data
    {
        let temp = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Engine.directory(temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        let source = temp.appendingPathComponent(db.rawValue)
        try data.write(to: source, options: .withoutOverwriting)
        do { return try await store.validated(db, source: source, core: core) } catch is Problem {
            try Task.checkCancellation()
            throw InvalidResourceResponse()
        }
    }
}

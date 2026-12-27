import ClashL10n
import Foundation

public struct KernelArtifact: Codable, Sendable, Hashable {
    // No download ID means the read-only binary inside the signed application.
    public let downloadID: UUID?
    public let version: KernelVersion
    let digest: String?
    let arch: String
    public var bundled: Bool { downloadID == nil }
    public static func bundled(_ version: KernelVersion) -> Self {
        Self(downloadID: nil, version: version, digest: nil, arch: KernelUpdater.arch)
    }
}

public struct KernelState: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case managed, external }
    public struct Trial: Codable, Equatable, Sendable {
        public let id: UUID
        public let from: KernelArtifact
        public let to: KernelArtifact
        public let rollback: Bool
        public let startedAt: Date
    }

    var schemaVersion = 1
    public var source = Source.managed
    public var externalPath: String
    public var autoCheck = true
    public var lastCheckedAt: Date?
    public var mutedThrough: KernelVersion?
    public var lastOffered: KernelVersion?
    public var current: KernelArtifact
    public var previous: KernelArtifact?
    public var pending: KernelArtifact?
    public var pendingRollback = false
    public var trial: Trial?

    public func due(at date: Date) -> Bool {
        source == .managed && autoCheck && date.timeIntervalSince(lastCheckedAt ?? .distantPast) >= 86400
    }

    var artifacts: Set<KernelArtifact> {
        Set([current, previous, pending, trial?.from, trial?.to].compactMap { $0 })
    }
}

/// Metadata changes are serialized by KernelManager. Network, decompression,
/// validation and binary installation run outside the main actor.
public struct KernelStore: Sendable {
    let root: URL
    public let bundledURL: URL
    public let bundled: KernelArtifact
    private var index: URL { root.appendingPathComponent("state.json") }

    public init(directory: URL, bundledURL: URL, version: KernelVersion) {
        root = directory.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("Kernels")
        self.bundledURL = bundledURL
        bundled = .bundled(version)
    }

    public static func application(directory: URL, app: Bundle = .main) -> KernelStore {
        let lock = app.url(forResource: "Mihomo.lock", withExtension: "json")
        struct Manifest: Decodable { let tag: String }
        let tag = lock.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Manifest.self, from: $0).tag }
        let packaged = app.bundleURL.pathExtension == "app" && app.bundleIdentifier == "app.clashit.macos"
        let url =
            packaged
            ? app.bundleURL.appendingPathComponent("Contents/MacOS/mihomo")
            : URL(fileURLWithPath: Engine.defaultPath)
        return KernelStore(
            directory: directory, bundledURL: url,
            version: tag.flatMap(KernelVersion.init) ?? KernelVersion("0.0.0")!)
    }

    public func url(for item: KernelArtifact) -> URL {
        guard let id = item.downloadID else { return bundledURL }
        return root.appendingPathComponent("versions/\(id.uuidString)/mihomo")
    }

    private func checkDirectory(_ url: URL, create: Bool = false) throws {
        if create, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
        }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false,
            url.resolvingSymlinksInPath().path == url.path
        else { throw Problem(L10n.t("error.kernelStore.dirRedirected")) }
    }

    func prepare() throws {
        try Engine.directory(root.deletingLastPathComponent())
        try checkDirectory(root, create: true)
        for name in ["versions", "staging"] {
            try checkDirectory(root.appendingPathComponent(name), create: true)
        }
    }

    func read() throws -> KernelState? {
        try prepare()
        guard FileManager.default.fileExists(atPath: index.path) else { return nil }
        guard index.resolvingSymlinksInPath().path == index.path,
            let state = try? JSONDecoder().decode(KernelState.self, from: Data(contentsOf: index)),
            state.schemaVersion == 1
        else { throw Problem(L10n.t("error.kernelStore.corrupted")) }
        return state
    }

    func save(_ state: KernelState) throws {
        try checkDirectory(root)
        let tmp = root.appendingPathComponent(".state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard
            FileManager.default.createFile(
                atPath: tmp.path, contents: try JSONEncoder().encode(state),
                attributes: [.posixPermissions: 0o600]), rename(tmp.path, index.path) == 0
        else {
            throw Problem(L10n.t("error.kernelStore.saveFailed"))
        }
    }

    func available(_ item: KernelArtifact) -> Bool {
        if item.bundled { return item == bundled && FileManager.default.isExecutableFile(atPath: bundledURL.path) }
        let url = url(for: item)
        return item.arch == KernelUpdater.arch && url.resolvingSymlinksInPath().path == url.path
            && FileManager.default.isExecutableFile(atPath: url.path)
            && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    public func verifiedURL(_ item: KernelArtifact) async throws -> URL {
        guard available(item) else { throw Problem(L10n.t("error.kernelStore.unavailable")) }
        let file = url(for: item)
        if !item.bundled {
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 128 * 1024 * 1024,
                KernelUpdater.hash(try Data(contentsOf: file, options: .mappedIfSafe)) == item.digest
            else { throw Problem(L10n.t("error.kernelStore.integrityFailed")) }
        }
        return file
    }

    func install(_ data: Data, version: KernelVersion) async throws -> KernelArtifact {
        try prepare()
        let id = UUID()
        let artifact = KernelArtifact(
            downloadID: id, version: version,
            digest: KernelUpdater.hash(data), arch: KernelUpdater.arch)
        let temp = root.appendingPathComponent("staging/\(id.uuidString)")
        try checkDirectory(temp, create: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = temp.appendingPathComponent("mihomo")
        try data.write(to: file, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        try await KernelUpdater.verifyVersion(at: file, expected: version)
        try Task.checkCancellation()
        guard KernelUpdater.hash(try Data(contentsOf: file, options: .mappedIfSafe)) == artifact.digest else {
            throw Problem(L10n.t("error.kernelStore.stagedChanged"))
        }
        try checkDirectory(root.appendingPathComponent("versions"))
        try FileManager.default.moveItem(at: temp, to: url(for: artifact).deletingLastPathComponent())
        return artifact
    }

    // Never enumerate or recursively delete the user's external binaries.
    func remove(_ artifact: KernelArtifact) {
        guard !artifact.bundled else { return }
        let file = url(for: artifact)
        guard file.resolvingSymlinksInPath().path == file.path else { return }
        _ = unlink(file.path)
        _ = rmdir(file.deletingLastPathComponent().path)
    }
}

import ClashCore
import Darwin
import Foundation

/// Share only Mihomo's geographic databases with an isolated validation run.
/// Keep provider data, selections, credentials and generated YAML revision-local.
struct PreflightCache: Sendable {
    private let revision: URL
    private let scratch: URL

    init?(directory: URL, temporary: URL, profile: Profile) {
        guard let id = profile.revision else { return nil }
        let path = "revisions/" + id.uuidString
        revision = directory.resolvingSymlinksInPath().appendingPathComponent(path)
        scratch = temporary.resolvingSymlinksInPath().appendingPathComponent(path)
    }

    func seed() async {
        copyMissing(from: revision, to: scratch)
    }

    func saveDownloads() async {
        copyMissing(from: scratch, to: revision)
    }

    private func copyMissing(from source: URL, to destination: URL) {
        let fm = FileManager.default
        guard source.resolvingSymlinksInPath().path == source.path else { return }
        for database in GeoDatabase.allCases {
            let name = database.rawValue
            let file = source.appendingPathComponent(name)
            let target = destination.appendingPathComponent(name)
            guard
                let values = try? file.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                values.isRegularFile == true, values.isSymbolicLink == false,
                let size = values.fileSize, (1...128 * 1024 * 1024).contains(size),
                !fm.fileExists(atPath: target.path)
            else { continue }
            let parent = destination.deletingLastPathComponent()
            guard parent.resolvingSymlinksInPath().path == parent.path,
                destination.resolvingSymlinksInPath().path == destination.path
            else { return }
            let staging = destination.appendingPathComponent(".geo-" + UUID().uuidString)
            do {
                try Engine.directory(destination)
                defer { try? fm.removeItem(at: staging) }
                try fm.copyItem(at: file, to: staging)
                // A concurrent update must win. Never share a writable inode with the running core.
                _ = renamex_np(staging.path, target.path, UInt32(RENAME_EXCL))
            } catch {
                // A cache miss is safe. Mihomo still validates or downloads the required database.
                continue
            }
        }
    }
}

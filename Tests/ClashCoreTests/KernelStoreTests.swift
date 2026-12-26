import Foundation
import Testing

@testable import ClashCore

private func fixture(_ dir: URL) -> KernelStore {
    KernelStore(directory: dir, bundledURL: URL(fileURLWithPath: "/usr/bin/true"), version: KernelVersion("1.0.0")!)
}

private func file(_ store: KernelStore, _ version: String) throws -> KernelArtifact {
    let content = Data(version.utf8)
    let item = KernelArtifact(
        downloadID: UUID(), version: KernelVersion(version)!,
        digest: KernelUpdater.hash(content), arch: KernelUpdater.arch)
    let path = store.url(for: item)
    try Engine.directory(path.deletingLastPathComponent())
    try content.write(to: path)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    return item
}

@MainActor @Test func kernelMigrationAndRetention() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = fixture(dir)
    let first = KernelManager(store: store, legacyPath: "/legacy")
    #expect(first.managed && first.state.externalPath == "/legacy")
    #expect(first.state.due(at: Date()))
    try first.select(.external, externalPath: "/mine")
    let manager = KernelManager(store: store, legacyPath: "/changed")
    #expect(!manager.managed && manager.path == "/mine")
    #expect(!manager.state.due(at: Date()))
    try manager.select(.managed)
    let a = try file(store, "1.1.0")
    let b = try file(store, "1.2.0")
    let c = try file(store, "1.3.0")
    for item in [a, b, c] {
        try manager.stage(item)
        #expect(manager.selected != item)
        let id = try manager.beginTrial()
        #expect(manager.selected == item)
        #expect(throws: Problem.self) { try manager.finish(UUID(), commit: true) }
        try manager.finish(id, commit: true)
    }
    #expect(!store.available(a))
    #expect(manager.alternatives == [b, store.bundled])
    try manager.stage(b, rollback: true)
    try manager.finish(manager.beginTrial(), commit: true)
    #expect(manager.state.mutedThrough == c.version)
    #expect(manager.state.current == b)
    let current = try await store.verifiedURL(b)
    try Data("tampered".utf8).write(to: current)
    await #expect(throws: Problem.self) { try await store.verifiedURL(b) }
    try FileManager.default.removeItem(at: current)
    #expect(KernelManager(store: store).state.current == c)
}

@MainActor @Test func kernelInterruptedTrialAndDamagedIndex() throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = fixture(dir)
    let manager = KernelManager(store: store)
    let candidate = try file(store, "2.0.0")
    try manager.stage(candidate)
    #expect(KernelManager(store: store).state.pending == candidate)
    _ = try manager.beginTrial()
    let restored = KernelManager(store: store)
    #expect(restored.selected == store.bundled)
    #expect(restored.state.pending == nil && restored.state.trial == nil)
    #expect(!store.available(candidate))
    let index = store.root.appendingPathComponent("state.json")
    try Data("bad".utf8).write(to: index)
    let damaged = KernelManager(store: store)
    #expect(damaged.readOnly && damaged.selected == store.bundled)
    #expect(try Data(contentsOf: index) == Data("bad".utf8))
}

@MainActor @Test func kernelSymlinkCannotDeleteExternalFile() throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = fixture(dir)
    let manager = KernelManager(store: store)
    let item = try file(store, "2.1.0")
    try manager.stage(item)
    let target = dir.appendingPathComponent("external")
    try FileManager.default.moveItem(at: store.url(for: item), to: target)
    try FileManager.default.createSymbolicLink(at: store.url(for: item), withDestinationURL: target)
    #expect(!store.available(item))
    try manager.cancelPending()
    #expect(FileManager.default.fileExists(atPath: target.path))
}

@MainActor @Test func kernelDamagedDownloadFallsBack() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = fixture(dir)
    let manager = KernelManager(store: store)
    let candidate = try file(store, "2.0.0")
    try manager.stage(candidate)
    try manager.finish(manager.beginTrial(), commit: true)
    try Data("bad".utf8).write(to: store.url(for: candidate))
    try await manager.recoverInvalidDownload()
    #expect(manager.selected == store.bundled)
    #expect(manager.state.previous == nil)
    #expect(manager.notice != nil)
}

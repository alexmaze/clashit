import ClashCore
import ClashL10n
import Foundation
import Testing

@testable import Clashit

@Test func geoStoreRejectsRedirectsAndStaleReplacements() throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let store = GeoStore(directory: root, revision: UUID())
    let other = GeoStore(directory: root, revision: UUID())
    let test = Data("first".utf8)
    try store.install(test, database: .country, replacing: nil)
    let info = try #require(try store.info(.country))
    #expect(info.size == test.count)
    #expect(try other.info(.country) == nil)
    let newer = Data("changed".utf8)
    try store.install(newer, database: .country, replacing: info)
    #expect(throws: Problem.self) { try store.install(test, database: .country, replacing: info) }
    #expect(throws: Problem.self) { try store.trash(.country, expected: info) }
    let file = try store.file(.country)
    #expect(try Data(contentsOf: file) == newer)
    try fm.createSymbolicLink(at: store.file(.site), withDestinationURL: file)
    #expect(throws: Problem.self) { try store.install(test, database: .site, replacing: nil) }
    try fm.createSymbolicLink(
        at: other.file(.country).deletingLastPathComponent(), withDestinationURL: file.deletingLastPathComponent())
    #expect(throws: Problem.self) { try other.info(.country) }
    #expect(try Data(contentsOf: file) == newer)
}

@MainActor @Test func geoPageSelectsPendingWithoutChangingTheActiveProfile() throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    try client.preview([Profile(name: "Current", yaml: Profile.example)])
    let current = client.active
    let id = try #require(try client.library.stage(Profile(name: "Pending", yaml: Profile.example)))
    client.showGeo(id)
    #expect(client.page == .geo && client.geoRevision == id && client.managesGeo(id))
    #expect(client.active == current)
    client.library.discard(id)
    #expect(!client.managesGeo(id))
}

private let geoCore = ProcessInfo.processInfo.environment["CLASHIT_TEST_MIHOMO"] ?? Engine.defaultPath

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: geoCore)))
func geoImportRejectsInvalidDataOffline() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Engine.directory(dir)
    let store = GeoStore(directory: dir, revision: UUID())
    let source = dir.appendingPathComponent("bad.dat")
    let data = Data("<html>Sign in required</html>".utf8)
    try data.write(to: source)
    for db in GeoDatabase.allCases {
        await #expect(throws: Problem.self) { _ = try await store.validated(db, source: source, core: geoCore) }
        #expect(try store.info(db) == nil)
    }
    #expect(try Data(contentsOf: source) == data)
}

@Test(
    .enabled(if: ProcessInfo.processInfo.environment["CLASHIT_GEO_DOWNLOAD_TEST"] == "1"),
    arguments: GeoDatabase.allCases)
func geoRoundTrip(_ db: GeoDatabase) async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = GeoStore(directory: dir, revision: UUID())
    let data = try await store.validated(db, source: nil, core: geoCore)
    try store.install(data, database: db, replacing: nil)
    let source = try store.file(db)
    let imported = try await store.validated(db, source: source, core: geoCore)
    #expect(data == imported)
    if db == .country || db == .asn {
        let wrong: GeoDatabase = db == .asn ? .country : .asn
        await #expect(throws: Problem.self) { _ = try await store.validated(wrong, source: source, core: geoCore) }
    }
}

@Test func geoRulesSelectCorrectDatabase() throws {
    for mode in [false, true] {
        let profile = Profile(
            name: "Geo",
            yaml: """
                geodata-mode: \(mode)
                rules:
                  - GEOIP,CN,DIRECT,no-resolve
                  - IP-ASN,13335,DIRECT
                  - GEOSITE,cn,DIRECT
                  - MATCH,DIRECT
                """)
        let refs = GeoDatabase.referenced(in: try OfflineProfile(profile))
        #expect(refs == [mode ? .ip : .country, .site, .asn])
    }
    #expect(try GeoDatabase.referenced(in: OfflineProfile(.local)).isEmpty)
}

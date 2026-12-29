import CryptoKit
import Foundation
import Testing

@testable import ClashCore
@testable import Clashit

private let processTestCore =
    ProcessInfo.processInfo.environment["CLASHIT_TEST_APP"].map { $0 + "/Contents/MacOS/mihomo" }
    ?? Engine.defaultPath

@MainActor @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: processTestCore)))
func processLookupChangesLiveAndPersists() async throws {
    let suite = "ClashitTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let dir = URL.temporaryDirectory.appendingPathComponent(suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }
    let key = SymmetricKey(size: .bits256)
    let vault = ProfileStore(directory: dir, key: { _ in key })
    let store = KernelStore(
        directory: dir, bundledURL: URL(fileURLWithPath: processTestCore), version: KernelVersion("1.19.36")!)
    func makeClient() throws -> Client {
        Client(
            directory: dir, storage: vault, localPort: try Engine.freePort(), kernelStore: store,
            processDefaults: defaults)
    }
    func toggle(_ client: Client, _ enabled: Bool) async throws {
        client.setAlwaysFindProcess(enabled)
        for _ in 0..<200 where client.busy { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!client.busy && client.processLookupError == nil)
        #expect(client.alwaysFindProcess == enabled)
    }

    func checkConnection(_ api: Controller, port: Int, identified: Bool) async throws {
        _ = try await Loopback.run(port: port, rounds: 1) { flow in
            // Inspect raw metadata before the app attributes its own loopback probe.
            // The local accept can complete before the controller publishes the flow.
            var connection: Statistics.Connection?
            for attempt in 0..<10 {
                let snapshot = try? await api.statistics()
                connection = snapshot?.connections?.first { $0.metadata.sourcePort == String(flow.source) }
                if connection != nil || attempt == 9 { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            #expect(connection != nil)
            #expect((connection?.metadata.process?.isEmpty == false) == identified)
        }
    }

    let client = try makeClient()
    defer { client.forceStop() }
    #expect(!client.alwaysFindProcess)
    try await client.start()
    let item = try #require(client.launch)
    #expect(try await item.api.processMode() == "strict")
    try await checkConnection(item.api, port: client.port, identified: false)
    try await toggle(client, true)
    try await checkConnection(item.api, port: client.port, identified: true)
    #expect(try await item.api.processMode() == "always")
    #expect(client.launch?.process === item.process && item.process.isRunning)
    try await item.reload(client.active)
    #expect(try await item.api.processMode() == "always")
    try client.stop()

    let reopened = try makeClient()
    defer { reopened.forceStop() }
    #expect(reopened.alwaysFindProcess)
    try await reopened.start()
    let api = try #require(reopened.launch?.api)
    #expect(try await api.processMode() == "always")
    try await toggle(reopened, false)
    #expect(try await api.processMode() == "strict")
    try await checkConnection(api, port: reopened.port, identified: false)
    try reopened.stop()

    try await toggle(reopened, true)
    reopened.trialProfile = Profile(name: "Explicit", yaml: Profile.example + "\nfind-process-mode: off")
    try await reopened.start()
    let explicit = try #require(reopened.launch?.api)
    #expect(try await explicit.processMode() == "off")
    try await toggle(reopened, false)
    #expect(try await explicit.processMode() == "off")
}

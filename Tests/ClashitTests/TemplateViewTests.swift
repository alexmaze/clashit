import ClashL10n
import CryptoKit
import SwiftUI
import Testing

@testable import ClashCore
@testable import Clashit

@MainActor @Test func templateViewsAndPendingModeSwitch() async throws {
    _ = NSApplication.shared
    let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let key = SymmetricKey(size: .bits256)
    let store = ProfileStore(directory: directory) { _ in key }
    let client = Client(directory: directory, storage: store)
    let source = Profile(
        name: String(repeating: "BAN ", count: 15),
        yaml: "proxies: [{name: Single, type: http, server: 127.0.0.1, port: 8080}]")
    try await client.stage(source, downloaded: false, manual: false)
    let pending = try #require(client.library.pending.first?.profile)
    let draft = client.library.suggested(for: pending)
    let candidate = try client.reviewMode(pending, template: draft, inheritHosts: false)
    #expect(!client.running && client.library.current == nil)
    #expect(client.library.pending.count == 1)
    #expect(try store.library().templates == [draft])
    for language in [AppLanguage.en, .zhHans] {
        await Localization.shared.withMainLanguage(language) {
            let mode = NSHostingView(rootView: ProfileModeSheet(client: client, source: candidate) { _ in })
            let editor = NSHostingView(rootView: TemplateEditor(client: client, initial: draft) {})
            let review = NSHostingView(rootView: ProfileReview(client: client, profile: candidate))
            #expect(mode.fittingSize == NSSize(width: 660, height: 630))
            #expect(editor.fittingSize == NSSize(width: 775, height: 590))
            #expect(review.fittingSize == NSSize(width: 660, height: 620))
        }
    }
    let back = try client.reviewMode(candidate, template: nil, inheritHosts: false)
    #expect(back.template == nil && back.yaml == source.yaml)
    #expect(throws: Problem.self) { try client.reviewMode(candidate, template: draft, inheritHosts: true) }
    #expect(!client.running && client.library.current == nil)
}

// A private inner core supplies the only node. Only the public HTTPS probe
// goes off-machine. No system proxy, TUN helper or user profile is involved.
@MainActor
@Test(
    .enabled(
        if: ProcessInfo.processInfo.environment["CLASHIT_NETWORK_TEST"] == "1"
            && ProcessInfo.processInfo.environment["CLASHIT_TEST_APP"] != nil))
func verifiedTemplateActivationAndRecovery() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let key = SymmetricKey(size: .bits256)
    let store = ProfileStore(directory: dir) { _ in key }
    let path = try #require(ProcessInfo.processInfo.environment["CLASHIT_TEST_APP"])
    let app = try #require(Bundle(path: path))
    let kernel = KernelStore.application(directory: dir, app: app)
    let client = Client(directory: dir, storage: store, localPort: try Engine.freePort(), kernelStore: kernel)
    client.probeTarget = .standard
    let port = try Engine.freePort()
    let inner = try await Engine.prepare(profile: .local, path: client.path, directory: dir, port: port) { _ in }
    defer {
        inner.stop()
        client.forceStop()
    }
    _ = try await inner.start()
    let source = Profile(
        name: "Fixture",
        yaml: """
            hosts:
              entry.test: 127.0.0.1
            proxies:
              - {name: Single, type: http, server: entry.test, port: \(port)}
            rules: ["MATCH,Single"]
            """)
    try await client.stage(source, downloaded: false, manual: false)
    let pending = try #require(client.library.pending.first?.profile)
    let first = client.library.suggested(for: pending)
    let target = try client.reviewMode(pending, template: first, inheritHosts: false)
    let revision = try #require(target.revision)
    func finishOperation() async throws {
        for _ in 0..<1500 where client.busy { try await Task.sleep(for: .milliseconds(40)) }
        try #require(!client.busy)
    }
    client.apply(target, consent: nil, mode: .rule, globalNode: nil)
    try await finishOperation()
    #expect(client.active.template == first)
    await client.exitCheck?.value
    #expect(client.library.evidence[revision]?.checks.contains(L10n.t("activation.check.dnsPeerMatch")) == true)
    let original = try #require(client.launch)
    var broken = first
    broken.groups.append(RouteGroup(name: "Single", target: "DIRECT"))
    try client.publish(broken, apply: false)
    #expect(original.process === client.launch?.process)
    try client.stop()
    client.toggle()
    try await finishOperation()
    #expect(client.running && client.active.template == first && client.library.isSkipped(client.active))
    var repaired = try #require(client.library.templates.first)
    repaired.groups.removeLast()
    repaired.rules.append(SharedRule(expression: "DOMAIN,private.test", target: "REJECT"))
    try client.publish(repaired, apply: false)
    try client.stop()
    client.toggle()
    try await finishOperation()
    #expect(client.running && client.active.template?.version == 3)
    #expect(client.rules.first?.payload == "private.test")
    #expect(try store.library().current == client.active)
    let back = try client.reviewMode(client.active, template: nil, inheritHosts: false)
    client.apply(back, consent: nil, mode: .rule, globalNode: nil)
    try await finishOperation()
    #expect(client.active.template == nil && client.active.yaml == source.yaml)
}

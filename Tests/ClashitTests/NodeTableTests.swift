import ClashCore
import SwiftUI
import Testing

@testable import Clashit

private func nodeFixture() throws -> [String: Proxy] {
    try JSONDecoder().decode(
        [String: Proxy].self,
        from: Data(
            """
            {
              "Main":{"name":"Main","type":"Selector","now":"A","all":["A","B","C","D"]},
              "Auto":{"name":"Auto","type":"URLTest","now":"B","all":["A","B"]},
              "A":{"name":"A","type":"Shadowsocks","udp":true},
              "B":{"name":"B","type":"VMess"}
            }
            """.utf8))
}

@Test func nodeOrderRespectsSearchAndStableTies() throws {
    let proxies = try nodeFixture()
    let groups = try ["Main", "Auto"].map { name in try #require(proxies[name]) }
    func sections(_ group: String, _ term: String, _ delays: [String: Int]? = nil) -> [[String]] {
        NodeGroup.sections(groups, groupFilter: group, query: term, delays: delays).map(\.names)
    }
    #expect(sections("", "") == [["A", "B", "C", "D"], ["A", "B"]])
    #expect(sections("", "b") == [["B"], ["B"]])
    #expect(sections("Auto", "c").isEmpty)
    #expect(sections("Main", "", ["A": 80, "B": 12, "C": 12, "D": 0]) == [["B", "C", "A", "D"]])
}

@MainActor @Test func unchangedReadbackConfirmsWithoutPublishingNodes() throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    client.applyProxySnapshot(try nodeFixture(), request: 1)
    client.markUnconfirmed("Main", requested: "B", error: URLError(.timedOut))
    withObservationTracking {
        _ = client.proxies
        _ = client.groups
    } onChange: {
        Issue.record("An identical snapshot republished the node collection")
    }
    for request in 2...9 { client.applyProxySnapshot(try nodeFixture(), request: request) }
    #expect(client.unconfirmedGroups.isEmpty && client.inlineIssue == nil)
    client.applyProxySnapshot([:], request: 8)
    #expect(client.proxies["Main"]?.now == "A")
}

@MainActor @Test func singleMeasurementUpdatesAllOccurrencesOnly() throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    client.proxies = try nodeFixture()
    let groups = NodeGroup.sections(client.groups, groupFilter: "", query: "", delays: nil)
    func items(_ name: String) -> [NodeItem] {
        groups.map { NodeItem(client: client, group: $0, name: name, layout: .grid) }
    }
    let before = items("B")
    client.record(.success(42), for: "A")
    #expect(items("A").map(\.delay) == [42, 42])
    #expect(items("A").filter(\.selectable).map(\.group) == ["Main"])
    #expect(items("B") == before)
    client.record(.failure(.timeout), for: "A")
    #expect(items("A").allSatisfy { $0.delay == nil && $0.failure == .timeout })
    #expect(items("B") == before)
}

@MainActor @Test func batchUpdatesBadgesBeforeSortingAndDropsLateResults() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    client.proxies = try nodeFixture()
    client.delays = ["A": 10, "B": 20]
    func order() -> [String] {
        NodeGroup.sections(client.groups, groupFilter: "Main", query: "", delays: client.rankingDelays)
            .first?.names ?? []
    }
    client.runBatch(["A", "B", "REJECT"]) { name in
        if name == "A" { return .success(50) }
        try? await Task.sleep(for: .seconds(5))
        return .success(99)
    }
    let pending = try #require(client.batch)
    defer { pending.cancel() }
    for _ in 0..<100 where client.testing.contains("A") { try await Task.sleep(for: .milliseconds(5)) }
    #expect(client.testing == ["B"])
    #expect(client.delays["A"] == 50)
    #expect(order() == ["A", "B", "C", "D"])
    client.cancelBatch()
    #expect(order() == ["B", "A", "C", "D"])
    #expect(client.testing.isEmpty)
    client.runBatch(["A", "B"]) { name in name == "A" ? .success(5) : .failure(.timeout) }
    let completed = try #require(client.batch)
    await pending.value
    await completed.value
    #expect(client.batch == nil && client.testing.isEmpty)
    #expect(client.delays == ["A": 5] && client.failures["B"] == .timeout)
    #expect(order() == ["A", "B", "C", "D"])
    client.resetTests()
    #expect(client.rankingDelays.isEmpty)
}

@MainActor @Test func nodeTableResizesFiltersAndCollapses() async throws {
    _ = NSApplication.shared
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    client.proxies = try nodeFixture()
    func root(_ layout: NodeLayout, folded: Set<String> = [], query: String = "") -> NodeTable {
        let groups = NodeGroup.sections(client.groups, groupFilter: "", query: query, delays: nil)
        return NodeTable(client: client, groups: groups, layout: layout, collapsed: .constant(folded))
    }
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 770, height: 500),
        styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: root(.list))
    window.contentView = host
    func table(in view: NSView) -> NSTableView? {
        if let t = view as? NSTableView { return t }
        for child in view.subviews { if let t = table(in: child) { return t } }
        return nil
    }
    func check(_ expected: Int) async throws {
        for _ in 0..<30 {
            host.layoutSubtreeIfNeeded()
            if table(in: host)?.numberOfRows == expected { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(table(in: host)?.numberOfRows == expected)
    }
    try await check(8)
    host.rootView = root(.list, folded: ["Main"])
    try await check(4)
    host.rootView = root(.grid)
    try await check(5)
    window.setContentSize(NSSize(width: 980, height: 500))
    try await check(4)
    host.rootView = root(.grid, query: "d")
    try await check(2)
    host.rootView = root(.grid, query: "none")
    try await check(0)
    host.rootView = root(.list)
    try await check(8)
}

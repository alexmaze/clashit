import ClashCore
import ClashL10n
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
        NodeGroup.live(groups).filter { group.isEmpty || $0.name == group }
            .map { $0.matching(term).ranked(by: delays ?? [:]).names }.filter { !$0.isEmpty }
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
    let groups = NodeGroup.live(client.groups)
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
        NodeGroup.live(client.groups).first { $0.name == "Main" }?.ranked(by: client.rankingDelays).names ?? []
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

@MainActor @Test func nodeTableResizesFiltersAndSwitchesGroups() async throws {
    _ = NSApplication.shared
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    client.proxies = try nodeFixture()
    func root(_ layout: NodeLayout, name: String = "Main", query: String = "") -> NodeTable {
        let group = NodeGroup.live(client.groups).first { $0.name == name }!
        return NodeTable(client: client, group: group.matching(query), layout: layout)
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
    try await check(4)
    host.rootView = root(.list, name: "Auto")
    try await check(2)
    host.rootView = root(.grid)
    try await check(2)
    window.setContentSize(NSSize(width: 980, height: 500))
    try await check(1)
    host.rootView = root(.list, query: "d")
    try await check(1)
    host.rootView = root(.grid, query: "none")
    try await check(0)
    host.rootView = root(.list)
    try await check(4)
}

private func manyGroups(_ count: Int) -> [NodeGroup] {
    (1...count).map { i in
        NodeGroup(name: "Group \(i)", type: "Selector", names: (1...300).map { "node-\(i)-\($0)" })
    }
}

@MainActor @Test func nodeNavigationFitsAvailableSpace() async {
    for lang in [AppLanguage.zhHans, .en] {
        await Localization.shared.withMainLanguage(lang) {
            let six = manyGroups(6)
            #expect(NodeNavigation.style(groups: [], width: 1000) == .single)
            #expect(NodeNavigation.style(groups: manyGroups(1), width: 980) == .single)
            #expect(NodeNavigation.style(groups: six, width: 980) == .tabs)
            #expect(NodeNavigation.style(groups: six, width: 510) == .sidebar)
            #expect(NodeNavigation.style(groups: manyGroups(7), width: 2000) == .sidebar)
            let long = NodeGroup(
                name: String(repeating: "長名稱 · Long group ", count: 10), type: "Selector", names: ["One"])
            #expect(NodeNavigation.style(groups: manyGroups(2) + [long], width: 700) == .sidebar)
        }
    }
}

@Test func nodeSearchPreservesScopeAndMatchesAcrossGroups() throws {
    let groups = manyGroups(30)
    let saved = NodeDestination.group("Group 23")
    let match = NodeResults(groups: groups, query: "NODE-12-1", saved: saved, temporary: nil)
    #expect(match.groups.count == 30)
    #expect(match.current?.name == "Group 12")
    #expect(match.targets.count == 111)
    #expect(match.groups[22].count == 0)
    #expect(match.visible.count == 1)
    let switched = NodeResults(groups: groups, query: "-300", saved: saved, temporary: .group("Group 29"))
    #expect(switched.targets == ["node-29-300"])
    let cleared = NodeResults(groups: groups, query: "", saved: saved, temporary: switched.selection)
    #expect(cleared.selection == saved)
    #expect(cleared.targets.count == 300)
    let overview = NodeResults(groups: groups, query: "-300", saved: .overview, temporary: nil)
    #expect(overview.targets.count == 30)
    let none = NodeResults(groups: groups, query: "unmatched", saved: saved, temporary: nil)
    #expect(!none.canTest && none.visible.isEmpty)
}

@Test func nodeBrowsingStateIsSeparateFromProxySelections() throws {
    let groups = NodeGroup.live(try nodeFixture().values.sorted { $0.name < $1.name })
    let profile = Profile(name: "Fixture", yaml: Profile.example)
    var custom = profile
    custom.template = RuleTemplate.balanced.copy()
    var other = custom
    other.template = RuleTemplate.balanced.copy()
    var template = RuleTemplate.balanced.copy()
    template.groups[0].name = "Main"
    template.groups[1].name = "Auto"
    let proxies = try nodeFixture().values.sorted { $0.name < $1.name }
    #expect(NodeGroup.live(proxies, template: template).map(\.name) == ["Main", "Auto"])
    let key = NodeDestination.key(for: custom)
    #expect(key != NodeDestination.key(for: profile))
    #expect(key != NodeDestination.key(for: other))
    #expect(key != NodeDestination.key(for: Profile(name: "Fixture", yaml: profile.yaml)))
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let picked = NodeDestination.group("Auto")
    defaults.set(picked.preference, forKey: key)
    custom.revision = UUID()
    let value = try #require(UserDefaults(suiteName: suite)?.string(forKey: NodeDestination.key(for: custom)))
    #expect(value != "Auto")
    #expect(NodeDestination.restore(value, groups: groups, preferred: "Main") == picked)
    #expect(
        NodeDestination.restore(value, groups: groups.filter { $0.name != "Auto" }, preferred: nil)
            == .group("Main"))
    #expect(NodeDestination.restore("", groups: groups, preferred: nil) == .group("Main"))
    #expect(NodeDestination.restore("", groups: groups, preferred: "Auto") == picked)
    #expect(
        NodeDestination.restore(NodeDestination.overview.preference, groups: groups, preferred: "Main") == .overview
    )
}

@Test func offlineGroupsIncludeUnloadedProviders() throws {
    let offline = try OfflineProfile(
        Profile(
            name: "Preview",
            yaml: """
                proxy-providers: {Remote: {type: http}}
                proxy-groups:
                  - {name: Main, type: select, proxies: [DIRECT], use: [Remote]}
                  - {name: Pool, type: url-test, use: [Remote]}
                  - {name: Hidden, type: select, hidden: true, proxies: [DIRECT]}
                """))
    let groups = NodeGroup.preview(offline)
    #expect(groups.map(\.name) == ["Main", "Pool"])
    let byName = NodeResults(
        groups: groups, query: "main", saved: .group("Pool"), temporary: nil, matchGroupNames: true)
    #expect(byName.current?.names == ["DIRECT"])
    let result = NodeResults(groups: groups, query: "remote", saved: .group("Pool"), temporary: nil)
    #expect(result.current?.providers == ["Remote"])
    #expect(result.visible.count == 2)
    #expect(result.targets.isEmpty)
}

@MainActor @Test func largeNodeBrowserOnlyHostsOneGroup() async throws {
    _ = NSApplication.shared
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let groups = manyGroups(30)
    defaults.set(NodeDestination.group("Group 24").preference, forKey: NodeDestination.key(for: client.active))
    let browser = NodeBrowser(client: client, groups: groups, layout: .constant(.list)).defaultAppStorage(defaults)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 690, height: 510), styleMask: [.borderless], backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: browser)
    window.contentView = host
    func tables(_ view: NSView) -> [NSTableView] {
        if let table = view as? NSTableView { return [table] }
        return view.subviews.flatMap { tables($0) }
    }
    func check(_ count: Int) async throws {
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            if tables(host).map(\.numberOfRows) == [count] { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(tables(host).map(\.numberOfRows) == [count])
    }
    try await check(300)
    client.filter = "node-30-300"
    try await check(1)
    client.filter = ""
    try await check(300)
    #expect(client.proxies.isEmpty && client.switchingGroups.isEmpty && !client.running)
}

@MainActor @Test func overviewAndSelectedGroupBenchmarkScope() async throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    let proxies = try nodeFixture()
    let groups = NodeGroup.live(Array(proxies.values))
    let overview = NodeResults(groups: groups, query: "", saved: .overview, temporary: nil)
    let group = NodeResults(groups: groups, query: "B", saved: .group("Auto"), temporary: nil)
    actor ProbeLog {
        var names: [String] = []
        func record(_ name: String) { names.append(name) }
    }
    for (scope, expected) in [(overview, ["A", "B", "C", "D"]), (group, ["B"])] {
        let calls = ProbeLog()
        client.runBatch(scope.targets) { name in
            await calls.record(name)
            return .success(20)
        }
        let pending = try #require(client.batch)
        await pending.value
        #expect(await calls.names.sorted() == expected)
    }
}

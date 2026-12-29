import ClashCore
import ClashL10n
import CryptoKit
import SwiftUI

struct NodeGroup: Equatable, Identifiable {
    let name: String
    let type: String
    var names: [String]
    var providers: [String] = []
    var id: String { name }
    var count: Int { names.count + providers.count }

    static func live(_ proxies: [Proxy], template: RuleTemplate? = nil, global: Bool = false) -> [Self] {
        let visible: [Self] = proxies.compactMap { p in
            guard let members = p.all, p.hidden != true else { return nil }
            return Self(name: p.name, type: p.type, names: members)
        }
        guard let template else { return visible }
        var positions = [String: Int]()
        for (index, group) in template.groups.enumerated() { positions[group.name] = index }
        if global { positions["GLOBAL"] = -1 }
        return visible.sorted { (positions[$0.name] ?? .max) < (positions[$1.name] ?? .max) }
    }

    static func preview(_ profile: OfflineProfile) -> [Self] {
        var seen = Set<String>()
        return profile.groups.compactMap { group in
            guard !group.hidden, seen.insert(group.name).inserted else { return nil }
            return Self(name: group.name, type: group.type, names: group.members, providers: group.providers)
        }
    }

    var typeLabel: String {
        switch type.lowercased() {
        case "selector", "select": L10n.t("proxies.group.manual")
        case "urltest", "url-test": L10n.t("offline.groupType.urlTest")
        case "fallback": L10n.t("offline.groupType.fallback")
        case "loadbalance", "load-balance": L10n.t("offline.groupType.loadBalance")
        default: type
        }
    }

    func matching(_ query: String) -> Self {
        guard !query.isEmpty else { return self }
        var copy = self
        copy.names = names.filter { $0.localizedCaseInsensitiveContains(query) }
        copy.providers = providers.filter { $0.localizedCaseInsensitiveContains(query) }
        return copy
    }

    func ranked(by delays: [String: Int]) -> Self {
        func rank(_ name: String) -> Int {
            guard let value = delays[name], value > 0 else { return .max }
            return value
        }
        var copy = self
        copy.names.sort { rank($0) < rank($1) }
        return copy
    }
}

enum NodeDestination: Hashable {
    case overview
    case group(String)

    // Keep supplier-provided names out of the unencrypted preferences file.
    var preference: String {
        switch self {
        case .overview: "overview"
        case .group(let name): Data(SHA256.hash(data: Data(name.utf8))).base64EncodedString()
        }
    }

    static func key(for profile: Profile) -> String { "nodeBrowser." + profile.selectionKey }

    static func restore(_ value: String, groups: [NodeGroup], preferred: String?) -> Self {
        if groups.count > 1 {
            if value == Self.overview.preference { return .overview }
            if !value.isEmpty, let group = groups.first(where: { Self.group($0.name).preference == value }) {
                return .group(group.name)
            }
        }
        if let preferred, groups.contains(where: { $0.name == preferred }) { return .group(preferred) }
        let first =
            groups.first {
                $0.name != "GLOBAL" && ["select", "Selector"].contains($0.type)
            } ?? groups.first { $0.name != "GLOBAL" } ?? groups.first
        return first.map { .group($0.name) } ?? .overview
    }
}

/// Keep every navigation entry in place while searching. Only the current
/// result needs ordering or table rows. A search never writes to preferences.
struct NodeResults {
    let groups: [NodeGroup]
    let selection: NodeDestination
    let searching: Bool

    init(
        groups: [NodeGroup], query: String, saved: NodeDestination, temporary: NodeDestination?,
        matchGroupNames: Bool = false
    ) {
        searching = !query.isEmpty
        guard searching else {
            self.groups = groups
            selection = saved
            return
        }
        let matches = groups.map {
            matchGroupNames && $0.name.localizedCaseInsensitiveContains(query) ? $0 : $0.matching(query)
        }
        self.groups = matches
        let requested = groups.count > 1 ? temporary ?? saved : saved
        if case .group(let name) = requested,
            !matches.contains(where: { $0.name == name && $0.count > 0 }),
            let first = matches.first(where: { $0.count > 0 })
        {
            selection = .group(first.name)
        } else {
            selection = requested
        }
    }

    var current: NodeGroup? {
        guard case .group(let name) = selection else { return nil }
        return groups.first { $0.name == name }
    }
    var visible: [NodeGroup] { searching ? groups.filter { $0.count > 0 } : groups }
    var canTest: Bool {
        if let current { return !current.names.isEmpty }
        return groups.contains { !$0.names.isEmpty }
    }
    var targets: [String] {
        if let current { return current.names }
        // Client.runBatch de-duplicates members shared between groups.
        return groups.flatMap(\.names)
    }
}

enum NodeNavigation: Equatable {
    case single, tabs, sidebar

    @MainActor static func style(groups: [NodeGroup], width: CGFloat) -> Self {
        guard groups.count > 1 else { return .single }
        guard groups.count <= 6 else { return .sidebar }
        let font = NSFont.systemFont(ofSize: InterfaceFont.groupSize, weight: .medium)
        func measure(_ name: String) -> CGFloat {
            ceil((name as NSString).size(withAttributes: [.font: font]).width)
        }
        // Each button has 16 pt of padding and a 4 pt gap. Reserve the badge
        // width against the full group size, independent of the search text.
        let required = groups.reduce(32 + measure(L10n.t("proxies.overview")) + 16) {
            $0 + 20 + measure($1.name) + 6 + badgeWidth($1.count)
        }
        return required <= width ? .tabs : .sidebar
    }
    static func badgeWidth(_ count: Int) -> CGFloat { CGFloat(String(count).count * 8 + 12) }
}

struct NodeBrowser: View {
    let client: Client
    let groups: [NodeGroup]
    let offline: OfflineProfile?
    @Binding var layout: NodeLayout
    @AppStorage private var saved: String
    @LocalState private var temporary: NodeDestination?
    @LocalState private var byDelay = false

    init(client: Client, groups: [NodeGroup], layout: Binding<NodeLayout>, offline: OfflineProfile? = nil) {
        self.client = client
        self.groups = groups
        self.offline = offline
        _layout = layout
        _saved = AppStorage(wrappedValue: "", NodeDestination.key(for: client.active))
    }

    private var preferred: String? {
        if offline == nil && client.mode == .global { return "GLOBAL" }
        if let main = client.active.template?.groups.first(where: { $0.kind == .main }) { return main.name }
        guard offline == nil else { return nil }
        // Follow nested policies to the selector that actually picks the node.
        return client.outlet.route.last { client.proxies[$0]?.type == "Selector" }
    }

    private func choose(_ destination: NodeDestination) {
        if client.filter.isEmpty { saved = destination.preference } else { temporary = destination }
    }

    var body: some View {
        let destination = NodeDestination.restore(saved, groups: groups, preferred: preferred)
        let results = NodeResults(
            groups: groups, query: client.filter, saved: destination, temporary: temporary,
            matchGroupNames: offline != nil)
        VStack(spacing: 0) {
            if offline == nil {
                toolbar(results)
                NodeWarning(client: client)
                Hairline()
            }
            GeometryReader { bounds in
                switch NodeNavigation.style(groups: groups, width: bounds.size.width) {
                case .single:
                    detail(results)
                case .tabs:
                    VStack(spacing: 0) {
                        navigation(results, sidebar: false)
                        Hairline()
                        detail(results)
                    }
                case .sidebar:
                    HStack(spacing: 0) {
                        navigation(results, sidebar: true)
                            .frame(width: min(214, max(164, bounds.size.width * 0.24)))
                            .background(Ink.tone.opacity(0.45))
                        Rectangle().fill(Ink.line).frame(width: 1)
                        detail(results)
                    }
                }
            }
        }.onChange(of: client.filter) {
            if client.filter.isEmpty { temporary = nil }
        }
    }

    private func toolbar(_ results: NodeResults) -> some View {
        HStack(spacing: 10) {
            NodeLayoutPicker(layout: $layout).disabled(results.current == nil)
            ProviderButton(client: client, kind: .proxies)
            Spacer(minLength: 0)
            if results.current != nil {
                TextSegments(label: L10n.t("proxies.sort.label"), selection: $byDelay, options: [false, true]) {
                    L10n.t($0 ? "proxies.sort.latency" : "proxies.sort.default")
                }
            }
            if client.batch != nil {
                Button(L10n.t("proxies.cancelTest", client.testing.count)) { client.cancelBatch() }
            } else {
                Button(
                    L10n.t(results.current == nil ? "proxies.testAll" : "proxies.testGroup"),
                    systemImage: "speedometer"
                ) {
                    client.benchmark(results.targets)
                }.buttonStyle(PrimaryActionStyle()).disabled(!results.canTest || client.busy)
                    .help(L10n.t("proxies.testAllHelp"))
            }
        }.buttonStyle(LightButtonStyle()).padding(.horizontal, 20).padding(.vertical, 10)
    }

    @ViewBuilder private func navigation(_ results: NodeResults, sidebar: Bool) -> some View {
        if sidebar {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        links(results, sidebar: true)
                    }.padding(9)
                }
                .onChange(of: results.selection, initial: true) {
                    reader.scrollTo(results.selection)
                }
            }
        } else {
            HStack(spacing: 4) {
                links(results, sidebar: false)
            }.padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func links(_ results: NodeResults, sidebar: Bool) -> some View {
        let overview = NodeDestination.overview
        Button {
            choose(overview)
        } label: {
            HStack(spacing: 7) {
                if sidebar { Image(systemName: "square.grid.2x2") }
                Text(L10n.t("proxies.overview")).lineLimit(1)
                if sidebar { Spacer(minLength: 0) }
            }.font(InterfaceFont.groupTitle).padding(.horizontal, 4).frame(height: 30)
        }.buttonStyle(LightButtonStyle(selected: results.selection == overview))
            .accessibilityAddTraits(results.selection == overview ? .isSelected : [])
            .id(overview)
        ForEach(results.groups.indices, id: \.self) { index in
            let group = results.groups[index]
            let destination = NodeDestination.group(group.name)
            let chosen = results.selection == destination
            let disabled = results.searching && group.count == 0
            Button {
                choose(destination)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(group.name).font(InterfaceFont.groupTitle)
                            .lineLimit(1).truncationMode(.middle)
                        if sidebar { Spacer(minLength: 0) }
                        Text(String(group.count)).font(.caption.monospacedDigit())
                            .foregroundStyle(chosen ? Ink.active : Ink.sub)
                            .frame(width: NodeNavigation.badgeWidth(groups[index].count), height: 17)
                            .background(Ink.tone, in: Capsule())
                    }
                    if sidebar {
                        Text(choice(for: group) ?? "—").font(.caption)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.sub)
                    }
                }.padding(.horizontal, 4).frame(height: sidebar ? 47 : 30)
            }.buttonStyle(LightButtonStyle(selected: chosen)).disabled(disabled)
                .help([group.name, choice(for: group)].compactMap { $0 }.joined(separator: "\n"))
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .id(destination)
        }
    }

    private func choice(for group: NodeGroup) -> String? {
        if offline != nil { return client.library.remembered(client.active)[group.name] }
        return client.proxies[group.name]?.now
    }

    private func detail(_ results: NodeResults) -> some View {
        Group {
            if results.visible.isEmpty {
                if let offline {
                    OfflineMembers(
                        names: offline.servers.keys.sorted(), providers: offline.providerNames,
                        layout: layout, query: client.filter, clear: { client.filter = "" })
                } else if results.searching {
                    EmptyState(.noMatches, L10n.t("empty.search", client.filter)) {
                        Button(L10n.t("header.search.clear")) { client.filter = "" }
                    }
                } else {
                    EmptyState(
                        .feature(Page.nodes.symbol), L10n.t("proxies.empty"),
                        note: L10n.t("proxies.empty.note"))
                }
            } else if let current = results.current {
                VStack(spacing: 0) {
                    summary(current, link: false)
                    Hairline()
                    if current.count == 0 {
                        EmptyState(.noMatches, L10n.t("proxies.empty.filtered"))
                    } else if offline != nil {
                        OfflineMembers(names: current.names, providers: current.providers, layout: layout)
                            .id(current.name)
                    } else {
                        NodeTable(
                            client: client, group: byDelay ? current.ranked(by: client.rankingDelays) : current,
                            layout: layout)
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results.visible) { group in
                            summary(group, link: true)
                            Hairline()
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func summary(_ group: NodeGroup, link: Bool) -> some View {
        let now = choice(for: group)
        let label = HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(group.name).font(InterfaceFont.groupTitle).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 5) {
                    Text(group.typeLabel)
                    Text("·")
                    Text(L10n.t("count.items", group.count)).monospacedDigit()
                    if !group.providers.isEmpty { Text(L10n.t("offline.providerPending")) }
                }.font(.caption).foregroundStyle(Ink.sub).lineLimit(1)
            }.help(group.name)
            Spacer(minLength: 4)
            if client.switchingGroups.contains(group.name) { ProgressView().controlSize(.small) }
            if client.unconfirmedGroups.contains(group.name) {
                Text(L10n.t("overview.lastKnown")).font(.caption).foregroundStyle(.orange)
            }
            if let now {
                Text(now).foregroundStyle(Ink.sub).lineLimit(1).truncationMode(.middle).help(now)
                if offline == nil, let delay = client.delays[now], delay > 0 {
                    Text("\(delay) ms").font(.caption.monospacedDigit())
                        .foregroundStyle(delay < 300 ? Ink.green : .orange).fixedSize()
                }
            }
            if link { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.quiet) }
        }.frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
        return HStack(spacing: 6) {
            if link {
                Button {
                    choose(.group(group.name))
                } label: {
                    label
                }.buttonStyle(LightButtonStyle())
                if offline == nil {
                    Button {
                        client.benchmark(group.names)
                    } label: {
                        Image(systemName: "speedometer")
                    }
                    .buttonStyle(LightButtonStyle()).disabled(
                        client.batch != nil || client.busy || group.names.isEmpty
                    )
                    .help(L10n.t("proxies.group.testHelp", group.name))
                    .accessibilityLabel(L10n.t("proxies.group.testAccessibility", group.name))
                }
            } else {
                label
            }
        }.padding(.horizontal, link ? 16 : 20).padding(.vertical, 4)
    }
}

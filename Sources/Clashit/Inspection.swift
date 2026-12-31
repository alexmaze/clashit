import ClashCore
import ClashL10n
import SwiftUI
import UniformTypeIdentifiers

enum ConnectionPlaceholder: Equatable {
    case loading, waiting, paused, filtered
    case search(String)

    init(hasSnapshot: Bool, paused: Bool, query: String, filter: ConnectionFilter) {
        if !hasSnapshot && !paused {
            self = .loading
        } else if !query.isEmpty {
            self = .search(query)
        } else if filter != ConnectionFilter() {
            self = .filtered
        } else {
            self = paused ? .paused : .waiting
        }
    }
}

struct Connections: View {
    @Environment(\.liveUpdates) private var liveUpdates
    @Bindable var client: Client
    @LocalState private var selected: String?
    @LocalState private var frozen: [Track]?
    @LocalState private var filter = ConnectionFilter()
    @LocalState private var pending = [String]()
    @LocalState private var confirm = false
    @LocalState private var confirmAll = false
    @LocalState private var bySize = false
    @LocalState private var showFilters = false

    private func resetFilters() {
        filter = ConnectionFilter()
        client.connectionQuery = ""
    }

    private var all: [Track] {
        let live = client.ledger.live.values.sorted { $0.firstSeen > $1.firstSeen }
        return live + client.ledger.recent.reversed()
    }
    var body: some View {
        if !liveUpdates {
            Color.clear
        } else if !client.running {
            EmptyState(
                .feature(Page.connections.symbol), L10n.t("overview.status.stopped"),
                note: L10n.t("requests.idle.note")
            ) {
                PowerButton(client: client)
            }
        } else {
            let records = frozen ?? all
            let filtered = records.filter {
                filter.matches($0.connection) && (client.includeRecent || $0.ended == nil)
                    && (client.connectionQuery.isEmpty
                        || $0.connection.searchable.localizedCaseInsensitiveContains(client.connectionQuery))
            }
            let matching = filtered.filter { $0.ended == nil && client.ledger.live[$0.id] != nil }.map(\.id)
            let rows =
                bySize
                ? filtered.sorted {
                    $0.connection.download + $0.connection.upload > $1.connection.download + $1.connection.upload
                } : filtered
            VStack(spacing: 0) {
                HStack {
                    TextSegments(
                        label: L10n.t("requests.filter.status"), selection: $client.includeRecent,
                        options: [false, true]
                    ) { recent in
                        L10n.t(recent ? "requests.filter.withRecent" : "requests.filter.active")
                    }
                    Text(L10n.t("count.connections", rows.count)).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        showFilters.toggle()
                    } label: {
                        Image(
                            systemName: filter == ConnectionFilter()
                                ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
                        )
                        .font(.system(size: 15)).foregroundStyle(
                            filter == ConnectionFilter() ? Ink.sub : Ink.active)
                    }.buttonStyle(LightButtonStyle(selected: showFilters))
                        .help(L10n.t("requests.filters")).accessibilityLabel(L10n.t("requests.filters"))
                        .accessibilityAddTraits(showFilters ? .isSelected : [])
                    ChoiceMenu(
                        title: bySize ? L10n.t("requests.filter.byTraffic") : L10n.t("requests.filter.newest")
                    ) {
                        Picker(L10n.t("requests.filter.sort"), selection: $bySize) {
                            Text(L10n.t("requests.filter.newest")).tag(false)
                            Text(L10n.t("requests.filter.byTraffic")).tag(true)
                        }.pickerStyle(.inline)
                    }.fixedSize()
                    Button {
                        frozen = frozen == nil ? all : nil
                    } label: {
                        Label(
                            frozen == nil ? L10n.t("common.pause") : L10n.t("common.resume"),
                            systemImage: frozen == nil ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(LightButtonStyle(selected: frozen != nil))
                    Button(L10n.t("requests.action.exportRedacted"), systemImage: "square.and.arrow.up") {
                        export(rows)
                    }.labelStyle(.iconOnly).help(L10n.t("requests.action.exportRedacted")).disabled(rows.isEmpty)
                    Menu {
                        Button(
                            L10n.t("requests.action.disconnectMatching") + "  (\(matching.count))",
                            role: .destructive
                        ) {
                            pending = matching
                            confirm = !pending.isEmpty
                        }.disabled(matching.isEmpty)
                        Button(
                            L10n.t("requests.action.disconnectAll") + "  (\(client.ledger.live.count))",
                            role: .destructive
                        ) {
                            confirmAll = true
                        }.disabled(client.ledger.live.isEmpty)
                    } label: {
                        Label(L10n.t("requests.disconnectMenu"), systemImage: "xmark.circle")
                    }.menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly)
                        .help(L10n.t("requests.disconnectMenu")).disabled(client.busy || client.ledger.live.isEmpty)
                }.buttonStyle(LightButtonStyle()).padding(.horizontal, 20).padding(.vertical, 12).lineLimit(1)
                    .confirmationDialog(
                        L10n.t("count.disconnectMatchingConfirm", pending.count), isPresented: $confirm,
                        titleVisibility: .visible
                    ) {
                        Button(L10n.t("count.disconnectMatchingButton", pending.count), role: .destructive) {
                            disconnect(pending)
                        }
                    }
                    .confirmationDialog(
                        L10n.t("count.disconnectAllConfirm", client.ledger.live.count), isPresented: $confirmAll,
                        titleVisibility: .visible
                    ) {
                        Button(L10n.t("requests.action.disconnectAllButton"), role: .destructive) {
                            client.disconnectAllConnections()
                        }
                    }
                if showFilters {
                    HStack {
                        ChoiceMenu(
                            title: filter.network.isEmpty
                                ? L10n.t("requests.filter.allProtocols") : filter.network.uppercased()
                        ) {
                            Picker(L10n.t("requests.filter.protocol"), selection: $filter.network) {
                                Text(L10n.t("requests.filter.allProtocols")).tag("")
                                Text("TCP").tag("tcp")
                                Text("UDP").tag("udp")
                            }.pickerStyle(.inline)
                        }.fixedSize()
                        TextField(L10n.t("requests.filter.process"), text: $filter.process).modifier(FieldSurface())
                        TextField(L10n.t("requests.filter.policy"), text: $filter.policy).modifier(FieldSurface())
                        Button(L10n.t("common.clear"), action: resetFilters)
                            .disabled(filter == ConnectionFilter() && client.connectionQuery.isEmpty)
                    }.buttonStyle(LightButtonStyle()).padding(.horizontal, 20).padding(.bottom, 12)
                }
                Hairline()
                Table(rows, selection: $selected) {
                    TableColumn(L10n.t("requests.table.destination")) { track in
                        HStack(spacing: 7) {
                            StatusDot(on: track.ended == nil)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.connection.host).lineLimit(1)
                                Text(track.connection.displayProcess).font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4)
                    }.width(min: 145, ideal: 235)
                    TableColumn(L10n.t("requests.table.policyRule")) { track in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.connection.policy)
                            Text(track.connection.match).font(.caption).foregroundStyle(.secondary)
                        }.lineLimit(1)
                    }
                    TableColumn(L10n.t("requests.table.download")) { track in
                        Text(bytes(track.connection.download)).monospacedDigit().frame(
                            maxWidth: .infinity, alignment: .trailing)
                    }.width(84)
                    TableColumn(L10n.t("requests.table.upload")) { track in
                        Text(bytes(track.connection.upload)).monospacedDigit().frame(
                            maxWidth: .infinity, alignment: .trailing)
                    }.width(84)
                    TableColumn("") { track in
                        if track.ended == nil {
                            Button {
                                client.disconnect(track.id)
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.borderless)
                            .help(L10n.t("requests.table.disconnectHelp"))
                            .accessibilityLabel(
                                L10n.t("requests.table.disconnectAccessibility", track.connection.host))
                        }
                    }.width(24)
                }
                .alternatingRowBackgrounds(.disabled).scrollContentBackground(.hidden)
                .overlay {
                    if rows.isEmpty {
                        let state = ConnectionPlaceholder(
                            hasSnapshot: client.stats != nil, paused: frozen != nil,
                            query: client.connectionQuery, filter: filter)
                        switch state {
                        case .loading:
                            ProgressView()
                        case .search(let query):
                            EmptyState(.noMatches, L10n.t("requests.empty.search", query)) {
                                Button(L10n.t("header.search.clear")) { client.connectionQuery = "" }
                            }
                        case .filtered:
                            EmptyState(.noMatches, L10n.t("requests.empty.filtered")) {
                                Button(L10n.t("requests.reset"), action: resetFilters)
                            }
                        case .waiting, .paused:
                            EmptyState(
                                .feature(Page.connections.symbol), L10n.t("requests.empty.title"),
                                note: state == .paused
                                    ? L10n.t("empty.paused") : L10n.t("requests.empty.description")
                            ) {
                                if state == .paused {
                                    Button(L10n.t("common.resume")) { frozen = nil }
                                } else if client.builtIn {
                                    Button(L10n.t("requests.empty.runLoopback")) { client.diagnose() }
                                        .disabled(client.probe != nil)
                                }
                            }
                        }
                    }
                }
                if let track = rows.first(where: { $0.id == selected }) {
                    Hairline()
                    Inspector(client: client, track: track) { selected = nil }
                }
            }
        }
    }
    func disconnect(_ ids: [String]) {
        guard let item = client.launch else { return }
        client.job(L10n.t("requests.job.disconnectMatching")) {
            var success = 0
            var failures = 0
            for id in ids {
                guard client.launch?.process === item.process else { return }
                guard client.ledger.live[id] != nil else { continue }
                do {
                    try await item.api.disconnect(id)
                    success += 1
                } catch { failures += 1 }
            }
            client.toast(L10n.t("requests.toast.disconnectedResult", success, failures))
        }
    }
    func export(_ rows: [Track]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Clashit-Connections.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ConnectionFilter.export(rows).write(to: url, options: .atomic)
            client.toast(L10n.t("requests.toast.exported"))
        } catch { client.report(error) }
    }

}

struct Inspector: View {
    let client: Client
    let track: Track
    let close: () -> Void
    var body: some View {
        let c = track.connection
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(c.host, systemImage: "network").font(InterfaceFont.groupTitle).lineLimit(1)
                Spacer()
                Button(L10n.t("requests.inspector.copyHost")) { client.copy(c.host) }
                if !client.builtIn {
                    Button(L10n.t("requests.inspector.createRule")) { client.ruleTarget = c.host }
                }
                Button(L10n.t("requests.inspector.close"), systemImage: "xmark.circle.fill", action: close)
                    .labelStyle(.iconOnly).buttonStyle(LightButtonStyle()).foregroundStyle(Ink.quiet)
                    .help(L10n.t("requests.inspector.close"))
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                GridRow {
                    Text(L10n.t("requests.inspector.route")).foregroundStyle(.secondary)
                    Text(c.route)
                }
                GridRow {
                    Text(L10n.t("requests.inspector.match")).foregroundStyle(.secondary)
                    Text(c.match.isEmpty ? L10n.t("requests.inspector.noRule") : c.match)
                }
                if let row = client.rules.first(where: { $0.type == c.rule && $0.payload == (c.rulePayload ?? "") })
                {
                    GridRow {
                        Text(L10n.t("template.source")).foregroundStyle(.secondary)
                        Text(client.ruleSource(row))
                    }
                }
                GridRow {
                    Text(L10n.t("requests.inspector.source")).foregroundStyle(.secondary)
                    Text(
                        [
                            c.displayProcess, c.metadata.network?.uppercased(), c.metadata.type,
                            c.metadata.sourceIP, c.metadata.sourcePort,
                        ].compactMap { $0 }.joined(separator: "  ·  "))
                }
                GridRow {
                    Text(L10n.t("requests.inspector.target")).foregroundStyle(.secondary)
                    Text(
                        [c.metadata.destinationIP, c.metadata.destinationPort].compactMap { $0 }.joined(
                            separator: "  ·  "))
                }
                GridRow {
                    Text(L10n.t("requests.inspector.observed")).foregroundStyle(.secondary)
                    Text(
                        L10n.date(track.firstSeen, date: .omitted, time: .standard) + "  →  "
                            + (track.ended.map { L10n.date($0, date: .omitted, time: .standard) }
                                ?? L10n.t("requests.inspector.active")))
                }
            }.textSelection(.enabled).lineLimit(2)
        }.padding(18)
    }
}

struct RulesPage: View {
    let client: Client
    private var query: String { client.filter }
    @LocalState private var hits = false
    var body: some View {
        if !client.running {
            OfflineView(client: client, rules: true)
        } else {
            let custom = client.active.overrides ?? []
            let rows = client.rules.filter {
                (!hits || ($0.extra?.hitCount ?? 0) > 0)
                    && (query.isEmpty
                        || [$0.type, $0.payload, $0.proxy].joined(separator: " ").localizedCaseInsensitiveContains(
                            query))
            }
            VStack(spacing: 0) {
                HStack {
                    Text(L10n.t("count.rules", rows.count)).font(InterfaceFont.groupTitle)
                    Spacer()
                    Button(L10n.t("providers.rules"), systemImage: "square.stack.3d.up") {
                        client.showRuleResources()
                    }
                    Toggle(L10n.t("rules.onlyMatched"), isOn: $hits).toggleStyle(.checkbox)
                    if !client.builtIn {
                        Button(L10n.t("rules.newRule"), systemImage: "plus") { client.ruleTarget = "" }
                            .disabled(client.busy)
                    }
                }.buttonStyle(LightButtonStyle()).padding(.horizontal, 20).padding(.vertical, 12)
                if client.builtIn {
                    Text(L10n.t("rules.builtInHint"))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(
                            .horizontal, 20
                        ).padding(.bottom, 10)
                }
                Hairline()
                Table(rows) {
                    TableColumn("#") { r in Text(String(r.index + 1)).foregroundStyle(.secondary) }.width(45)
                    TableColumn(L10n.t("rules.table.type")) { r in
                        Text(r.type).font(.system(.callout, design: .monospaced))
                    }.width(min: 95, ideal: 125)
                    TableColumn(L10n.t("rules.table.payload")) { r in
                        Text(r.payload.isEmpty ? L10n.t("rules.table.payloadAll") : r.payload).textSelection(
                            .enabled
                        ).help(r.payload)
                    }
                    TableColumn(L10n.t("rules.table.policy")) { r in
                        Text(r.proxy).foregroundStyle(r.proxy == "REJECT" ? .orange : .primary)
                    }
                    TableColumn(L10n.t("template.source")) { row in
                        Text(client.ruleSource(row)).lineLimit(1).help(client.ruleSource(row))
                    }.width(min: 75, ideal: 105)
                    TableColumn(L10n.t("rules.table.hits")) { r in
                        Text(r.extra?.hitCount.map(String.init) ?? "—").monospacedDigit()
                            .help(r.extra?.hitAt ?? "")
                    }.width(61)
                    TableColumn("") { r in
                        if custom.indices.contains(r.index) {
                            Button {
                                var rules = custom
                                rules.remove(at: r.index)
                                client.editRules(rules)
                            } label: {
                                Image(systemName: "minus.circle")
                            }.buttonStyle(.borderless).disabled(client.busy)
                                .help(L10n.t("rules.removePriorityHelp"))
                                .accessibilityLabel(L10n.t("rules.removePriorityHelp"))
                        }
                    }.width(23)
                }
                .alternatingRowBackgrounds(.disabled).scrollContentBackground(.hidden)
                .overlay {
                    if rows.isEmpty {
                        if client.rules.isEmpty, let failure = client.rulesFailure {
                            EmptyState(.failure, L10n.t("rules.loadFailed"), note: failure) {
                                Button(L10n.t("common.retry")) {
                                    client.perform { await client.updateRules($0) }
                                }.disabled(client.busy)
                            }
                        } else if !query.isEmpty {
                            EmptyState(.noMatches, L10n.t("empty.search", query)) {
                                Button(L10n.t("header.search.clear")) { client.filter = "" }
                            }
                        } else if hits {
                            EmptyState(.noMatches, L10n.t("rules.empty.noHits")) {
                                Button(L10n.t("requests.reset")) { hits = false }
                            }
                        } else {
                            EmptyState(
                                .feature(Page.rules.symbol), L10n.t("rules.empty.none"),
                                note: L10n.t("rules.empty.note"))
                        }
                    }
                }
            }.onAppear { client.perform { await client.updateRules($0) } }

        }
    }
}

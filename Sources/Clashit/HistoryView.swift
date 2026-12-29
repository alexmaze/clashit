import Charts
import ClashCore
import ClashL10n
import SwiftUI

struct UsagePage: View {
    @Environment(\.liveUpdates) private var liveUpdates
    @Bindable var client: Client
    @LocalState private var range: HistoryRange = .all
    @LocalState private var snapshot = TrafficHistory()
    @LocalState private var loaded = false
    @LocalState private var errorText = ""
    @LocalState private var clear = false
    @LocalState private var refresh = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker(L10n.t("history.range.label"), selection: $range) {
                    ForEach(HistoryRange.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 310)
                Spacer()
                Text(client.active.displayName).foregroundStyle(Ink.sub).lineLimit(1)
                Button(L10n.t("usage.clearHistory"), systemImage: "trash") { clear = true }.labelStyle(.iconOnly)
                    .help(L10n.t("usage.clearHistoryHelp"))
            }.buttonStyle(LightButtonStyle()).padding(.horizontal, 20).padding(.vertical, 12)
            Hairline()
            let hasData = loaded && !snapshot.points.isEmpty
            if hasData && !errorText.isEmpty {
                HStack {
                    Label(errorText, systemImage: "exclamationmark.triangle").lineLimit(2).help(errorText)
                    Spacer()
                    Button(L10n.t("common.retry")) { refresh += 1 }
                }.foregroundStyle(Ink.sub).padding(.horizontal, 20).padding(.vertical, 8)
            }
            if !hasData && !errorText.isEmpty {
                EmptyState(.failure, L10n.t("usage.loadFailed"), note: errorText) {
                    Button(L10n.t("common.retry")) { refresh += 1 }
                }
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if snapshot.points.isEmpty {
                EmptyState(
                    .feature(Page.usage.symbol), L10n.t("usage.empty.title"),
                    note: client.running ? L10n.t("usage.empty.runningNote") : L10n.t("usage.empty.stoppedNote")
                ) {
                    if !client.running { PowerButton(client: client) }
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 13) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(bytes(snapshot.download + snapshot.upload)).font(
                                .system(size: 23, weight: .regular)
                            ).monospacedDigit()
                            Spacer()
                            if let start = snapshot.points.first?.id, let end = snapshot.points.last?.id {
                                Text(L10n.monthDay(start) + " – " + L10n.monthDay(end)).foregroundStyle(Ink.sub)
                            }
                        }
                        HStack(spacing: 18) {
                            Label(bytes(snapshot.download), systemImage: "arrow.down").foregroundStyle(Ink.down)
                            Label(bytes(snapshot.upload), systemImage: "arrow.up").foregroundStyle(Ink.up)
                            Spacer()
                            if !client.running { Text(L10n.t("usage.offlineBadge")).foregroundStyle(Ink.quiet) }
                        }.monospacedDigit()
                        Chart(snapshot.points) { point in
                            BarMark(
                                x: .value(
                                    L10n.t("usage.chart.time"), point.id, unit: range == .today ? .hour : .day),
                                y: .value(L10n.t("overview.download"), Double(point.download) / 1_048_576),
                                width: .ratio(0.6)
                            ).foregroundStyle(Ink.down)
                            BarMark(
                                x: .value(
                                    L10n.t("usage.chart.time"), point.id, unit: range == .today ? .hour : .day),
                                y: .value(L10n.t("overview.upload"), Double(point.upload) / 1_048_576),
                                width: .ratio(0.6)
                            ).foregroundStyle(Ink.up)
                        }.chartYAxisLabel("MB").frame(height: 157).padding(.vertical, 8)
                        Hairline()
                        HStack {
                            Text(L10n.t("usage.ranking.title")).font(InterfaceFont.groupTitle)
                            Spacer()
                            Picker(L10n.t("dimension.label"), selection: $client.usageDimension) {
                                ForEach(TrafficDimension.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.labelsHidden().pickerStyle(.segmented).frame(width: 248)
                        }
                        Text(L10n.t("usage.ranking.note")).foregroundStyle(.secondary).font(.caption)
                        ForEach(snapshot.rows) { row in
                            Button {
                                client.connectionQuery = row.id
                                client.includeRecent = true
                                client.page = .connections
                            } label: {
                                VStack(spacing: 7) {
                                    HStack {
                                        Text(TrafficLabel.localized(row.id)).lineLimit(1)
                                        Spacer()
                                        Text(L10n.t("count.requests", row.count)).foregroundStyle(.secondary)
                                        Text("↓ " + bytes(row.download)).frame(width: 105, alignment: .trailing)
                                        Text("↑ " + bytes(row.upload)).frame(width: 105, alignment: .trailing)
                                    }.monospacedDigit()
                                    GeometryReader { geo in
                                        let scale =
                                            geo.size.width / CGFloat(max(1, snapshot.rows.first?.total ?? 1))
                                        HStack(spacing: 0) {
                                            Rectangle().fill(Ink.down).frame(width: CGFloat(row.download) * scale)
                                            Rectangle().fill(Ink.up).frame(width: CGFloat(row.upload) * scale)
                                        }
                                    }.frame(height: 5).background(Ink.tone).clipShape(Capsule())
                                }.padding(.vertical, 5).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(!client.running).help(L10n.t("usage.ranking.filterHelp"))
                        }
                    }.padding(22)
                }
            }
        }
        .confirmationDialog(L10n.t("usage.clearConfirm"), isPresented: $clear) {
            Button(L10n.t("usage.clearConfirmButton"), role: .destructive) {
                do {
                    try client.history.clear()
                    snapshot = TrafficHistory()
                    refresh += 1
                } catch { client.report(error) }
            }
        }
        .task(
            id: "\(client.active.id)-\(range)-\(client.usageDimension)-\(client.running)-\(refresh)-\(liveUpdates)"
        ) {
            guard liveUpdates else { return }
            loaded = false
            errorText = ""
            repeat {
                do {
                    let data = try await client.history.read(
                        profile: client.active.id, range: range, dimension: client.usageDimension)
                    try Task.checkCancellation()
                    snapshot = data
                    loaded = true
                    errorText = ""
                } catch {
                    if Task.isCancelled { return }
                    errorText = error.localizedDescription
                }
                do { try await Task.sleep(for: .seconds(client.running ? 3 : 60)) } catch { return }
            } while !Task.isCancelled
        }
    }
}

struct OfflineView: View {
    @AppStorage("nodeLayout") private var layout = NodeLayout.list
    let client: Client
    let rules: Bool
    var body: some View {
        if let data = client.offline {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Label(L10n.t("offline.badge"), systemImage: "eye").font(.callout)
                        .foregroundStyle(Ink.active)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(Ink.tone, in: Capsule())
                    Text(L10n.t("offline.readOnly", client.active.displayName)).foregroundStyle(Ink.sub).lineLimit(
                        1)
                    Spacer()
                    if !rules { NodeLayoutPicker(layout: $layout) }
                    PowerButton(client: client).buttonStyle(.borderedProminent).tint(Ink.active)
                }.padding(.horizontal, 20).padding(.vertical, 13)
                Hairline()
                let query = client.filter
                let indices = data.rules.indices.filter {
                    query.isEmpty || data.rules[$0].localizedCaseInsensitiveContains(query)
                }
                let matchingServers = data.servers.keys.sorted().filter {
                    query.isEmpty || $0.localizedCaseInsensitiveContains(query)
                }
                let matchingProviders = data.providerNames.filter {
                    query.isEmpty || $0.localizedCaseInsensitiveContains(query)
                }
                let groups = data.groups.filter { g in
                    query.isEmpty
                        || ([g.name] + g.members + g.providers).contains {
                            $0.localizedCaseInsensitiveContains(query)
                        }
                }
                if rules ? indices.isEmpty : groups.isEmpty && matchingProviders.isEmpty && matchingServers.isEmpty
                {
                    if !query.isEmpty {
                        EmptyState(.noMatches, L10n.t("empty.search", query))
                    } else {
                        EmptyState(
                            .feature(rules ? Page.rules.symbol : Page.nodes.symbol),
                            rules ? L10n.t("offline.emptyRules") : L10n.t("offline.emptyGroups"),
                            note: L10n.t("offline.emptyNote"))
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if rules {
                                ForEach(indices, id: \.self) { i in
                                    HStack(alignment: .top, spacing: 12) {
                                        Text(String(i + 1)).foregroundStyle(.secondary).monospacedDigit()
                                        Text(data.rules[i]).textSelection(.enabled).frame(
                                            maxWidth: .infinity, alignment: .leading)
                                        if data.rules[i].uppercased().hasPrefix("RULE-SET,") {
                                            Text(L10n.t("offline.providerPending")).foregroundStyle(Ink.sub)
                                        }
                                        Text(
                                            i < data.priorityCount
                                                ? L10n.t("offline.rule.priority")
                                                : (client.active.subscription == nil
                                                    ? L10n.t("offline.rule.profile")
                                                    : L10n.t("offline.rule.subscription"))
                                        ).foregroundStyle(Ink.active)
                                    }.padding(.vertical, 4)
                                    Hairline()
                                }
                            } else {
                                ForEach(groups.indices, id: \.self) { i in
                                    let group = groups[i]
                                    HStack {
                                        Text(group.name).font(InterfaceFont.groupTitle)
                                        Text(
                                            [
                                                "select": L10n.t("offline.groupType.select"),
                                                "url-test": L10n.t("offline.groupType.urlTest"),
                                                "fallback": L10n.t("offline.groupType.fallback"),
                                                "load-balance": L10n.t("offline.groupType.loadBalance"),
                                            ][group.type] ?? group.type
                                        ).font(.caption).foregroundStyle(.secondary)
                                        if !group.providers.isEmpty {
                                            Text(L10n.t("offline.providerPending")).font(.caption)
                                                .foregroundStyle(Ink.sub)
                                        }
                                    }.padding(.top, 7)
                                    let showAll =
                                        query.isEmpty || group.name.localizedCaseInsensitiveContains(query)
                                    members(
                                        showAll
                                            ? group.members
                                            : group.members.filter { $0.localizedCaseInsensitiveContains(query) },
                                        providers: showAll
                                            ? group.providers
                                            : group.providers.filter { $0.localizedCaseInsensitiveContains(query) })
                                }
                                if groups.isEmpty {
                                    members(matchingServers, providers: matchingProviders)
                                }
                            }
                        }.padding(20)
                    }
                }
            }
        } else if client.previewLoading {
            ProgressView(L10n.t("offline.loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyState(.failure, L10n.t("offline.error.title"), note: L10n.t("offline.error.note")) {
                HStack {
                    PowerButton(client: client).buttonStyle(.bordered)
                    Button(Page.profiles.title) { client.page = .profiles }
                }
            }
        }
    }
    func members(_ names: [String], providers: [String]) -> some View {
        LazyVGrid(columns: layout.columns, spacing: layout == .list ? 2 : 10) {
            ForEach(names.indices, id: \.self) { i in
                Label(names[i], systemImage: "circle.dotted").lineLimit(1).help(names[i])
                    .frame(maxWidth: .infinity, alignment: .leading).padding(layout == .list ? 8 : 12).background(
                        layout == .list ? Color.clear : Ink.tone, in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(providers, id: \.self) { provider in
                Label(L10n.t("offline.providerLabel", provider), systemImage: "icloud").foregroundStyle(Ink.sub)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(layout == .list ? 8 : 12).background(
                        layout == .list ? Color.clear : Ink.tone, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

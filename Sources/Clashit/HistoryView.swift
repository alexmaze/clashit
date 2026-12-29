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
                TextSegments(
                    label: L10n.t("history.range.label"), selection: $range,
                    options: HistoryRange.allCases, title: \.title)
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
                            Text(bytes(snapshot.download + snapshot.upload)).font(InterfaceFont.metric)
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
                            ).foregroundStyle(Ink.downloadStroke)
                            BarMark(
                                x: .value(
                                    L10n.t("usage.chart.time"), point.id, unit: range == .today ? .hour : .day),
                                y: .value(L10n.t("overview.upload"), Double(point.upload) / 1_048_576),
                                width: .ratio(0.6)
                            ).foregroundStyle(Ink.uploadStroke)
                        }.chartYAxisLabel("MB").frame(height: 157).padding(.vertical, 8)
                        Hairline()
                        HStack {
                            Text(L10n.t("usage.ranking.title")).font(InterfaceFont.groupTitle)
                            Spacer()
                            TextSegments(
                                label: L10n.t("dimension.label"), selection: $client.usageDimension,
                                options: TrafficDimension.allCases, title: \.title)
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
                                            Rectangle().fill(Ink.downloadStroke).frame(
                                                width: CGFloat(row.download) * scale)
                                            Rectangle().fill(Ink.uploadStroke).frame(
                                                width: CGFloat(row.upload) * scale)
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
                }.padding(.horizontal, 20).padding(.vertical, 13)
                Hairline()
                if rules {
                    let query = client.filter
                    let indices = data.rules.indices.filter {
                        query.isEmpty || data.rules[$0].localizedCaseInsensitiveContains(query)
                    }
                    if indices.isEmpty {
                        if !query.isEmpty {
                            EmptyState(.noMatches, L10n.t("empty.search", query)) {
                                Button(L10n.t("header.search.clear")) { client.filter = "" }
                            }
                        } else {
                            EmptyState(
                                .feature(Page.rules.symbol), L10n.t("offline.emptyRules"),
                                note: L10n.t("offline.emptyNote"))
                        }
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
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
                            }.padding(20)
                        }
                    }
                } else {
                    NodeBrowser(client: client, groups: NodeGroup.preview(data), layout: $layout, offline: data)
                        .id(client.active.selectionKey)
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
}

struct OfflineMembers: View {
    let names: [String]
    let providers: [String]
    let layout: NodeLayout
    var query = ""
    var clear: (() -> Void)?

    var body: some View {
        let names = self.names.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        let providers = self.providers.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        if names.isEmpty && providers.isEmpty {
            if !query.isEmpty {
                EmptyState(.noMatches, L10n.t("empty.search", query)) {
                    if let clear { Button(L10n.t("header.search.clear"), action: clear) }
                }
            } else {
                EmptyState(
                    .feature(Page.nodes.symbol), L10n.t("offline.emptyGroups"), note: L10n.t("offline.emptyNote"))
            }
        } else {
            ScrollView {
                LazyVGrid(columns: layout.columns, spacing: layout == .list ? 2 : 10) {
                    ForEach(names.indices, id: \.self) { i in
                        Label(names[i], systemImage: "circle.dotted").lineLimit(1).help(names[i])
                            .frame(maxWidth: .infinity, alignment: .leading).padding(layout == .list ? 8 : 12)
                            .background(
                                layout == .list ? Color.clear : Ink.tone, in: RoundedRectangle(cornerRadius: 8))
                    }
                    ForEach(providers, id: \.self) { provider in
                        Label(L10n.t("offline.providerLabel", provider), systemImage: "icloud").foregroundStyle(
                            Ink.sub
                        )
                        .frame(maxWidth: .infinity, alignment: .leading).padding(layout == .list ? 8 : 12)
                        .background(
                            layout == .list ? Color.clear : Ink.tone, in: RoundedRectangle(cornerRadius: 8))
                    }
                }.padding(20)
            }
        }
    }
}

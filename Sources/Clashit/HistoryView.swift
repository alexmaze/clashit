import Charts
import ClashCore
import ClashL10n
import SwiftUI

struct UsagePage: View {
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
            }.padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            if !errorText.isEmpty {
                ContentUnavailableView(errorText, systemImage: "exclamationmark.triangle")
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if snapshot.points.isEmpty {
                IdleArtwork(
                    client: client, title: L10n.t("usage.empty.title"),
                    note: client.running ? L10n.t("usage.empty.runningNote") : L10n.t("usage.empty.stoppedNote"))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 13) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(bytes(snapshot.download + snapshot.upload)).font(
                                .system(size: 31, weight: .semibold)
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
                                x: .value(L10n.t("usage.chart.time"), point.id, unit: range == .today ? .hour : .day),
                                y: .value(L10n.t("overview.download"), Double(point.download) / 1_048_576),
                                width: .ratio(0.6)
                            ).foregroundStyle(Ink.down)
                            BarMark(
                                x: .value(L10n.t("usage.chart.time"), point.id, unit: range == .today ? .hour : .day),
                                y: .value(L10n.t("overview.upload"), Double(point.upload) / 1_048_576),
                                width: .ratio(0.6)
                            ).foregroundStyle(Ink.up)
                        }.chartYAxisLabel("MB").frame(height: 157).padding(.vertical, 8)
                        Divider()
                        HStack {
                            Text(L10n.t("usage.ranking.title")).font(.headline)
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
                                        Text(TrafficLabel.localized(row.id)).fontWeight(.medium).lineLimit(1)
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
        .task(id: "\(client.active.id)-\(range)-\(client.usageDimension)-\(client.running)-\(refresh)") {
            loaded = false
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

struct IdleArtwork: View {
    let client: Client
    let title: String
    let note: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(spacing: 12) {
            LandscapeView(scene: .summit, night: scheme == .dark)
                .frame(width: 320, height: 123).offset(x: -45)
                .frame(width: 224, height: 123)
                .mask {
                    EllipticalGradient(
                        stops: [
                            .init(color: .black, location: 0), .init(color: .black, location: 0.58),
                            .init(color: .clear, location: 1),
                        ], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                }
                .accessibilityHidden(true)
            Text(title).font(.system(size: 20, weight: .semibold))
            Text(note).foregroundStyle(Ink.sub).multilineTextAlignment(.center).lineSpacing(4)
                .frame(maxWidth: 340).fixedSize(horizontal: false, vertical: true)
            if !client.running { PowerButton(client: client).controlSize(.large).padding(.top, 7) }
        }.padding(.bottom, 34).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

struct OfflineView: View {
    let client: Client
    let rules: Bool
    var body: some View {
        if let data = client.offline {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Label(L10n.t("offline.badge"), systemImage: "eye").font(.callout.weight(.medium))
                        .foregroundStyle(Ink.active)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(Ink.tone, in: Capsule())
                    Text(L10n.t("offline.readOnly", client.active.displayName)).foregroundStyle(Ink.sub).lineLimit(1)
                    Spacer()
                    PowerButton(client: client)
                }.padding(.horizontal, 20).padding(.vertical, 13)
                Divider()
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
                        ContentUnavailableView.search(text: query)
                    } else {
                        ContentUnavailableView(
                            rules ? L10n.t("offline.emptyRules") : L10n.t("offline.emptyGroups"),
                            systemImage: client.page.symbol)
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
                                    Divider()
                                }
                            } else {
                                ForEach(groups.indices, id: \.self) { i in
                                    let group = groups[i]
                                    HStack {
                                        Text(group.name).font(.headline)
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
            IdleArtwork(client: client, title: L10n.t("offline.error.title"), note: L10n.t("offline.error.note"))
        }
    }
    func members(_ names: [String], providers: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 10)], spacing: 10) {
            ForEach(names.indices, id: \.self) { i in
                Label(names[i], systemImage: "circle.dotted").lineLimit(1).help(names[i])
                    .frame(maxWidth: .infinity, alignment: .leading).padding(13).background(
                        Ink.tone, in: RoundedRectangle(cornerRadius: 11))
            }
            ForEach(providers, id: \.self) { provider in
                Label(L10n.t("offline.providerLabel", provider), systemImage: "icloud").foregroundStyle(Ink.sub)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(13).background(
                        Ink.tone, in: RoundedRectangle(cornerRadius: 11))
            }
        }
    }
}

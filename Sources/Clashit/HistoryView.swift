import Charts
import ClashCore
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
                Picker("时间", selection: $range) {
                    ForEach(HistoryRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 280)
                Spacer()
                Text(client.active.name).foregroundStyle(Ink.sub).lineLimit(1)
                Button("清除历史", systemImage: "trash") { clear = true }.labelStyle(.iconOnly)
                    .help("清除所有配置的本地流量历史")
            }.padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            if !errorText.isEmpty {
                ContentUnavailableView(errorText, systemImage: "exclamationmark.triangle")
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if snapshot.points.isEmpty {
                IdleArtwork(
                    client: client, title: "这段时间暂无流量",
                    note: client.running ? "通过当前配置产生流量后，趋势和排行将在这里更新。" : "启动内核后开始统计，最近 30 天的汇总会保留在这台 Mac 上。")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 13) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(bytes(snapshot.download + snapshot.upload)).font(
                                .system(size: 31, weight: .semibold)
                            ).monospacedDigit()
                            Spacer()
                            if let start = snapshot.points.first?.id, let end = snapshot.points.last?.id {
                                Text(
                                    start.formatted(.dateTime.month().day()) + " – "
                                        + end.formatted(.dateTime.month().day())
                                ).foregroundStyle(Ink.sub)
                            }
                        }
                        HStack(spacing: 18) {
                            Label(bytes(snapshot.download), systemImage: "arrow.down").foregroundStyle(Ink.down)
                            Label(bytes(snapshot.upload), systemImage: "arrow.up").foregroundStyle(Ink.up)
                            Spacer()
                            if !client.running { Text("离线 · 历史记录").foregroundStyle(Ink.quiet) }
                        }.monospacedDigit()
                        Chart(snapshot.points) { point in
                            BarMark(
                                x: .value("时间", point.id, unit: range == .today ? .hour : .day),
                                y: .value("下载", Double(point.download) / 1_048_576), width: .ratio(0.6)
                            ).foregroundStyle(Ink.down)
                            BarMark(
                                x: .value("时间", point.id, unit: range == .today ? .hour : .day),
                                y: .value("上传", Double(point.upload) / 1_048_576), width: .ratio(0.6)
                            ).foregroundStyle(Ink.up)
                        }.chartYAxisLabel("MB").frame(height: 157).padding(.vertical, 8)
                        Divider()
                        HStack {
                            Text("流量排行").font(.headline)
                            Spacer()
                            Picker("维度", selection: $client.usageDimension) {
                                ForEach(TrafficDimension.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.labelsHidden().pickerStyle(.segmented).frame(width: 220)
                        }
                        Text("总量来自内核计数器。排行按连接采样估算，可能遗漏短连接。").foregroundStyle(.secondary).font(.caption)
                        ForEach(snapshot.rows) { row in
                            Button {
                                client.connectionQuery = row.id
                                client.includeRecent = true
                                client.page = .connections
                            } label: {
                                VStack(spacing: 7) {
                                    HStack {
                                        Text(row.id).fontWeight(.medium).lineLimit(1)
                                        Spacer()
                                        Text("\(row.count) 次").foregroundStyle(.secondary)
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
                            }.buttonStyle(.plain).disabled(!client.running).help("筛选当前会话中的连接")
                        }
                    }.padding(22)
                }
            }
        }
        .confirmationDialog("清除全部配置的流量历史？此操作无法撤销。", isPresented: $clear) {
            Button("清除全部历史", role: .destructive) {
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
                    Label("离线预览", systemImage: "eye").font(.callout.weight(.medium)).foregroundStyle(Ink.active)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(Ink.tone, in: Capsule())
                    Text(client.active.name + " · 只读").foregroundStyle(Ink.sub).lineLimit(1)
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
                        ContentUnavailableView(rules ? "配置中没有分流规则" : "配置中没有策略组", systemImage: client.page.symbol)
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
                                            Text("集合待加载").foregroundStyle(Ink.sub)
                                        }
                                        Text(
                                            i < data.priorityCount
                                                ? "优先规则" : (client.active.subscription == nil ? "配置规则" : "订阅规则")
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
                                                "select": "手动", "url-test": "自动测速", "fallback": "故障转移",
                                                "load-balance": "负载均衡",
                                            ][group.type] ?? group.type
                                        ).font(.caption).foregroundStyle(.secondary)
                                        if !group.providers.isEmpty {
                                            Text("集合待加载").font(.caption).foregroundStyle(Ink.sub)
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
            ProgressView("正在读取当前配置…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            IdleArtwork(client: client, title: "暂时无法预览", note: "请在配置文件中检查当前配置。")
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
                Label(provider + " · 待加载", systemImage: "icloud").foregroundStyle(Ink.sub)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(13).background(
                        Ink.tone, in: RoundedRectangle(cornerRadius: 11))
            }
        }
    }
}

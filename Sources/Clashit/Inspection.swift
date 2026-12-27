import ClashCore
import SwiftUI
import UniformTypeIdentifiers

struct Connections: View {
    @Bindable var client: Client
    @LocalState private var selected: String?
    @LocalState private var frozen: [Track]?
    @LocalState private var filter = ConnectionFilter()
    @LocalState private var pending = [String]()
    @LocalState private var confirm = false
    @LocalState private var confirmAll = false
    @LocalState private var bySize = false
    private var all: [Track] {
        let live = client.ledger.live.values.sorted { $0.firstSeen > $1.firstSeen }
        return live + client.ledger.recent.reversed()
    }
    var body: some View {
        if !client.running {
            IdleArtwork(client: client, title: "等待新的连接", note: "启动内核后，可以在这里查看应用请求、实际出口与命中的分流规则。")
        } else {
            let records = frozen ?? all
            let filtered = records.filter {
                filter.matches($0.connection) && (client.includeRecent || $0.ended == nil)
                    && (client.connectionQuery.isEmpty
                        || $0.connection.searchable.localizedCaseInsensitiveContains(client.connectionQuery))
            }
            let rows =
                bySize
                ? filtered.sorted {
                    $0.connection.download + $0.connection.upload > $1.connection.download + $1.connection.upload
                } : filtered
            VStack(spacing: 0) {
                HStack {
                    Picker("状态", selection: $client.includeRecent) {
                        Text("活动").tag(false)
                        Text("含最近结束").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 190)
                    Text("\(rows.count) 条").foregroundStyle(.secondary)
                    Spacer()
                    Picker("排序", selection: $bySize) {
                        Text("最新优先").tag(false)
                        Text("流量优先").tag(true)
                    }.labelsHidden().frame(width: 110)
                    Button {
                        frozen = frozen == nil ? all : nil
                    } label: {
                        Label(frozen == nil ? "暂停" : "继续", systemImage: frozen == nil ? "pause.fill" : "play.fill")
                    }
                }.padding(.horizontal, 20).padding(.vertical, 14)
                HStack {
                    Picker("协议", selection: $filter.network) {
                        Text("所有协议").tag("")
                        Text("TCP").tag("tcp")
                        Text("UDP").tag("udp")
                    }.labelsHidden().frame(width: 105)
                    TextField("进程", text: $filter.process)
                    TextField("策略", text: $filter.policy)
                    Button("清除") {
                        filter = ConnectionFilter()
                        client.connectionQuery = ""
                    }
                    Button("脱敏导出…") { export(rows) }.disabled(rows.isEmpty)
                    Button("断开匹配…", role: .destructive) {
                        pending = rows.filter { $0.ended == nil && client.ledger.live[$0.id] != nil }.map(\.id)
                        confirm = !pending.isEmpty
                    }.disabled(
                        client.busy || !rows.contains { $0.ended == nil && client.ledger.live[$0.id] != nil })
                    Button("断开全部…", role: .destructive) {
                        confirmAll = true
                    }.disabled(client.busy || client.ledger.live.isEmpty)
                }.textFieldStyle(.roundedBorder).padding(.horizontal, 20).padding(.bottom, 13)
                    .confirmationDialog(
                        "仅断开当前匹配的 \(pending.count) 条活动连接？新连接不会受到影响。", isPresented: $confirm,
                        titleVisibility: .visible
                    ) {
                        Button("断开 \(pending.count) 条连接", role: .destructive) { disconnect(pending) }
                    }
                    .confirmationDialog(
                        "断开当前全部 \(client.ledger.live.count) 条活动连接？", isPresented: $confirmAll,
                        titleVisibility: .visible
                    ) {
                        Button("断开全部连接", role: .destructive) { client.disconnectAllConnections() }
                    }
                Divider()
                Table(rows, selection: $selected) {
                    TableColumn("目标") { track in
                        HStack(spacing: 7) {
                            StatusDot(on: track.ended == nil)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(track.connection.host).fontWeight(.medium).lineLimit(1)
                                Text(track.connection.process).font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4)
                    }.width(min: 145, ideal: 235)
                    TableColumn("策略 / 规则") { track in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.connection.policy)
                            Text(track.connection.match).font(.caption).foregroundStyle(.secondary)
                        }.lineLimit(1)
                    }
                    TableColumn("下载") { track in Text(bytes(track.connection.download)).monospacedDigit() }.width(
                        80)
                    TableColumn("上传") { track in Text(bytes(track.connection.upload)).monospacedDigit() }.width(80)
                    TableColumn("") { track in
                        if track.ended == nil {
                            Button {
                                client.disconnect(track.id)
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.borderless).help("断开连接").accessibilityLabel("断开 \(track.connection.host)")
                        }
                    }.width(24)
                }
                .scrollContentBackground(.hidden)
                .overlay {
                    if rows.isEmpty {
                        ContentUnavailableView {
                            Label("没有匹配的连接", systemImage: "arrow.left.arrow.right")
                        } description: {
                            Text("显示通过 Mihomo 的连接。切换到「含最近结束」可回看已结束的连接。")
                        } actions: {
                            if client.builtIn && client.connectionQuery.isEmpty {
                                Button("运行回环实测") { client.diagnose() }.disabled(client.probe != nil)
                            }
                        }
                    }
                }
                if let track = rows.first(where: { $0.id == selected }) {
                    Divider()
                    Inspector(client: client, track: track)
                }
            }
        }
    }
    func disconnect(_ ids: [String]) {
        guard let item = client.launch else { return }
        client.job("断开匹配连接") {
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
            client.toast("已断开 \(success) 条 · 失败 \(failures) 条")
        }
    }
    func export(_ rows: [Track]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Clashit-Connections.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ConnectionFilter.export(rows).write(to: url, options: .atomic)
            client.toast("已导出脱敏记录")
        } catch { client.report(error) }
    }

}

struct Inspector: View {
    let client: Client
    let track: Track
    var body: some View {
        let c = track.connection
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(c.host, systemImage: "network").font(.headline).lineLimit(1)
                Spacer()
                Button("复制目标") { client.copy(c.host) }
                if !client.builtIn { Button("创建规则…") { client.ruleTarget = c.host } }
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                GridRow {
                    Text("路由").foregroundStyle(.secondary)
                    Text(c.route)
                }
                GridRow {
                    Text("匹配").foregroundStyle(.secondary)
                    Text(c.match.isEmpty ? "未使用分流规则" : c.match)
                }
                GridRow {
                    Text("来源").foregroundStyle(.secondary)
                    Text(
                        [
                            c.process, c.metadata.network?.uppercased(), c.metadata.type,
                            c.metadata.sourceIP, c.metadata.sourcePort,
                        ].compactMap { $0 }.joined(separator: "  ·  "))
                }
                GridRow {
                    Text("目标").foregroundStyle(.secondary)
                    Text(
                        [c.metadata.destinationIP, c.metadata.destinationPort].compactMap { $0 }.joined(
                            separator: "  ·  "))
                }
                GridRow {
                    Text("观测").foregroundStyle(.secondary)
                    Text(
                        track.firstSeen.formatted(date: .omitted, time: .standard) + "  →  "
                            + (track.ended?.formatted(date: .omitted, time: .standard) ?? "活动中"))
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
                    Text("\(rows.count) 条规则").font(.headline)
                    Spacer()
                    ProviderButton(client: client, kind: .rules)
                    Toggle("仅已命中", isOn: $hits).toggleStyle(.checkbox)
                    if !client.builtIn {
                        Button("新建规则", systemImage: "plus") { client.ruleTarget = "" }.disabled(client.busy)
                    }
                }.padding(.horizontal, 20).padding(.vertical, 15)
                if client.builtIn {
                    Text("当前使用内置直连配置。导入或新建配置后可添加优先规则。")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(
                            .horizontal, 20
                        ).padding(.bottom, 10)
                }
                Divider()
                Table(rows) {
                    TableColumn("#") { r in Text(String(r.index + 1)).foregroundStyle(.secondary) }.width(45)
                    TableColumn("类型") { r in Text(r.type).font(.system(.callout, design: .monospaced)) }.width(
                        min: 95, ideal: 125)
                    TableColumn("匹配内容") { r in Text(r.payload.isEmpty ? "全部" : r.payload).textSelection(.enabled) }
                    TableColumn("策略") { r in Text(r.proxy).foregroundStyle(r.proxy == "REJECT" ? .orange : .primary)
                    }
                    TableColumn("命中") { r in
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
                            }.buttonStyle(.borderless).disabled(client.busy).help("移除优先规则")
                                .accessibilityLabel("移除优先规则")
                        }
                    }.width(23)
                }
                .scrollContentBackground(.hidden)
                .overlay {
                    if rows.isEmpty {
                        if query.isEmpty && !hits {
                            ContentUnavailableView("暂无分流规则", systemImage: "arrow.triangle.branch")
                        } else if hits && query.isEmpty {
                            ContentUnavailableView("暂无已命中的规则", systemImage: "arrow.triangle.branch")
                        } else {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                }
            }.onAppear { client.perform { await client.updateRules($0) } }

        }
    }
}

import ClashCore
import SwiftUI

extension Client {
    func resetTests() {
        cancelBatch()
        testGeneration = UUID()
        delays = [:]
        failures = [:]
        testing = []
        diagnosticNode = ""
        dnsFailureHost = nil
        nodeResult = nil
    }

    func record(_ result: Result<Int, ProbeFailure>, for name: String) {
        switch result {
        case .success(let ms):
            delays[name] = ms
            failures[name] = nil
        case .failure(let reason):
            delays[name] = nil
            let matches = offline?.servers[name]?.lowercased() == dnsFailureHost && dnsFailureHost != nil
            failures[name] = (matches && (reason == .unknown || reason == .resolve)) ? .dns : reason
        }
    }

    func setTarget(_ target: ProbeTarget) {
        resetTests()
        probeTarget = target
        UserDefaults.standard.set(target.url.absoluteString, forKey: "testURL")
        UserDefaults.standard.set(target.milliseconds / 1000, forKey: "testSeconds")
        toast("测速设置已保存")
    }

    var suggestedNode: String? {
        if let host = dnsFailureHost,
            let names = offline?.servers.filter({ $0.value.lowercased() == host }).keys.sorted(), !names.isEmpty
        {
            return names.contains(outlet.destination) ? outlet.destination : names.first
        }
        if let failed = failures.keys.sorted().first(where: { offline?.servers[$0] != nil }) { return failed }
        return offline?.servers[outlet.destination] == nil
            ? offline?.servers.keys.sorted().first : outlet.destination
    }

    func verifyDNS(_ node: String) {
        guard !builtIn, running, !busy else { return }
        diagnosticNode = node
        nodeResult = nil
        guard let item = launch else { return }
        let generation = testGeneration
        let adapter = network.adapter
        job("验证节点连接") {
            try await item.checkListener()
            let result = await item.api.measure(node, target: self.probeTarget)
            guard generation == self.testGeneration, item.process === self.launch?.process,
                adapter.sameNetwork(.current())
            else { throw Problem("网络或配置已变化，请重新验证。") }
            self.record(result, for: node)
            self.nodeResult = (node, try result.get(), adapter)
        }
    }

}

extension Adapter {
    func sameNetwork(_ other: Adapter) -> Bool {
        name == other.name && ip == other.ip && router == other.router && dns == other.dns
    }
}

struct DiagnosisPanel: View {
    let client: Client
    @LocalState private var url = ""
    @LocalState private var seconds = 5
    @LocalState private var confirmGeo = false
    private var names: [String] {
        (client.offline?.servers.keys.sorted() ?? []).filter { client.proxies[$0]?.all == nil }
    }
    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("节点诊断", "point.3.connected.trianglepath.dotted") {
                    if let host = client.dnsFailureHost {
                        Text("节点解析失败 · " + host).lineLimit(1).foregroundStyle(.orange)
                    }
                }
                HStack {
                    TextField("测速地址", text: $url).textFieldStyle(.roundedBorder)
                    Stepper("超时 \(seconds) 秒", value: $seconds, in: 1...30).fixedSize()
                    Button("保存") {
                        do { client.setTarget(try ProbeTarget(url, seconds: seconds)) } catch {
                            client.report(error)
                        }
                    }
                    Button("重置") {
                        client.setTarget(.standard)
                        url = client.probeTarget.url.absoluteString
                        seconds = 5
                    }
                }
                if !client.builtIn {
                    let suggested = client.suggestedNode.flatMap { names.contains($0) ? $0 : nil } ?? names.first
                    let verifiedNode: String? =
                        if let current = client.nodeResult?.node, names.contains(current) { current } else { nil }
                    let node =
                        verifiedNode
                        ?? (names.contains(client.diagnosticNode)
                            ? client.diagnosticNode : suggested ?? "")
                    let isIP = client.offline?.usesIPAddress(node) == true
                    HStack {
                        Picker(
                            "验证节点",
                            selection: Binding(
                                get: { node },
                                set: {
                                    client.diagnosticNode = $0
                                    client.nodeResult = nil
                                })
                        ) {
                            if node.isEmpty { Text("未找到静态节点").tag("") }
                            ForEach(names, id: \.self) { Text($0).tag($0) }
                        }
                        Button("验证连接") { client.verifyDNS(node) }
                            .disabled(!client.running || node.isEmpty || client.busy)
                    }
                    Text(isIP ? "节点直接使用 IP 地址。只检查当前内核连接，不调整 DNS。" : "使用当前内核和原有解析策略测速。节点可达不代表系统代理或 TUN 已验证。")
                        .font(.callout).foregroundStyle(.secondary)
                    if let fix = client.nodeResult {
                        HStack {
                            Label("\(fix.node) · 当前内核测速 · \(fix.delay) ms", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(Ink.green)
                            Spacer()
                            Button("查看配置") { client.activate(client.active) }
                        }
                    }
                }
                Divider()
                HStack {
                    Text("内核维护").foregroundStyle(.secondary)
                    Spacer()
                    Button("清理 DNS 缓存") { maintain(.dns) }
                    Button("清理 Fake-IP 缓存") { maintain(.fakeIP) }
                    Button("更新地理数据库…") { confirmGeo = true }
                }.disabled(!client.running)
            }.disabled(client.busy)
        }.onAppear {
            url = client.probeTarget.url.absoluteString
            seconds = client.probeTarget.milliseconds / 1000
        }.confirmationDialog("通过 Mihomo 下载并更新当前配置的地理数据库？", isPresented: $confirmGeo) {
            Button("更新数据库") { maintain(.geo) }
        }
    }
    private enum Maintenance { case dns, fakeIP, geo }
    private func maintain(_ action: Maintenance) {
        guard let item = client.launch else { return }
        let title: String
        let done: String
        switch action {
        case .dns:
            title = "清理 DNS 缓存"
            done = "DNS 缓存已清理"
        case .fakeIP:
            title = "清理 Fake-IP 缓存"
            done = "Fake-IP 缓存已清理"
        case .geo:
            title = "更新地理数据库"
            done = "地理数据库已更新"
        }
        client.job(title) {
            switch action {
            case .dns: try await item.api.flushDNS()
            case .fakeIP: try await item.api.flushFakeIP()
            case .geo: try await item.api.updateGeo()
            }
            client.toast(done)
        }
    }
}

struct ProviderButton: View {
    let client: Client
    let kind: Provider.Kind
    @LocalState private var show = false
    var body: some View {
        Button(kind == .proxies ? "代理集合" : "规则集合", systemImage: "square.stack.3d.up") { show = true }
            .sheet(isPresented: $show) { ProviderPanel(client: client, kind: kind) }
    }
}

struct ProviderPanel: View {
    let client: Client
    let kind: Provider.Kind
    @Environment(\.dismiss) private var dismiss
    @LocalState private var list = [Provider]()
    @LocalState private var requested: Provider?
    @LocalState private var loading = true
    @LocalState private var errorText = ""
    var body: some View {
        let dialogPresented = Binding(get: { requested != nil }, set: { if !$0 { requested = nil } })
        VStack(alignment: .leading, spacing: 15) {
            header
            if !errorText.isEmpty { Text(errorText).foregroundStyle(.orange).lineLimit(3) }
            providerList
        }
        .padding(20)
        .frame(width: 550, height: 390)
        .task { await load(nil, false) }
        .confirmationDialog("立即更新当前集合？", isPresented: dialogPresented, presenting: requested) { provider in
            Button("立即更新") { run(provider, false) }
            Button("稍后处理", role: .cancel) {}
        } message: { _ in
            Text("内核会重新下载远端内容，可能改变节点或分流。配置恢复点不包含远端内容，更新后请复核出口。")
        }
    }

    private var header: some View {
        HStack {
            Text(kind == .proxies ? "代理集合" : "规则集合").font(.title2.bold())
            if loading { ProgressView().controlSize(.small) }
            Spacer()
            Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    private var providerList: some View {
        List(list) { provider in
            providerRow(provider)
        }
        .disabled(loading || client.busy)
        .overlay {
            if list.isEmpty && !loading && errorText.isEmpty {
                ContentUnavailableView(
                    "配置未声明独立集合", systemImage: "square.stack.3d.up", description: Text("整份订阅请在「配置文件」中更新。"))
            }
        }
    }

    private func providerRow(_ provider: Provider) -> some View {
        let count = provider.proxies?.count ?? provider.ruleCount ?? 0
        let vehicle = provider.vehicleType ?? "订阅"
        let healthy = provider.proxies.map { items in
            " · 健康 \(items.filter { $0.alive == true }.count)"
        } ?? ""
        let subtitle = "\(count) 项 · \(vehicle)\(healthy)"
        return HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(provider.name).fontWeight(.medium)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if kind == .proxies { Button("健康检查") { run(provider, true) } }
            Button("更新…") { requested = provider }
        }.buttonStyle(.bordered).padding(.vertical, 5)
    }
    func run(_ provider: Provider, _ health: Bool) {
        client.job(health ? "检查集合" : "更新集合") { await load(provider, health) }
    }
    func load(_ provider: Provider?, _ health: Bool) async {
        guard let item = client.launch else { return }
        loading = true
        errorText = ""
        defer { loading = false }
        do {
            if let provider {
                if !health {
                    try Configuration.audit(client.active, port: client.port, tunnel: client.tunnel.active)
                        .requireReady()
                    try await item.checkListener()
                }
                try await item.api.update(kind, name: provider.name, health: health)
                if kind == .proxies {
                    client.resetTests()
                    try await client.refresh(item)
                } else {
                    await client.updateRules(item)
                }
            }
            let fresh = try await item.api.providers(kind)
            guard client.launch?.process === item.process else { return }
            list = fresh
        } catch { errorText = LogEntry(error.localizedDescription).text }
    }
}

import ClashCore
import ClashL10n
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
        toast(L10n.t("diagnostics.toast.targetSaved"))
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
        job(L10n.t("diagnostics.job.verifyNode")) {
            try await item.checkListener()
            let result = await item.api.measure(node, target: self.probeTarget)
            guard generation == self.testGeneration, item.process === self.launch?.process,
                adapter.sameNetwork(.current())
            else { throw Problem(L10n.t("activation.error.nodeVerifyChanged")) }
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
                SectionTitle(L10n.t("diagnostics.title"), "point.3.connected.trianglepath.dotted") {
                    if let host = client.dnsFailureHost {
                        Text(L10n.t("diagnostics.dnsFailedHost", host)).lineLimit(1).foregroundStyle(.orange)
                    }
                }
                HStack {
                    TextField(L10n.t("diagnostics.testURL"), text: $url).modifier(FieldSurface())
                    Stepper(L10n.t("count.timeoutSeconds", seconds), value: $seconds, in: 1...30).fixedSize()
                    Button(L10n.t("common.save")) {
                        do { client.setTarget(try ProbeTarget(url, seconds: seconds)) } catch {
                            client.report(error)
                        }
                    }
                    Button(L10n.t("common.reset")) {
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
                            L10n.t("diagnostics.verifyNode"),
                            selection: Binding(
                                get: { node },
                                set: {
                                    client.diagnosticNode = $0
                                    client.nodeResult = nil
                                })
                        ) {
                            if node.isEmpty { Text(L10n.t("diagnostics.noStaticNode")).tag("") }
                            ForEach(names, id: \.self) { Text($0).tag($0) }
                        }
                        Button(L10n.t("diagnostics.verifyConnection")) { client.verifyDNS(node) }
                            .disabled(!client.running || node.isEmpty || client.busy)
                    }
                    Text(isIP ? L10n.t("diagnostics.ipNodeNote") : L10n.t("diagnostics.domainNodeNote"))
                        .font(.callout).foregroundStyle(.secondary)
                    if let fix = client.nodeResult {
                        HStack {
                            Label(
                                L10n.t("diagnostics.nodeVerified", fix.node, fix.delay),
                                systemImage: "checkmark.seal.fill"
                            )
                            .foregroundStyle(Ink.green)
                            Spacer()
                            Button(L10n.t("diagnostics.viewProfile")) { client.activate(client.active) }
                        }
                    }
                }
                Hairline()
                HStack {
                    Text(L10n.t("diagnostics.maintenance")).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.t("diagnostics.flushDNS")) { maintain(.dns) }
                    Button(L10n.t("diagnostics.flushFakeIP")) { maintain(.fakeIP) }
                    Button(L10n.t("diagnostics.updateGeoEllipsis")) { confirmGeo = true }
                }.disabled(!client.running)
            }.disabled(client.busy)
        }.onAppear {
            url = client.probeTarget.url.absoluteString
            seconds = client.probeTarget.milliseconds / 1000
        }.confirmationDialog(L10n.t("diagnostics.updateGeoConfirm"), isPresented: $confirmGeo) {
            Button(L10n.t("diagnostics.updateGeoButton")) { maintain(.geo) }
        }
    }
    private enum Maintenance { case dns, fakeIP, geo }
    private func maintain(_ action: Maintenance) {
        guard let item = client.launch else { return }
        let title: String
        let done: String
        switch action {
        case .dns:
            title = L10n.t("diagnostics.job.flushDNS")
            done = L10n.t("diagnostics.toast.flushedDNS")
        case .fakeIP:
            title = L10n.t("diagnostics.job.flushFakeIP")
            done = L10n.t("diagnostics.toast.flushedFakeIP")
        case .geo:
            title = L10n.t("diagnostics.job.updateGeo")
            done = L10n.t("diagnostics.toast.updatedGeo")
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
        Button(
            kind == .proxies ? L10n.t("providers.proxies") : L10n.t("providers.rules"),
            systemImage: "square.stack.3d.up"
        ) { show = true }
        .sheet(isPresented: $show) { ProviderPanel(client: client, kind: kind).themedSheet() }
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
            if !list.isEmpty && !errorText.isEmpty { Text(errorText).foregroundStyle(.orange).lineLimit(3) }
            providerList
        }
        .padding(20)
        .frame(width: 560, height: 390)
        .task { await load(nil, false) }
        .confirmationDialog(
            L10n.t("providers.updateConfirmTitle"), isPresented: dialogPresented, presenting: requested
        ) { provider in
            Button(L10n.t("providers.updateConfirmAction")) { run(provider, false) }
            Button(L10n.t("common.later"), role: .cancel) {}
        } message: { _ in
            Text(L10n.t("providers.updateConfirmMessage"))
        }
    }

    private var header: some View {
        HStack {
            Text(kind == .proxies ? L10n.t("providers.proxies") : L10n.t("providers.rules")).font(
                InterfaceFont.sheetTitle)
            if loading { ProgressView().controlSize(.small) }
            Spacer()
            Button(L10n.t("common.done")) { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    private var providerList: some View {
        List(list) { provider in
            providerRow(provider)
        }
        .disabled(loading || client.busy)
        .scrollContentBackground(.hidden)
        .overlay {
            if list.isEmpty && !loading {
                if !errorText.isEmpty {
                    EmptyState(.failure, L10n.t("providers.loadFailed"), note: errorText, compact: true) {
                        Button(L10n.t("common.retry")) { Task { await load(nil, false) } }
                            .disabled(client.busy || !client.running)
                    }
                } else {
                    EmptyState(
                        .feature("square.stack.3d.up"), L10n.t("providers.emptyTitle"),
                        note: L10n.t("providers.emptyDescription"), compact: true)
                }
            }
        }
    }

    private func providerRow(_ provider: Provider) -> some View {
        let count = provider.proxies?.count ?? provider.ruleCount ?? 0
        let vehicle = provider.vehicleType ?? L10n.t("providers.vehicleFallback")
        let healthy =
            provider.proxies.map { items in
                L10n.t("providers.healthyCount", items.filter { $0.alive == true }.count)
            } ?? ""
        let subtitle = "\(L10n.t("count.items", count)) · \(vehicle)\(healthy)"
        return HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(provider.name)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if kind == .proxies { Button(L10n.t("providers.healthCheck")) { run(provider, true) } }
            if kind == .rules, let template = client.active.template {
                Button(L10n.t("template.refresh")) {
                    client.refreshPacks(client.library.suggested(for: client.active))
                }.disabled(client.refreshingTemplate != nil || client.library.latestVersion(client.active) == nil)
                    .help(template.title)
            } else {
                Button(L10n.t("providers.updateEllipsis")) { requested = provider }
            }
        }.buttonStyle(LightButtonStyle()).padding(.vertical, 4)
    }
    func run(_ provider: Provider, _ health: Bool) {
        client.job(health ? L10n.t("providers.job.healthCheck") : L10n.t("providers.job.update")) {
            await load(provider, health)
        }
    }
    func load(_ provider: Provider?, _ health: Bool) async {
        loading = true
        errorText = ""
        defer { loading = false }
        guard let item = client.launch else {
            errorText = L10n.t("overview.status.stopped")
            return
        }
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
            guard client.launch?.process === item.process else {
                errorText = L10n.t("providers.interrupted")
                return
            }
            list = fresh
        } catch { errorText = LogEntry(error.localizedDescription).text }
    }
}

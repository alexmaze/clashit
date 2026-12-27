import ClashCore
import ClashL10n
import SwiftUI
import UniformTypeIdentifiers

struct Subscription: View {
    let client: Client
    @Environment(\.dismiss) private var dismiss
    @LocalState private var input = ""
    @LocalState private var reveal = false
    var url: URL? { URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L10n.t("subscription.title"), systemImage: "link").font(.title2.bold())
            HStack(spacing: 8) {
                if reveal {
                    TextField("https://…", text: $input).textFieldStyle(.roundedBorder)
                } else {
                    SecureField("https://…", text: $input).textFieldStyle(.roundedBorder)
                }
                Button {
                    reveal.toggle()
                } label: {
                    Image(systemName: reveal ? "eye.slash" : "eye")
                }.buttonStyle(.borderless)
                    .help(reveal ? L10n.t("subscription.hideURL") : L10n.t("subscription.showURL"))
                    .accessibilityLabel(reveal ? L10n.t("subscription.hideURL") : L10n.t("subscription.showURL"))
            }
            Text(L10n.t("subscription.note"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L10n.t("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.t("subscription.add")) {
                    if let url {
                        dismiss()
                        client.subscribe(url)
                    }
                }.keyboardShortcut(.defaultAction).disabled(
                    url?.scheme?.lowercased() != "https" || url?.host == nil)
            }
        }.padding(24).frame(width: 445)
    }
}

struct Nodes: View {
    let client: Client
    private var query: String { client.filter }
    @LocalState private var byDelay = false
    @LocalState private var collapsed: Set<String> = []
    @LocalState private var groupFilter = ""
    private func contents(_ group: Proxy) -> [String] {
        var names = (group.all ?? []).filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        if byDelay {
            names.sort { rank($0) < rank($1) }
        }
        return names
    }
    private func rank(_ name: String) -> Int {
        let ms = client.delays[name] ?? 0
        return ms > 0 ? ms : Int.max
    }
    var body: some View {
        if !client.running {
            OfflineView(client: client, rules: false)
        } else {
            let groups = client.groups.filter {
                (groupFilter.isEmpty || groupFilter == $0.name) && !contents($0).isEmpty
            }
            VStack(spacing: 0) {
                HStack {
                    Picker(L10n.t("proxies.filter.group"), selection: $groupFilter) {
                        Text(L10n.t("proxies.filter.allGroups")).tag("")
                        ForEach(client.groups) { group in Text(group.name).tag(group.name) }
                    }.labelsHidden().frame(maxWidth: 200)
                    Spacer()
                    ProviderButton(client: client, kind: .proxies)
                    Picker(L10n.t("proxies.sort.label"), selection: $byDelay) {
                        Text(L10n.t("proxies.sort.default")).tag(false)
                        Text(L10n.t("proxies.sort.latency")).tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 145)
                    if client.batch != nil {
                        Button(L10n.t("proxies.cancelTest", client.testing.count)) { client.cancelBatch() }
                    } else {
                        Button(L10n.t("proxies.testAll"), systemImage: "speedometer") {
                            client.benchmark(groups.flatMap(contents))
                        }.disabled(groups.isEmpty || client.busy)
                            .help(L10n.t("proxies.testAllHelp"))
                    }
                }.padding(.horizontal, 20).padding(.vertical, 13)
                if client.dnsFailureHost != nil || !client.failures.isEmpty {
                    HStack {
                        Label(
                            client.dnsFailureHost != nil
                                ? L10n.t("proxies.warning.dnsFailed")
                                : L10n.t("proxies.warning.someFailed"),
                            systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button(L10n.t("page.diagnostics")) { client.page = .tools }
                    }.foregroundStyle(.orange).padding(.horizontal, 20).padding(.bottom, 10)
                }
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(groups) { group in
                            let names = contents(group)
                            HStack(spacing: 9) {
                                Button {
                                    if collapsed.contains(group.name) {
                                        collapsed.remove(group.name)
                                    } else {
                                        collapsed.insert(group.name)
                                    }
                                } label: {
                                    Image(
                                        systemName: collapsed.contains(group.name)
                                            ? "chevron.right" : "chevron.down"
                                    )
                                    .frame(width: 14)
                                    Text(group.name).font(.headline)
                                }.buttonStyle(.plain)
                                Text(group.type == "Selector" ? L10n.t("proxies.group.manual") : group.type)
                                    .foregroundStyle(.secondary).font(.caption)
                                Text(String(names.count)).padding(.horizontal, 7).padding(.vertical, 2).background(
                                    .quaternary, in: Capsule())
                                Spacer()
                                if let now = group.now {
                                    Text(now).lineLimit(1).foregroundStyle(.secondary)
                                }
                                Button {
                                    client.benchmark(names)
                                } label: {
                                    Image(systemName: "speedometer")
                                }.buttonStyle(.borderless)
                                    .disabled(client.batch != nil || client.busy || names.isEmpty)
                                    .help(L10n.t("proxies.group.testHelp", group.name))
                                    .accessibilityLabel(L10n.t("proxies.group.testAccessibility", group.name))
                            }.padding(.top, 10)
                            if !collapsed.contains(group.name) {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 213), spacing: 10)], spacing: 10) {
                                    ForEach(names, id: \.self) { name in
                                        NodeRow(client: client, group: group, name: name)
                                    }
                                }
                            }
                        }
                    }.padding(.horizontal, 20).padding(.vertical, 10)
                }.overlay {
                    if groups.isEmpty {
                        if query.isEmpty {
                            ContentUnavailableView(
                                L10n.t("proxies.empty"), systemImage: "point.3.connected.trianglepath.dotted")
                        } else {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                }
            }
            .onChange(of: client.active.id) {
                groupFilter = ""
                collapsed = []
            }
            .onChange(of: client.active.revision) {
                if !groupFilter.isEmpty && !client.groups.contains(where: { $0.name == groupFilter }) {
                    groupFilter = ""
                }
            }
        }
    }
}

struct NodeRow: View {
    let client: Client
    let group: Proxy
    let name: String
    @LocalState private var hover = false
    var selected: Bool { group.now == name }
    var delay: Int? { client.delays[name] }
    var body: some View {
        let proxy = client.proxies[name]
        HStack(spacing: 6) {
            Button {
                client.select(group.name, name)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Ink.blue : .secondary)
                        Text(name).fontWeight(.medium).lineLimit(1).help(name)
                    }
                    HStack(spacing: 6) {
                        Text(proxy?.type ?? "—")
                        if proxy?.udp == true {
                            Text("UDP").font(.caption2.weight(.medium)).padding(.horizontal, 4).background(
                                .quaternary, in: RoundedRectangle(cornerRadius: 4))
                        }
                        Spacer(minLength: 0)
                    }.font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(group.type != "Selector" || client.busy)
                .accessibilityAddTraits(selected ? .isSelected : [])
            if client.testing.contains(name) {
                ProgressView().controlSize(.small)
            } else if !name.hasPrefix("REJECT") {
                Button {
                    client.test(name)
                } label: {
                    if let delay, delay > 0 {
                        VStack(alignment: .trailing, spacing: 6) {
                            HStack(alignment: .bottom, spacing: 2) {
                                ForEach(1...4, id: \.self) { bar in
                                    let n = delay < 120 ? 4 : delay < 300 ? 3 : delay < 500 ? 2 : 1
                                    RoundedRectangle(cornerRadius: 1).frame(width: 3, height: CGFloat(2 + bar * 3))
                                        .opacity(bar <= n ? 1 : 0.22)
                                }
                            }
                            Text("\(delay) ms").font(.caption.monospacedDigit())
                        }.foregroundStyle(delay < 300 ? Ink.green : .orange)
                    } else if let failure = client.failures[name] {
                        Label(failure.title, systemImage: "exclamationmark.circle").font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Image(systemName: "speedometer").font(.title3)
                    }
                }.buttonStyle(.borderless)
                    .help(L10n.t("overview.testLatency"))
                    .accessibilityLabel(L10n.t("proxies.node.testAccessibility", name))
            }
        }.padding(14)
            .background(
                selected ? Ink.selected.opacity(0.48) : Ink.tone.opacity(hover ? 1.4 : 0.68),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12).strokeBorder(
                    selected ? Ink.blue.opacity(0.54) : Ink.line)
            )
            .onHover { hover = $0 }
            .contextMenu {
                if proxy?.all == nil && !client.builtIn,
                    let config = client.offline, config.servers[name]?.isEmpty == false
                {
                    Button(
                        config.usesIPAddress(name)
                            ? L10n.t("proxies.node.verifyConnection")
                            : L10n.t("proxies.node.verifyDNSConnection")
                    ) {
                        client.page = .tools
                        client.verifyDNS(name)
                    }
                }
                Button(L10n.t("proxies.node.copyName")) { client.copy(name) }
            }
    }
}

struct Logs: View {
    let client: Client
    private var query: String { client.filter }
    @LocalState private var level: LogEntry.Level?
    @LocalState private var frozen: [LogEntry]?
    var body: some View {
        let rows = (frozen ?? client.logs).reversed().filter {
            (level == nil || level == $0.kind)
                && (query.isEmpty || $0.text.localizedCaseInsensitiveContains(query))
        }
        VStack(spacing: 0) {
            HStack {
                Picker(L10n.t("logs.filter.level"), selection: $level) {
                    Text(L10n.t("common.all")).tag(LogEntry.Level?.none)
                    ForEach(LogEntry.Level.allCases, id: \.self) { item in
                        Text(item.title).tag(LogEntry.Level?.some(item))
                    }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 310)
                if client.running {
                    Picker(
                        L10n.t("logs.coreLevel.label"),
                        selection: Binding(
                            get: { client.logLevel },
                            set: { client.setLogLevel($0) })
                    ) {
                        ForEach(LogLevel.allCases, id: \.self) {
                            Text(L10n.t("logs.coreLevel.prefix", $0.title)).tag($0)
                        }
                    }.labelsHidden().frame(width: 132).disabled(client.busy)
                        .help(L10n.t("logs.coreLevel.help"))
                }
                Spacer()
                Text(L10n.t("count.logs", rows.count)).foregroundStyle(.secondary)
                Button(frozen == nil ? L10n.t("common.pause") : L10n.t("common.resume")) {
                    frozen = frozen == nil ? client.logs : nil
                }
                Button(L10n.t("common.exportEllipsis")) { export(rows) }.disabled(rows.isEmpty)
                Button {
                    frozen = nil
                    client.logs = []
                } label: {
                    Image(systemName: "trash")
                }.help(L10n.t("logs.clearHelp")).accessibilityLabel(L10n.t("logs.clearHelp"))
            }.padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            List(rows) { entry in
                HStack(alignment: .top, spacing: 10) {
                    Text(L10n.date(entry.date, date: .omitted, time: .standard)).foregroundStyle(.secondary)
                    Text(entry.level).foregroundStyle(
                        entry.kind == .error
                            ? .red : entry.kind == .warning ? .orange : entry.kind == .debug ? .secondary : .blue)
                    Text(entry.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.system(.callout, design: .monospaced)).padding(.vertical, 4)
                    .contextMenu { Button(L10n.t("common.copy")) { client.copy(entry.text) } }
            }.scrollContentBackground(.hidden).overlay {
                if rows.isEmpty { ContentUnavailableView(L10n.t("logs.empty"), systemImage: "terminal") }
            }
        }
    }

    private func export(_ rows: [LogEntry]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Clashit-Logs.log"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let content = rows.reversed().map { entry in
            "[\(L10n.date(entry.date, date: .numeric, time: .standard))] [\(entry.level)] \(entry.text)"
        }.joined(separator: "\n")
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            client.toast(L10n.t("count.exportedLogs", rows.count))
        } catch { client.report(error) }
    }
}

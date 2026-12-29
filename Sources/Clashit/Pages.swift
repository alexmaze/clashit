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
            Label(L10n.t("subscription.title"), systemImage: "link").font(InterfaceFont.sheetTitle)
            HStack(spacing: 8) {
                if reveal {
                    TextField("https://…", text: $input).modifier(FieldSurface())
                } else {
                    SecureField("https://…", text: $input).modifier(FieldSurface())
                }
                Button {
                    reveal.toggle()
                } label: {
                    Image(systemName: reveal ? "eye.slash" : "eye")
                }.buttonStyle(LightButtonStyle())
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

enum NodeLayout: String, CaseIterable {
    case list, grid
    var title: String { self == .list ? L10n.t("proxies.layout.list") : L10n.t("proxies.layout.grid") }
    var columns: [GridItem] {
        [GridItem(self == .list ? .flexible() : .adaptive(minimum: 213), spacing: 10)]
    }
}

struct NodeLayoutPicker: View {
    @Binding var layout: NodeLayout
    var body: some View {
        HStack(spacing: 1) {
            ForEach(NodeLayout.allCases, id: \.self) { item in
                Button {
                    layout = item
                } label: {
                    Image(systemName: item == .list ? "list.bullet" : "square.grid.2x2")
                        .frame(width: 24, height: 26)
                }.buttonStyle(LightButtonStyle(selected: layout == item)).help(item.title)
                    .accessibilityLabel(item.title).accessibilityAddTraits(layout == item ? .isSelected : [])
            }
        }
    }
}

struct Nodes: View {
    @AppStorage("nodeLayout") private var layout = NodeLayout.list
    let client: Client
    private var query: String { client.filter }
    @LocalState private var byDelay = false
    @LocalState private var collapsed: Set<String> = []
    @LocalState private var groupFilter = ""
    var body: some View {
        if !client.running {
            OfflineView(client: client, rules: false)
        } else {
            let groups = NodeGroup.sections(
                client.groups, groupFilter: groupFilter, query: query, delays: byDelay ? client.rankingDelays : nil)
            VStack(spacing: 0) {
                HStack {
                    ChoiceMenu(title: groupFilter.isEmpty ? L10n.t("proxies.filter.allGroups") : groupFilter) {
                        Picker(L10n.t("proxies.filter.group"), selection: $groupFilter) {
                            Text(L10n.t("proxies.filter.allGroups")).tag("")
                            ForEach(client.groups) { group in Text(group.name).tag(group.name) }
                        }.pickerStyle(.inline)
                    }.frame(minWidth: 75, maxWidth: 180, alignment: .leading)
                    Spacer(minLength: 0)
                    NodeLayoutPicker(layout: $layout)
                    ProviderButton(client: client, kind: .proxies)
                    Picker(L10n.t("proxies.sort.label"), selection: $byDelay) {
                        Text(L10n.t("proxies.sort.default")).tag(false)
                        Text(L10n.t("proxies.sort.latency")).tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 145)
                    BatchButton(client: client, groups: groups)
                }.buttonStyle(LightButtonStyle()).padding(.horizontal, 20).padding(.vertical, 12)
                NodeWarning(client: client)
                Hairline()
                NodeTable(client: client, groups: groups, layout: layout, collapsed: $collapsed)
                    .overlay {
                        if groups.isEmpty {
                            if !query.isEmpty {
                                EmptyState(.noMatches, L10n.t("empty.search", query))
                            } else if !groupFilter.isEmpty {
                                EmptyState(.noMatches, L10n.t("proxies.empty.filtered"))
                            } else {
                                EmptyState(
                                    .feature(Page.nodes.symbol), L10n.t("proxies.empty"),
                                    note: L10n.t("proxies.empty.note"))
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

private struct BatchButton: View {
    let client: Client
    let groups: [NodeGroup]
    var body: some View {
        if client.batch != nil {
            Button(L10n.t("proxies.cancelTest", client.testing.count)) { client.cancelBatch() }
        } else {
            Button(L10n.t("proxies.testAll"), systemImage: "speedometer") {
                client.benchmark(groups.flatMap(\.names))
            }.disabled(groups.isEmpty || client.busy)
                .help(L10n.t("proxies.testAllHelp"))
        }
    }
}

private struct NodeWarning: View {
    let client: Client
    var body: some View {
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
    }
}

struct NodeGroupHeader: View {
    let client: Client
    let group: NodeGroup
    @Binding var collapsed: Set<String>
    var body: some View {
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
                Text(group.name).font(InterfaceFont.groupTitle).lineLimit(1).truncationMode(
                    .middle
                ).help(
                    group.name)
            }.buttonStyle(.plain)
            Text(group.type == "Selector" ? L10n.t("proxies.group.manual") : group.type)
                .foregroundStyle(Ink.quiet).font(.caption)
            Text(String(group.names.count)).font(.caption.monospacedDigit()).foregroundStyle(
                Ink.quiet)
            Spacer()
            if client.switchingGroups.contains(group.name) {
                ProgressView().controlSize(.small)
            }
            if client.unconfirmedGroups.contains(group.name) {
                Text(L10n.t("overview.lastKnown")).font(.caption).foregroundStyle(.orange)
            }
            if let now = client.proxies[group.name]?.now {
                Text(now).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.sub).help(
                    now)
            }
            Button {
                client.benchmark(group.names)
            } label: {
                Image(systemName: "speedometer")
            }.buttonStyle(LightButtonStyle())
                .disabled(client.batch != nil || client.busy)
                .help(L10n.t("proxies.group.testHelp", group.name))
                .accessibilityLabel(L10n.t("proxies.group.testAccessibility", group.name))
        }
    }
}

struct NodeRow: View, Equatable {
    let client: Client
    let item: NodeItem
    @LocalState private var hover = false
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.client === rhs.client && lhs.item == rhs.item
    }
    var body: some View {
        let name = item.name
        let layout = item.layout
        let selected = item.selected
        HStack(spacing: 6) {
            Button {
                client.select(item.group, name)
            } label: {
                let stack =
                    layout == .list
                    ? AnyLayout(HStackLayout(spacing: 12))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                stack {
                    HStack(spacing: 8) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Ink.active : Ink.quiet)
                        Text(name).lineLimit(1).truncationMode(.middle)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        Text(item.type).lineLimit(1)
                        if item.udp { Text("UDP").foregroundStyle(Ink.quiet) }
                    }.font(.caption).foregroundStyle(Ink.sub)
                        .frame(width: layout == .list ? 150 : nil, alignment: .leading)
                        .padding(.leading, layout == .list ? 0 : 22)
                }.frame(maxWidth: .infinity, minHeight: layout == .list ? 34 : 48)
                    .contentShape(Rectangle()).help(name)
            }.buttonStyle(.plain).disabled(!item.selectable)
                .accessibilityAddTraits(selected ? .isSelected : [])
            Group {
                if item.testing {
                    ProgressView().controlSize(.small)
                } else if !name.hasPrefix("REJECT") {
                    Button {
                        client.test(name)
                    } label: {
                        if let delay = item.delay, delay > 0 {
                            HStack(spacing: 8) {
                                HStack(alignment: .bottom, spacing: 2) {
                                    ForEach(1...4, id: \.self) { bar in
                                        let n = delay < 120 ? 4 : delay < 300 ? 3 : delay < 500 ? 2 : 1
                                        RoundedRectangle(cornerRadius: 1).frame(
                                            width: 3, height: CGFloat(2 + bar * 3)
                                        )
                                        .opacity(bar <= n ? 1 : 0.22)
                                    }
                                }
                                Text("\(delay) ms").font(.caption.monospacedDigit())
                            }.foregroundStyle(delay < 300 ? Ink.green : .orange)
                        } else if let failure = item.failure {
                            Label(failure.title, systemImage: "exclamationmark.circle").font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Image(systemName: "speedometer").font(.title3)
                        }
                    }.buttonStyle(LightButtonStyle())
                        .help(item.failure?.title ?? L10n.t("overview.testLatency"))
                        .accessibilityLabel(L10n.t("proxies.node.testAccessibility", name))
                } else {
                    Color.clear.frame(height: 1)
                }
            }.lineLimit(1).frame(width: layout == .list ? 116 : 83, alignment: .trailing)
        }.padding(.horizontal, 10).padding(.vertical, layout == .list ? 1 : 8)
            .softSelection(
                selected, hovered: hover, radius: 8, idle: layout == .grid ? Ink.tone.opacity(0.62) : .clear
            )
            .onHover { hover = $0 }
            .contextMenu {
                if !item.isGroup && !client.builtIn,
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
    @Environment(\.liveUpdates) private var liveUpdates
    let client: Client
    private var query: String { client.filter }
    @LocalState private var level: LogEntry.Level?
    @LocalState private var frozen: [LogEntry]?
    var body: some View {
        let rows = (frozen ?? (liveUpdates ? client.logs : [])).reversed().filter {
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
            }.buttonStyle(LightButtonStyle()).padding(.horizontal, 20).padding(.vertical, 12)
            Hairline()
            List(rows) { entry in
                HStack(alignment: .top, spacing: 10) {
                    Text(L10n.date(entry.date, date: .omitted, time: .standard)).foregroundStyle(.secondary)
                    Text(entry.level).foregroundStyle(
                        entry.kind == .error
                            ? .red
                            : entry.kind == .warning ? .orange : entry.kind == .debug ? Ink.quiet : Ink.active)
                    Text(entry.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.system(.callout, design: .monospaced)).padding(.vertical, 2).listRowSeparator(.hidden)
                    .contextMenu { Button(L10n.t("common.copy")) { client.copy(entry.text) } }
            }.alternatingRowBackgrounds(.disabled).scrollContentBackground(.hidden).overlay {
                if rows.isEmpty {
                    if !query.isEmpty {
                        EmptyState(.noMatches, L10n.t("empty.search", query))
                    } else if level != nil {
                        EmptyState(.noMatches, L10n.t("logs.empty.filtered"))
                    } else {
                        EmptyState(
                            .feature(Page.logs.symbol), L10n.t("logs.empty"),
                            note: frozen == nil ? L10n.t("logs.empty.note") : L10n.t("empty.paused"))
                    }
                }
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

import ClashCore
import ClashL10n
import SwiftUI
import UniformTypeIdentifiers

struct SubscriptionField: View {
    @Binding var input: String
    @LocalState private var reveal = false
    @FocusState private var focused: Bool

    static func parse(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isNewline), let url = URL(string: text),
            url.scheme?.lowercased() == "https", url.host?.isEmpty == false
        else { return nil }
        return url
    }

    var body: some View {
        let invalid = !input.isEmpty && Self.parse(input) == nil
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.callout).foregroundStyle(Ink.quiet)
                Group {
                    if reveal {
                        TextField("https://…", text: $input)
                    } else {
                        SecureField("https://…", text: $input)
                    }
                }.textFieldStyle(.plain).focused($focused)
                    .accessibilityLabel(L10n.t("profiles.editURLSheet.title"))
                Button {
                    reveal.toggle()
                } label: {
                    Image(systemName: reveal ? "eye.slash" : "eye")
                }.buttonStyle(LightButtonStyle())
                    .help(reveal ? L10n.t("subscription.hideURL") : L10n.t("subscription.showURL"))
                    .accessibilityLabel(reveal ? L10n.t("subscription.hideURL") : L10n.t("subscription.showURL"))
            }.padding(.leading, 10).padding(.trailing, 4).frame(height: 36)
                .background(Ink.tone, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(invalid ? Color.orange : focused ? Ink.active : Ink.line, lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            if invalid {
                Label(L10n.t("error.profile.httpsRequired"), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Ink.sub)
            }
        }.onAppear { focused = true }.onChange(of: reveal) { focused = true }
    }
}

struct Subscription: View {
    let client: Client
    @Environment(\.dismiss) private var dismiss
    @LocalState private var input = ""
    var url: URL? { SubscriptionField.parse(input) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L10n.t("subscription.title"), systemImage: "link").font(InterfaceFont.sheetTitle)
            SubscriptionField(input: $input)
            Text(L10n.t("subscription.note"))
                .font(.callout).foregroundStyle(Ink.sub).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L10n.t("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.t("subscription.add")) {
                    if let url {
                        dismiss()
                        client.subscribe(url)
                    }
                }.keyboardShortcut(.defaultAction).disabled(
                    url == nil || client.busy)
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
        ToolbarSegments {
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
    var body: some View {
        if client.running {
            let groups = NodeGroup.live(
                client.groups, template: client.active.template, global: client.mode == .global)
            NodeBrowser(client: client, groups: groups, layout: $layout)
                .id(client.active.selectionKey)
        } else {
            OfflineView(client: client, rules: false)
        }
    }
}

struct NodeWarning: View {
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
        ZStack(alignment: layout == .list ? .trailing : .bottomTrailing) {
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
                        Text(name).fontWeight(selected ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        Text(item.type).lineLimit(1)
                        if item.udp {
                            Text("UDP").font(.system(size: 9, weight: .medium)).foregroundStyle(Ink.sub)
                                .padding(.horizontal, 4).frame(height: 14)
                                .background(Ink.tone, in: RoundedRectangle(cornerRadius: 4))
                        }
                    }.font(.caption).foregroundStyle(Ink.sub)
                        .frame(width: layout == .list ? 125 : nil, alignment: .leading)
                        .padding(.trailing, layout == .list ? 105 : 80)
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
            }.lineLimit(1).frame(width: layout == .list ? 105 : 83, alignment: .trailing)
                .offset(y: layout == .list ? 0 : 2)
        }.padding(.horizontal, 10).padding(.vertical, layout == .list ? 1 : 8)
            .background {
                if layout == .grid {
                    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                    shape.fill(Ink.raised)
                        .overlay {
                            shape.fill(
                                selected
                                    ? Ink.downloadStroke.opacity(0.11)
                                    : hover && item.selectable ? Ink.tone : Color.clear)
                        }
                        .overlay {
                            shape.strokeBorder(
                                selected ? Ink.downloadStroke.opacity(0.82) : Ink.line,
                                lineWidth: selected ? 1.2 : 0.65)
                        }
                        .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                } else {
                    Color.clear.softSelection(selected, hovered: hover && item.selectable, radius: 8)
                }
            }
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
    @LocalState private var confirmClear = false
    var body: some View {
        let rows = (frozen ?? (liveUpdates ? client.logs : [])).reversed().filter {
            (level == nil || level == $0.kind)
                && (query.isEmpty || $0.text.localizedCaseInsensitiveContains(query))
        }
        VStack(spacing: 0) {
            HStack {
                TextSegments(
                    label: L10n.t("logs.filter.level"), selection: $level,
                    options: [nil] + LogEntry.Level.allCases.map(Optional.some)
                ) {
                    $0?.title ?? L10n.t("common.all")
                }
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
                Button {
                    frozen = frozen == nil ? client.logs : nil
                } label: {
                    Label(
                        frozen == nil ? L10n.t("common.pause") : L10n.t("common.resume"),
                        systemImage: frozen == nil ? "pause.fill" : "play.fill")
                }.buttonStyle(LightButtonStyle(selected: frozen != nil)).fixedSize()
                Menu {
                    Button(L10n.t("common.exportEllipsis"), systemImage: "square.and.arrow.up") { export(rows) }
                        .disabled(rows.isEmpty)
                    Divider()
                    Button(L10n.t("logs.clearHelp"), systemImage: "trash", role: .destructive) {
                        confirmClear = true
                    }
                    .disabled(client.logs.isEmpty && frozen == nil)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 15))
                }.menuStyle(.button).menuIndicator(.hidden).accessibilityLabel(L10n.t("profiles.menu.more"))
                    .confirmationDialog(
                        L10n.t("logs.clearConfirm"), isPresented: $confirmClear, titleVisibility: .visible
                    ) {
                        Button(L10n.t("logs.clearHelp"), role: .destructive) {
                            frozen = nil
                            client.logs = []
                        }
                    }
            }.lineLimit(1).buttonStyle(LightButtonStyle()).padding(.horizontal, 20).padding(.vertical, 12)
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
                        EmptyState(.noMatches, L10n.t("empty.search", query)) {
                            Button(L10n.t("header.search.clear")) { client.filter = "" }
                        }
                    } else if level != nil {
                        EmptyState(.noMatches, L10n.t("logs.empty.filtered")) {
                            Button(L10n.t("requests.reset")) { level = nil }
                        }
                    } else {
                        EmptyState(
                            .feature(Page.logs.symbol), L10n.t("logs.empty"),
                            note: frozen == nil ? L10n.t("logs.empty.note") : L10n.t("empty.paused")
                        ) {
                            if frozen != nil { Button(L10n.t("common.resume")) { frozen = nil } }
                        }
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

import ClashCore
import ClashL10n
import SwiftUI

struct MenuContent: View {
    @Environment(\.liveUpdates) private var liveUpdates
    @Environment(\.openWindow) private var openWindow
    let client: Client

    private func show(_ page: Page) {
        client.ensureRegularActivationPolicy()
        client.page = page
        openWindow(id: SceneID.main)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showSettings() {
        client.revealSettings { openWindow(id: SceneID.settings) }
    }

    var body: some View {
        // MenuBarExtra resizes an open panel around its center. Keep the top edge
        // anchored by giving each state the same footprint, including errors.
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                CoreStatus(client: client)
                Spacer(minLength: 0)
                if client.running { RoutePicker(client: client).fixedSize() }
                KernelButton(client: client, compact: client.running)
            }.frame(height: 32)
            VStack(spacing: 7) {
                HStack {
                    ProxySwitch(client: client)
                    Spacer()
                    TunnelSwitch(client: client)
                }.frame(height: 26)
                Hairline()
                Destination(client: client, compact: true).frame(height: 28)
            }.padding(.horizontal, 12).padding(.vertical, 8)
                .controlSurface(radius: 12)
                .padding(.horizontal, -6)
            if liveUpdates {
                MenuTraffic(client: client) { show(.logs) }
            } else {
                Color.clear.frame(height: 72)
            }
            shortcuts.frame(height: 28)
            Hairline()
            footer.frame(height: 28)
        }
        .lineLimit(1)
        .padding(.horizontal, 18)
        .frame(width: 396, height: 340)
        .themedSheet()
    }

    private var shortcuts: some View {
        HStack(spacing: 12) {
            Menu {
                if !client.profiles.isEmpty {
                    Picker(
                        L10n.t("page.profiles"),
                        selection: Binding(
                            get: { client.active.id },
                            set: { id in
                                if let profile = client.profiles.first(where: { $0.id == id }) {
                                    show(.profiles)
                                    client.activate(profile)
                                }
                            })
                    ) {
                        ForEach(client.profiles) { profile in Text(profile.displayName).tag(profile.id) }
                    }.pickerStyle(.inline)
                    Divider()
                }
                if !client.library.pending.isEmpty {
                    Button(L10n.t("count.pendingProfiles", client.library.pending.count)) { show(.profiles) }
                }
                Button(L10n.t("menubar.manageProfiles")) { show(.profiles) }
            } label: {
                menuLabel(
                    client.library.pending.isEmpty ? L10n.t("menubar.profiles") : L10n.t("menubar.pending"),
                    symbol: Page.profiles.symbol)
            }.disabled(client.busy).help(L10n.t("menubar.currentProfileHelp", client.active.displayName))
            Spacer(minLength: 0)
            ProxyMenuButton(client: client, manage: { show(.nodes) }) {
                menuLabel(L10n.t("menubar.proxies"), symbol: Page.nodes.symbol)
            }.disabled(client.busy || !client.running)
                .help(
                    client.running ? L10n.t("menubar.switchProxyHelp") : L10n.t("menubar.switchProxyDisabledHelp"))
            Spacer(minLength: 0)
            Button {
                client.connectionQuery = ""
                client.includeRecent = false
                show(.connections)
            } label: {
                HStack(spacing: 6) {
                    Text(L10n.t("menubar.activeConnections"))
                    if liveUpdates { ActiveConnectionCount(client: client) }
                    Image(systemName: "chevron.right").font(.caption)
                }.frame(height: 24).contentShape(Rectangle())
            }.disabled(!client.running)
        }
        .font(InterfaceFont.toolbar)
        .foregroundStyle(Ink.sub)
        .menuStyle(.button).buttonStyle(LightButtonStyle()).menuIndicator(.hidden)
    }

    private func menuLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(title)
            Image(systemName: "chevron.down").font(.caption)
        }.frame(height: 24).contentShape(Rectangle())
    }

    private var footer: some View {
        HStack {
            Button(L10n.t("menubar.openMainWindow"), systemImage: "macwindow") { show(client.page) }
            Spacer()
            Button {
                showSettings()
            } label: {
                Image(systemName: "gearshape").contentShape(Rectangle())
            }.help(L10n.t("common.openSettings")).accessibilityLabel(L10n.t("common.openSettings"))
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "rectangle.portrait.and.arrow.right")
            }.help(L10n.t("common.quit")).accessibilityLabel(L10n.t("common.quit"))
        }.buttonStyle(LightButtonStyle())
    }
}

// Keep the one-second observations local to the views that display them.
private struct ActiveConnectionCount: View {
    let client: Client

    var body: some View {
        Text("\(client.ledger.live.count)").monospacedDigit().foregroundStyle(Ink.blue)
    }
}

private struct MenuTraffic: View {
    let client: Client
    let showLogs: () -> Void

    var body: some View {
        let points = client.network.selected.points
        return VStack(spacing: 8) {
            HStack(spacing: 14) {
                Text("↓ " + rate(points.last?.down ?? 0)).foregroundStyle(Ink.down)
                Text("↑ " + rate(points.last?.up ?? 0)).foregroundStyle(Ink.up)
                Spacer(minLength: 0)
                TrafficSource(client: client)
            }.font(.callout.monospacedDigit()).frame(height: 16)
            Group {
                if let error = client.message ?? client.inlineIssue?.text {
                    HStack(spacing: 6) {
                        Button {
                            showLogs()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                Text(error).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right")
                            }.foregroundStyle(Ink.label).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(error)
                        Button {
                            if client.message != nil { client.message = nil } else { client.inlineIssue = nil }
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.quiet)
                        }.buttonStyle(.plain)
                            .help(L10n.t("menubar.dismissError"))
                            .accessibilityLabel(L10n.t("menubar.dismissErrorAccessibility"))
                    }
                } else {
                    if points.isEmpty {
                        Text(L10n.t("overview.waiting")).font(.callout).foregroundStyle(Ink.quiet)
                    } else {
                        Scope(points: points, seconds: 60, compact: true)
                    }
                }
            }.frame(height: 48)
        }
    }
}

// SwiftUI keeps inline pickers alive after the menu closes. Build the native
// menu for a single interaction, outside the live traffic and connection views.
private struct ProxyMenuButton<Label: View>: View {
    let client: Client
    let manage: () -> Void
    @ViewBuilder let label: () -> Label
    @LocalState private var anchor = NSView()

    var body: some View {
        Button(action: present, label: label)
            .background(MenuAnchor(view: anchor).allowsHitTesting(false))
    }

    private func present() {
        guard client.running, !client.busy, anchor.window != nil else { return }
        let menu = ProxyMenu.make(
            groups: client.groups, switching: client.switchingGroups,
            select: { [client] group, node in
                guard client.proxies[group]?.all?.contains(node) == true else { return }
                client.select(group, node)
            }, manage: manage)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
    }

    private struct MenuAnchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ nsView: NSView, context: Context) {}
    }
}

@MainActor enum ProxyMenu {
    static func make(
        groups: [Proxy], switching: Set<String>,
        select: @escaping (String, String) -> Void, manage: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let groups = groups.filter { $0.type == "Selector" && $0.hidden != true }
        for group in groups {
            let items: NSMenu
            let enabled = !switching.contains(group.name)
            if groups.count == 1 {
                items = menu
            } else {
                items = NSMenu(title: group.name)
                items.autoenablesItems = false
                let parent = menu.addItem(withTitle: group.name, action: nil, keyEquivalent: "")
                parent.submenu = items
                parent.isEnabled = enabled
            }
            for node in group.all ?? [] {
                let item = ActionItem(node) { [name = group.name] in select(name, node) }
                item.state = node == group.now ? .on : .off
                item.isEnabled = enabled
                items.addItem(item)
            }
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.addItem(ActionItem(L10n.t("menubar.manageProxies"), perform: manage))
        return menu
    }
}

private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, perform: @escaping () -> Void) {
        handler = perform
        super.init(title: title, action: #selector(invokeAction), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func invokeAction() { handler() }
}

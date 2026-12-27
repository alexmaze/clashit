import ClashCore
import ClashL10n
import SwiftUI

struct MenuContent: View {
    @Environment(\.colorScheme) private var scheme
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
        VStack(spacing: 12) {
            Destination(client: client, compact: true).frame(height: 86)
            traffic
            Divider()
            HStack(spacing: 8) {
                KernelButton(client: client)
                RoutePicker(client: client)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Text(L10n.t("menubar.systemProxy")).font(.system(size: 12, weight: .medium))
                    ProxySwitch(client: client).labelsHidden()
                }.fixedSize()
            }.frame(height: 32)
            shortcuts.frame(height: 24)
            Divider()
            footer.frame(height: 22)
        }
        .lineLimit(1)
        .padding(.horizontal, 18)
        .frame(width: 396, height: 340)
        .foregroundStyle(Ink.label).tint(Ink.blue)
        .background(alignment: .top) {
            LandscapeView(scene: client.landscape, night: scheme == .dark).equatable().frame(height: 126)
        }.background(Ink.sheet)
        .onAppear { client.menuPopoverVisible = true }
        .onDisappear { client.menuPopoverVisible = false }
    }

    private var traffic: some View {
        let points = client.network.selected.points
        return VStack(spacing: 8) {
            HStack(spacing: 14) {
                Text("↓ " + rate(points.last?.down ?? 0)).foregroundStyle(Ink.down)
                Text("↑ " + rate(points.last?.up ?? 0)).foregroundStyle(Ink.up)
                Spacer(minLength: 0)
                Text(client.network.showCore ? L10n.t("menubar.proxyTraffic") : L10n.t("menubar.localNetwork"))
                    .foregroundStyle(Ink.quiet)
            }.font(.callout.monospacedDigit()).frame(height: 16)
            Group {
                if let error = client.message {
                    HStack(spacing: 6) {
                        Button {
                            show(.logs)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle")
                                Text(error).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right")
                            }.foregroundStyle(.orange).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(error)
                        Button {
                            client.message = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.quiet)
                        }.buttonStyle(.plain)
                            .help(L10n.t("menubar.dismissError"))
                            .accessibilityLabel(L10n.t("menubar.dismissErrorAccessibility"))
                    }
                } else {
                    Scope(points: points, seconds: 60, compact: true)
                }
            }.frame(height: 48)
        }
    }

    private var shortcuts: some View {
        let groups = client.groups.filter { $0.type == "Selector" }
        return HStack(spacing: 12) {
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
            Menu {
                if let group = groups.first, groups.count == 1 {
                    nodes(in: group)
                } else {
                    ForEach(groups) { group in
                        Menu(group.name) { nodes(in: group) }
                    }
                }
                Divider()
                Button(L10n.t("menubar.manageProxies")) { show(.nodes) }
            } label: {
                menuLabel(L10n.t("menubar.proxies"), symbol: Page.nodes.symbol)
            }.disabled(client.busy || !client.running)
                .help(client.running ? L10n.t("menubar.switchProxyHelp") : L10n.t("menubar.switchProxyDisabledHelp"))
            Spacer(minLength: 0)
            Button {
                client.connectionQuery = ""
                client.includeRecent = false
                show(.connections)
            } label: {
                HStack(spacing: 6) {
                    Text(L10n.t("menubar.activeConnections"))
                    Text("\(client.ledger.live.count)").monospacedDigit().foregroundStyle(Ink.blue)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }.frame(height: 24).contentShape(Rectangle())
            }.disabled(!client.running)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Ink.sub)
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }

    private func menuLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(title)
            Image(systemName: "chevron.down").font(.caption.weight(.semibold))
        }.frame(height: 24).contentShape(Rectangle())
    }

    private func nodes(in group: Proxy) -> some View {
        Picker(group.name, selection: Binding(get: { group.now ?? "" }, set: { client.select(group.name, $0) })) {
            ForEach(group.all ?? [], id: \.self) { name in Text(name).tag(name) }
        }.pickerStyle(.inline)
    }

    private var footer: some View {
        HStack {
            Button(L10n.t("menubar.openMainWindow")) { show(.home) }
            Spacer()
            TunnelSwitch(client: client).controlSize(.mini)
            Button {
                showSettings()
            } label: {
                Image(systemName: "gearshape").contentShape(Rectangle())
            }.help(L10n.t("common.settingsShortcutHelp")).accessibilityLabel(L10n.t("common.openSettings"))
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "rectangle.portrait.and.arrow.right")
            }.help(L10n.t("common.quit")).accessibilityLabel(L10n.t("common.quit"))
        }.buttonStyle(.borderless)
    }
}

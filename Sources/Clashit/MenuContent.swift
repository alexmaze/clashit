import ClashCore
import SwiftUI

struct MenuContent: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow
    let client: Client

    private func show(_ page: Page) {
        client.ensureRegularActivationPolicy()
        client.page = page
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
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
                    Text("系统代理").font(.system(size: 12, weight: .medium))
                    ProxySwitch(client: client).labelsHidden()
                }.fixedSize()
            }.frame(height: 32)
            shortcuts.frame(height: 24)
            Divider()
            footer.frame(height: 22)
        }
        .lineLimit(1)
        .padding(.horizontal, 18)
        .frame(width: 352, height: 340)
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
                Text(client.network.showCore ? "代理流量" : "本机网络").foregroundStyle(Ink.quiet)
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
                        }.buttonStyle(.plain).help("忽略提示").accessibilityLabel("忽略错误提示")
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
                        "配置文件",
                        selection: Binding(
                            get: { client.active.id },
                            set: { id in
                                if let profile = client.profiles.first(where: { $0.id == id }) {
                                    show(.profiles)
                                    client.activate(profile)
                                }
                            })
                    ) {
                        ForEach(client.profiles) { profile in Text(profile.name).tag(profile.id) }
                    }.pickerStyle(.inline)
                    Divider()
                }
                if !client.library.pending.isEmpty {
                    Button("\(client.library.pending.count) 份配置待处理") { show(.profiles) }
                }
                Button("管理配置…") { show(.profiles) }
            } label: {
                menuLabel(client.library.pending.isEmpty ? "配置" : "待处理", symbol: Page.profiles.symbol)
            }.disabled(client.busy).help("当前配置 · " + client.active.name)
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
                Button("管理策略组…") { show(.nodes) }
            } label: {
                menuLabel("策略组", symbol: Page.nodes.symbol)
            }.disabled(client.busy || !client.running).help(client.running ? "切换节点" : "启动内核后可切换节点")
            Spacer(minLength: 0)
            Button {
                client.connectionQuery = ""
                client.includeRecent = false
                show(.connections)
            } label: {
                HStack(spacing: 6) {
                    Text("活动连接")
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
            Button("打开主窗口") { show(.home) }
            Spacer()
            TunnelSwitch(client: client).controlSize(.mini)
            SettingsLink { Image(systemName: "gearshape") }
                .simultaneousGesture(TapGesture().onEnded { client.ensureRegularActivationPolicy() })
                .help("设置 ⌘,").accessibilityLabel("打开设置")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "rectangle.portrait.and.arrow.right")
            }.help("退出 Clashit").accessibilityLabel("退出 Clashit")
        }.buttonStyle(.borderless)
    }
}

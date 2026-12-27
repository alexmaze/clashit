import ClashCore
import ClashL10n
import SwiftUI

struct Overview: View {
    let client: Client
    let edge: CGFloat
    let sceneHeight: CGFloat

    var body: some View {
        GeometryReader { bounds in
            let intro = sceneHeight - ChromeLayout.headerHeight
            let plotHeight = min(470, max(104, bounds.size.height - intro - 300))
            ScrollView {
                VStack(spacing: 0) {
                    Destination(client: client).frame(height: intro)
                    TrafficPanel(client: client, plotHeight: plotHeight)
                    Rectangle().fill(Ink.line).frame(height: 1).padding(.top, 20)
                    ActivityPanel(client: client)
                }.padding(.horizontal, edge).padding(.bottom, 14)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct Destination: View {
    let client: Client
    var compact = false
    var outlet: Outlet { client.outlet }
    var status: String {
        if let operation = client.operation { return operation }
        if client.tunnel.active { return L10n.t("overview.status.tunActive") }
        if client.proxyEnabled {
            return client.running ? L10n.t("overview.status.proxyConnected") : L10n.t("state.restoreProxy")
        }
        return client.running ? L10n.t("overview.status.coreOnly") : L10n.t("overview.status.stopped")
    }
    var title: String { client.running ? outlet.name : client.active.displayName }
    var latency: Int? {
        client.delays[outlet.destination]
    }
    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    StatusDot(on: client.running)
                    Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.sub)
                    if !compact && (client.running || client.proxyEnabled) {
                        if !client.tunnel.active { ProxySwitch(client: client).labelsHidden().controlSize(.mini) }
                        TunnelSwitch(client: client).controlSize(.mini)
                    }
                }
                if compact {
                    Text(title).font(.system(size: 22, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        .minimumScaleFactor(0.9)
                        .frame(maxWidth: geometry.size.width * 0.49, alignment: .leading).help(title)
                } else {
                    Menu {
                        if client.running, let group = outlet.group, let item = client.proxies[group] {
                            Section(group) {
                                ForEach(item.all ?? [], id: \.self) { node in
                                    Button {
                                        client.select(group, node)
                                    } label: {
                                        if node == item.now {
                                            Label(node, systemImage: "checkmark")
                                        } else {
                                            Text(node)
                                        }
                                    }
                                }
                            }
                            Divider()
                        }
                        if !client.profiles.isEmpty {
                            Section(L10n.t("page.profiles")) {
                                ForEach(client.profiles) { profile in
                                    Button {
                                        client.activate(profile)
                                    } label: {
                                        if profile.id == client.active.id {
                                            Label(profile.displayName, systemImage: "checkmark")
                                        } else {
                                            Text(profile.displayName)
                                        }
                                    }
                                }
                            }
                        }
                        if client.running { Button(L10n.t("menubar.manageProxies")) { client.page = .nodes } }
                        Button(L10n.t("menubar.manageProfiles")) { client.page = .profiles }
                        Button(L10n.t("addMenu.subscription")) { client.showSubscription = true }
                        Button(L10n.t("addMenu.importYAML")) { client.chooseFile() }
                    } label: {
                        HStack(spacing: 10) {
                            Text(title).font(.system(size: 37, weight: .semibold))
                                .tracking(-0.6).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(Ink.label)
                            Image(systemName: "chevron.down").font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Ink.quiet).accessibilityHidden(true)
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .frame(maxWidth: geometry.size.width * 0.52, alignment: .leading)
                    .disabled(client.busy).help(
                        client.running
                            ? L10n.t("overview.defaultOutletHelp", outlet.route.joined(separator: " → "))
                            : L10n.t("overview.switchOrImportHelp")
                    )
                    .accessibilityLabel(title)
                }
                HStack(spacing: 7) {
                    if client.running && outlet.destination != "DIRECT" {
                        Button {
                            client.test(outlet.destination)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "cellularbars").foregroundStyle(Ink.green)
                                if client.testing.contains(outlet.destination) {
                                    Text(L10n.t("overview.testing"))
                                } else if let latency {
                                    Text("\(latency) ms")
                                } else if let failure = client.failures[outlet.destination] {
                                    Text(failure.title).foregroundStyle(.orange)
                                } else {
                                    Text(L10n.t("overview.testLatency"))
                                }
                            }
                        }.buttonStyle(.plain).disabled(outlet.destination.hasPrefix("REJECT"))
                    } else {
                        Image(systemName: client.network.adapter.label.contains("Wi-Fi") ? "wifi" : "network")
                        Text(client.network.adapter.name.isEmpty ? L10n.t("common.offline") : client.network.adapter.displayLabel)
                            .lineLimit(1).frame(maxWidth: 140, alignment: .leading)
                    }
                    Divider().frame(height: 11).padding(.horizontal, 3)
                    if let start = client.started {
                        Image(systemName: "clock")
                        Text(start, style: .timer).monospacedDigit().fixedSize()
                    } else {
                        Button {
                            client.copy("127.0.0.1:\(client.port)")
                        } label: {
                            Text("127.0.0.1:\(String(client.port))").monospacedDigit()
                        }.buttonStyle(.plain).help(L10n.t("overview.copyProxyAddressHelp"))
                    }
                }.font(.system(size: 12)).foregroundStyle(Ink.sub)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.bottom, compact ? 0 : 18)
        }
    }
}

private struct TrafficPanel: View {
    let client: Client
    let plotHeight: CGFloat
    var body: some View {
        let network = client.network
        let reading = network.selected.points.last
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                speed(L10n.t("overview.download"), true, reading?.down)
                speed(L10n.t("overview.upload"), false, reading?.up)
                Button {
                    client.connectionQuery = ""
                    client.includeRecent = false
                    client.page = .connections
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.t("overview.activeConnections")).font(.system(size: 12)).foregroundStyle(Ink.sub)
                        Text(String(client.ledger.live.count)).font(.system(size: 28, weight: .medium))
                            .monospacedDigit()
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
                VStack(alignment: .trailing, spacing: 9) {
                    HStack(spacing: 3) {
                        ForEach([1, 5, 10], id: \.self) { minutes in
                            let active = network.seconds == minutes * 60
                            Button {
                                network.seconds = minutes * 60
                            } label: {
                                Text(L10n.t("count.minutes", minutes))
                                    .font(.system(size: 12, weight: active ? .medium : .regular))
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .foregroundStyle(active ? Ink.active : Ink.quiet)
                                    .background(
                                        active ? Ink.blue.opacity(0.105) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                    Menu {
                        Button(L10n.t("menubar.localNetwork")) { network.showCore = false }
                        Button(L10n.t("menubar.proxyTraffic")) { network.showCore = true }.disabled(!client.running)
                    } label: {
                        HStack(spacing: 5) {
                            Text(network.showCore ? L10n.t("menubar.proxyTraffic") : L10n.t("menubar.localNetwork"))
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                                .accessibilityHidden(true)
                        }.foregroundStyle(Ink.quiet).font(.system(size: 11))
                    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                }
            }
            Scope(points: network.selected.points, seconds: network.seconds).frame(height: plotHeight)
        }
    }
    func speed(_ name: String, _ down: Bool, _ speed: Double?) -> some View {
        let (n, u) = amount(speed ?? 0)
        let total = down ? client.network.selected.download : client.network.selected.upload
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: down ? "arrow.down" : "arrow.up").fontWeight(.semibold).foregroundStyle(
                    down ? Ink.down : Ink.up)
                Text(name).foregroundStyle(Ink.sub)
            }.font(.system(size: 12))
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(speed == nil ? "—" : n).font(.system(size: 28, weight: .medium)).tracking(-0.65)
                    .monospacedDigit()
                if speed != nil {
                    Text(u + "/s").font(.system(size: 12)).foregroundStyle(Ink.quiet)
                }
            }.lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .help(L10n.t("overview.sessionTotalHelp", name, bytes(total)))
    }
}

private struct ActivityPanel: View {
    let client: Client
    var body: some View {
        let apps = client.ledger.activeApps
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text(apps.isEmpty ? L10n.t("overview.networkEnvironment") : L10n.t("overview.activeApps"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if let report = client.reportCard, apps.isEmpty && client.builtIn && client.probe == nil {
                    Button {
                        client.page = .tools
                    } label: {
                        Label(L10n.t("overview.loopbackVerified"), systemImage: "checkmark.seal")
                            .foregroundStyle(Ink.green)
                    }.buttonStyle(.plain).help(L10n.t("overview.loopbackVerifiedHelp", bytes(report.bytes)))
                }
                if apps.isEmpty && client.builtIn {
                    Button {
                        client.diagnose()
                    } label: {
                        Label(
                            client.probe != nil ? L10n.t("overview.loopbackRunning") : L10n.t("overview.loopbackStart"),
                            systemImage: "waveform.path.ecg")
                    }.buttonStyle(.plain).foregroundStyle(Ink.blue)
                        .disabled(client.probe != nil || client.busy)
                        .help(L10n.t("overview.loopbackHelp"))
                    Divider().frame(height: 12)
                }
                if apps.isEmpty {
                    Button {
                        client.page = .tools
                    } label: {
                        more(L10n.t("page.diagnostics"))
                    }.buttonStyle(.plain)
                } else {
                    Button {
                        client.usageDimension = .process
                        client.page = .usage
                    } label: {
                        more(L10n.t("overview.viewAll"))
                    }.buttonStyle(.plain)
                }
            }.font(.system(size: 12)).frame(height: 32).padding(.bottom, 4)
            if apps.isEmpty {
                environment
            } else {
                ForEach(apps.prefix(3)) { app in
                    Button {
                        client.connectionQuery = app.id
                        client.includeRecent = false
                        client.page = .connections
                    } label: {
                        AppLine(activity: app)
                    }.buttonStyle(.plain)
                }
                if apps.count < 3 { addressLine }
            }
        }.padding(.top, 13)
    }

    private func more(_ title: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Image(systemName: "chevron.right").font(.system(size: 10))
        }
        .foregroundStyle(Ink.sub)
    }
    private func row<Content: View>(_ icon: String, _ label: String, @ViewBuilder value: () -> Content) -> some View
    {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 15)).frame(width: 24).foregroundStyle(Ink.quiet)
            Text(label).fontWeight(.medium)
            Spacer()
            value().foregroundStyle(Ink.sub).lineLimit(1).monospacedDigit()
        }.frame(height: 43).overlay(alignment: .top) { Rectangle().fill(Ink.line).frame(height: 0.5) }
    }
    private var addressLine: some View {
        row("point.3.connected.trianglepath.dotted", L10n.t("overview.mixedPort")) {
            Button {
                client.copy("127.0.0.1:\(client.port)")
            } label: {
                HStack(spacing: 8) {
                    Text("127.0.0.1:\(String(client.port))")
                    Image(systemName: "doc.on.doc").font(.callout)
                }
            }.buttonStyle(.plain).help(L10n.t("overview.copyAddressHelp"))
        }
    }
    @ViewBuilder private var environment: some View {
        let adapter = client.network.adapter
        row("network", L10n.t("menubar.localNetwork")) {
            HStack(spacing: 16) {
                Text(adapter.name)
                Button(adapter.ip.isEmpty ? L10n.t("common.disconnected") : adapter.ip) { client.copy(adapter.ip) }
                    .buttonStyle(.plain).disabled(adapter.ip.isEmpty)
            }
        }
        addressLine
        row("doc.text", L10n.t("page.profiles")) {
            HStack(spacing: 16) {
                Button(client.active.displayName) { client.page = .profiles }.buttonStyle(.plain)
                AddMenu(client: client).controlSize(.small).menuStyle(.borderlessButton)
            }
        }
    }
}

private struct AppLine: View {
    let activity: AppActivity
    @LocalState private var image: NSImage?
    @LocalState private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            if let image {
                Image(nsImage: image).resizable().frame(width: 26, height: 26)
            } else {
                Image(systemName: "app.dashed").font(.title2).foregroundStyle(Ink.quiet).frame(
                    width: 26, height: 26)
            }
            Text(TrafficLabel.localized(activity.id)).fontWeight(.medium).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            let target = L10n.listJoin(activity.policies.sorted())
            Label(
                target == "DIRECT" ? L10n.t("outlet.directShort") : target,
                systemImage: target == "DIRECT" ? "arrow.right" : "arrow.turn.up.right"
            )
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(Ink.sub).help(target)
            Text(rate(activity.bytesPerSecond)).monospacedDigit().frame(width: 102, alignment: .trailing)
                .foregroundStyle(Ink.sub)
            Canvas { context, size in
                let top = max(1, activity.samples.max() ?? 1)
                let step = size.width / CGFloat(max(10, activity.samples.count - 1))
                var path = Path()
                for (i, sample) in activity.samples.reversed().enumerated() {
                    let p = CGPoint(
                        x: size.width - step * CGFloat(i), y: 2 + (size.height - 4) * (1 - sample / top))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(target == "DIRECT" ? Ink.up : Ink.down), lineWidth: 1.3)
            }.frame(width: 96, height: 24).padding(.leading, 10).accessibilityHidden(true)
        }
        .frame(height: 43).contentShape(Rectangle())
        .background(hovered ? Ink.tone : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 0.5) }
        .onHover { hovered = $0 }
        .onChange(of: activity.path, initial: true) {
            image = nil
            if let path = activity.path, path == Bundle.main.executablePath {
                image = ClashitIcon.image
            } else if let path = activity.path, let end = path.range(of: ".app/") {
                let app = String(path[..<end.lowerBound]) + ".app"
                if app.hasPrefix("/") && FileManager.default.fileExists(atPath: app) {
                    image = NSWorkspace.shared.icon(forFile: app)
                }
            }
        }
    }
}

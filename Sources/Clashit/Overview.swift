import ClashCore
import ClashL10n
import SwiftUI

struct Overview: View {
    let client: Client
    let edge: CGFloat

    var body: some View {
        GeometryReader { bounds in
            let showRouting = client.running || client.proxyEnabled || client.tunnel.active
            let headerHeight: CGFloat = client.running ? 72 : (showRouting ? 50 : 0)
            // Reserve space for three active apps while running so traffic does not resize the plot.
            let bottomRows: CGFloat = client.running ? 3 : 2
            let plotHeight = min(540, max(108, bounds.size.height - headerHeight - 192 - 43 * bottomRows))
            ScrollView {
                VStack(spacing: 0) {
                    if showRouting {
                        Destination(client: client).frame(height: headerHeight)
                        Hairline()
                    }
                    TrafficPanel(client: client, plotHeight: plotHeight)
                        .padding(.top, showRouting ? 22 : 28)
                    Hairline().padding(.top, 18)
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
    var title: String { client.running ? outlet.name : client.active.displayName }
    var latency: Int? { client.delays[outlet.destination] }

    var body: some View {
        let uncertain = !client.unconfirmedGroups.isDisjoint(with: outlet.route)
        let caption =
            uncertain
            ? L10n.t("overview.lastKnown")
            : client.running ? L10n.t("overview.defaultOutlet") : L10n.t("page.profiles")
        HStack(spacing: compact ? 8 : 12) {
            if compact {
                Text(caption).foregroundStyle(Ink.sub).fixedSize()
                Spacer(minLength: 0)
                Text(title).lineLimit(1).truncationMode(.middle).help(title)
            } else if client.running {
                outletMenu(caption: caption, uncertain: uncertain)
            }
            if !uncertain && (client.running || compact) {
                latencyButton.font(.callout.monospacedDigit()).foregroundStyle(Ink.sub).fixedSize()
                    .background {
                        if !compact && latency != nil && outlet.destination != "DIRECT" {
                            Capsule().fill(Ink.tone)
                        }
                    }
            }
            if !compact {
                if client.running { Spacer(minLength: 0) }
                if client.running || client.proxyEnabled {
                    ProxySwitch(client: client).fixedSize().padding(.trailing, 8)
                }
                if client.running || client.tunnel.active { TunnelSwitch(client: client).fixedSize() }
                if !client.running { Spacer(minLength: 0) }
            }
        }.font(InterfaceFont.body)
    }

    private func outletMenu(caption: String, uncertain: Bool) -> some View {
        Menu {
            if let group = outlet.group, let item = client.proxies[group] {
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
            Button(L10n.t("menubar.manageProxies")) { client.page = .nodes }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: Page.nodes.symbol).font(.system(size: 18))
                    .foregroundStyle(Ink.active).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(caption).font(.callout).foregroundStyle(uncertain ? Color.orange : Ink.sub)
                    HStack(spacing: 7) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Ink.quiet)
                    }
                }
                .frame(maxWidth: 210, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(4)
        }
        .menuStyle(.button).buttonStyle(LightButtonStyle()).menuIndicator(.hidden)
        .padding(.leading, -8)
        .disabled(client.busy)
        .help(L10n.t("overview.defaultOutletHelp", outlet.route.joined(separator: " → ")))
        .accessibilityLabel(caption)
        .accessibilityValue(title)
    }

    @ViewBuilder private var latencyButton: some View {
        if client.running && outlet.destination != "DIRECT" {
            Button {
                client.test(outlet.destination)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cellularbars").foregroundStyle(
                        latency.map { $0 < 300 ? Ink.green : Color.orange } ?? Ink.sub)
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
            }.buttonStyle(LightButtonStyle()).disabled(
                outlet.destination.hasPrefix("REJECT") || client.testing.contains(outlet.destination)
            )
            .help(L10n.t("overview.testLatency"))
        } else if !client.running {
            Button {
                client.copy("127.0.0.1:\(client.port)")
            } label: {
                HStack(spacing: 4) {
                    Text("127.0.0.1:\(String(client.port))").monospacedDigit()
                    Image(systemName: client.notice == L10n.t("common.copied") ? "checkmark" : "doc.on.doc")
                }
            }.buttonStyle(LightButtonStyle()).help(L10n.t("overview.copyProxyAddressHelp"))
        }
    }
}

private struct TrafficPanel: View {
    let client: Client
    let plotHeight: CGFloat
    var body: some View {
        let network = client.network
        let reading = network.selected.points.last
        VStack(spacing: 20) {
            HStack(alignment: .top, spacing: 12) {
                speed(L10n.t("overview.download"), true, reading?.down)
                speed(L10n.t("overview.upload"), false, reading?.up)
                Button {
                    client.connectionQuery = ""
                    client.includeRecent = false
                    client.page = .connections
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 5) {
                            Text(L10n.t("overview.activeConnections"))
                            Image(systemName: "chevron.right").font(.caption)
                        }.font(InterfaceFont.body).foregroundStyle(Ink.sub).lineLimit(1).frame(height: 18)
                        Text(String(client.ledger.live.count)).font(InterfaceFont.metric)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(LightButtonStyle()).disabled(!client.running)
                VStack(alignment: .trailing, spacing: 7) {
                    ToolbarSegments {
                        ForEach([1, 5, 10], id: \.self) { minutes in
                            let active = network.seconds == minutes * 60
                            Button {
                                network.seconds = minutes * 60
                            } label: {
                                Text(L10n.t("count.minutes", minutes)).fixedSize()
                                    .font(InterfaceFont.toolbar)
                                    .padding(.horizontal, 6).padding(.vertical, 4)
                                    .foregroundStyle(active ? Ink.label : Ink.quiet)
                            }.buttonStyle(LightButtonStyle(selected: active)).accessibilityAddTraits(
                                active ? .isSelected : [])
                        }
                    }
                    TrafficSource(client: client).padding(.trailing, 4)
                }
                .fixedSize()
            }
            Scope(points: network.selected.points, seconds: network.seconds).frame(height: plotHeight)
                .overlay {
                    if reading == nil {
                        Text(L10n.t("overview.waiting")).font(.callout).foregroundStyle(Ink.sub)
                            .padding(.horizontal, 14).padding(.vertical, 7).controlSurface(radius: 14)
                    }
                }
        }
    }
    func speed(_ name: String, _ down: Bool, _ speed: Double?) -> some View {
        let (n, u) = amount(speed ?? 0)
        let total = down ? client.network.selected.download : client.network.selected.upload
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: down ? "arrow.down" : "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(down ? Ink.down : Ink.up)
                    .frame(width: 18, height: 18)
                    .background((down ? Ink.downloadStroke : Ink.uploadStroke).opacity(0.16), in: Circle())
                Text(name).foregroundStyle(down ? Ink.down : Ink.up)
            }.font(InterfaceFont.body.weight(.medium))
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(speed == nil ? "—" : n).font(InterfaceFont.metric).tracking(-0.45)
                if speed != nil {
                    Text(u + "/s").font(InterfaceFont.body).foregroundStyle(Ink.quiet)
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
                    .font(InterfaceFont.sectionTitle)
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
                            client.probe != nil
                                ? L10n.t("overview.loopbackRunning") : L10n.t("overview.loopbackStart"),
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
            Text(label).font(InterfaceFont.body)
            Spacer()
            value().foregroundStyle(Ink.sub).lineLimit(1).monospacedDigit()
        }.frame(height: 43)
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
            }.buttonStyle(LightButtonStyle()).help(L10n.t("overview.copyAddressHelp"))
        }
    }
    @ViewBuilder private var environment: some View {
        let adapter = client.network.adapter
        row("network", L10n.t("menubar.localNetwork")) {
            HStack(spacing: 16) {
                Text(adapter.name)
                Button {
                    client.copy(adapter.ip)
                } label: {
                    HStack(spacing: 8) {
                        Text(adapter.ip.isEmpty ? L10n.t("common.disconnected") : adapter.ip)
                        if !adapter.ip.isEmpty { Image(systemName: "doc.on.doc").font(.callout) }
                    }
                }.buttonStyle(LightButtonStyle()).disabled(adapter.ip.isEmpty).help(L10n.t("common.copy"))
            }
        }
        addressLine
    }
}

private struct AppLine: View {
    let activity: AppActivity
    @LocalState private var image: NSImage?
    @LocalState private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            if let image {
                Image(nsImage: image).resizable().frame(width: 24, height: 24)
            } else {
                Image(systemName: "app.dashed").font(.system(size: 18)).foregroundStyle(Ink.quiet)
                    .frame(width: 24, height: 24)
            }
            Text(TrafficLabel.localized(activity.id)).lineLimit(1)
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
                context.stroke(
                    path, with: .color(target == "DIRECT" ? Ink.uploadStroke : Ink.downloadStroke), lineWidth: 1.3)
            }.frame(width: 96, height: 24).padding(.leading, 10).accessibilityHidden(true)
        }
        .padding(.horizontal, 8).frame(height: 43).contentShape(Rectangle())
        .background(hovered ? Ink.tone : .clear, in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, -8).onHover { hovered = $0 }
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

struct TrafficSource: View {
    let client: Client
    var body: some View {
        let network = client.network
        Menu {
            Picker(
                L10n.t("overview.source"),
                selection: Binding(
                    get: { network.showCore }, set: { network.showCore = $0 })
            ) {
                Text(L10n.t("menubar.localNetwork")).tag(false)
                Text(L10n.t("menubar.proxyTraffic")).tag(true).disabled(!client.running)
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Text(network.showCore ? L10n.t("menubar.proxyTraffic") : L10n.t("menubar.localNetwork"))
                Image(systemName: "chevron.down").font(.system(size: 9)).accessibilityHidden(true)
            }.foregroundStyle(Ink.sub).font(InterfaceFont.toolbar).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help(L10n.t("overview.source"))
    }
}

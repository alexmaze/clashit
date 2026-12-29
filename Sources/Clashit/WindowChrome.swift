import AppKit
import ClashCore
import ClashL10n
import SwiftUI

enum ChromeLayout {
    static let inset: CGFloat = 7
    static let headerHeight: CGFloat = 48
    static let sidebarRowHeight = headerHeight - 2 * inset
}

/// The full-size content view draws the toolbar. Let AppKit position and
/// hit-test its own traffic lights, including during full-screen transitions.
private struct WindowTitlebar: NSViewRepresentable {
    let identifier: String

    final class Anchor: NSView {
        var toolbarID = ""
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.toolbarStyle = .unified
            if window.toolbar == nil {
                window.toolbar = NSToolbar(identifier: NSToolbar.Identifier(toolbarID))
            }
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.toolbarID = identifier
        return anchor
    }
    func updateNSView(_ view: Anchor, context: Context) {}
}

/// The native window keeps its traffic lights. Only the open space between controls is draggable.
struct DragSurface: NSViewRepresentable {
    final class Grip: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                if window?.standardWindowButton(.zoomButton)?.isEnabled == true { window?.performZoom(nil) }
            } else {
                window?.performDrag(with: event)
            }
        }
    }
    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ nsView: Grip, context: Context) {}
}

struct WindowChrome: ViewModifier {
    let identifier: String
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func body(content: Content) -> some View {
        content
            .background {
                if !opaque { WindowMaterial() }
                Ink.rail.opacity(opaque ? 1 : 0.97)
            }
            .background(WindowTitlebar(identifier: identifier).allowsHitTesting(false))
            .font(InterfaceFont.body).foregroundStyle(Ink.label).tint(Ink.active)
            .ignoresSafeArea(.container, edges: .top)
    }
}

extension View {
    @MainActor func windowContentSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return clipShape(shape).background {
            shape.fill(Ink.sheet).shadow(color: .black.opacity(0.04), radius: 2, y: 1)
                .overlay { shape.strokeBorder(Ink.line, lineWidth: 0.5) }
        }
    }
}

struct AlpineWindow: View {
    @Environment(\.liveUpdates) private var liveUpdates
    let client: Client
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { bounds in
            let edge = min(40, max(24, bounds.size.width * 0.032))
            HStack(spacing: 0) {
                Sidebar(client: client)
                    .frame(width: client.compactSidebar ? 78 : min(264, max(192, bounds.size.width * 0.205)))
                    .padding(.vertical, ChromeLayout.inset)
                VStack(spacing: 0) {
                    WindowHeader(client: client)
                        .padding(.leading, 15).padding(.trailing, 15)
                        .frame(height: ChromeLayout.headerHeight)
                    VStack(spacing: 0) {
                        if let issue = client.inlineIssue {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                Text(issue.text).lineLimit(2).help(issue.text)
                                Spacer(minLength: 0)
                                if case .selection = issue.source {
                                    Button(L10n.t("feedback.retry")) {
                                        client.recheckSelection(issue)
                                    }.disabled(client.busy).fixedSize()
                                }
                                if client.page != .logs {
                                    Button(L10n.t("feedback.logs")) { client.page = .logs }.fixedSize()
                                }
                                Button {
                                    client.inlineIssue = nil
                                } label: {
                                    Image(systemName: "xmark")
                                }
                                .accessibilityLabel(L10n.t("feedback.dismiss"))
                            }.font(.callout).buttonStyle(LightButtonStyle())
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Ink.tone, in: RoundedRectangle(cornerRadius: 8))
                                .padding(.horizontal, edge).padding(.top, 10)
                        }
                        detail(edge: edge)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(client.page.title)
                            .padding(.horizontal, client.page == .home ? 0 : max(0, edge - 20))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .windowContentSurface()
                    .padding([.bottom, .trailing], 8)
                }
            }
            .animation(reduced ? nil : .easeInOut(duration: 0.18), value: client.compactSidebar)
        }
        .modifier(WindowChrome(identifier: "Clashit.Main"))
        .onChange(of: client.page) { client.filter = "" }
    }
    @ViewBuilder func detail(edge: CGFloat) -> some View {
        switch client.page {
        case .home:
            if liveUpdates { Overview(client: client, edge: edge) }
        case .profiles: Profiles(client: client)
        case .nodes: Nodes(client: client)
        case .connections: Connections(client: client)
        case .usage: UsagePage(client: client)
        case .rules: RulesPage(client: client)
        case .tools: ToolsPage(client: client)
        case .logs: Logs(client: client)
        case .geo: GeoPage(client: client)
        }
    }
}

private struct NavigationControls: View {
    let client: Client

    var body: some View {
        HStack(spacing: 0) {
            Button {
                client.compactSidebar.toggle()
            } label: {
                Image(systemName: "sidebar.left").font(.system(size: 15))
                    .frame(width: 30, height: 30).contentShape(Rectangle())
            }.buttonStyle(LightButtonStyle()).foregroundStyle(Ink.sub)
                .help(L10n.t("sidebar.toggle"))
                .accessibilityLabel(L10n.t("sidebar.toggle"))
            navigationButton(back: true)
            navigationButton(back: false)
        }
    }

    private func navigationButton(back: Bool) -> some View {
        Button {
            client.navigate(back: back)
        } label: {
            Image(systemName: back ? "arrow.left" : "arrow.right")
                .font(.system(size: 14)).frame(width: 21, height: 28)
        }.buttonStyle(LightButtonStyle()).foregroundStyle(Ink.sub)
            .help(L10n.t(back ? "navigation.back" : "navigation.next"))
            .accessibilityLabel(L10n.t(back ? "navigation.back" : "navigation.next"))
            .disabled(back ? client.previousPages.isEmpty : client.nextPages.isEmpty)
    }
}

struct Sidebar: View {
    let client: Client
    var compact: Bool { client.compactSidebar }
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: compact ? 0 : 80)
                if !compact { NavigationControls(client: client) }
            }
            .frame(height: ChromeLayout.sidebarRowHeight)
            .background(DragSurface())
            ProfileSwitcher(client: client, compact: compact)
                .padding(.top, ChromeLayout.inset).padding(.bottom, 16)
            ForEach(NavigationSection.allCases, id: \.self) { section in
                group(section.title, section.pages)
            }
            Spacer(minLength: 2)
            Hairline().padding(.horizontal, 5).padding(.bottom, 7)
            Button {
                client.revealSettings { openWindow(id: SceneID.settings) }
            } label: {
                settingsLabel
                    .overlay(alignment: .topLeading) {
                        let hasKernelUpdate =
                            client.kernel.managed
                            && (client.kernel.offered != nil || client.kernel.state.pending != nil)
                        if hasKernelUpdate || client.appUpdate.available != nil || client.appUpdate.staged != nil {
                            Circle().fill(Ink.blue).frame(width: 7, height: 7)
                                .padding(.leading, compact ? 35 : 23).padding(.top, 5)
                                .allowsHitTesting(false).accessibilityLabel(L10n.t("common.updateAvailable"))
                        }
                    }
            }.buttonStyle(LightButtonStyle())
                .help(L10n.t("common.openSettings"))
                .accessibilityLabel(L10n.t("common.openSettings"))
        }
        .padding(.horizontal, 8)
    }

    private var settingsLabel: some View {
        HStack(spacing: 10) {
            Image(systemName: "gearshape").font(.system(size: 14)).frame(width: 19)
            if !compact {
                Text(L10n.t("common.settings")).font(InterfaceFont.sidebar).lineLimit(1).minimumScaleFactor(0.92)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.foregroundStyle(Ink.sub)
            .padding(.horizontal, 7).frame(maxWidth: .infinity, minHeight: 34)
    }

    private func group(_ title: String, _ pages: [Page]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !compact {
                Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.quiet).padding(
                    .leading, 11
                ).padding(.bottom, 4)
            }
            ForEach(pages) { page in
                RailItem(client: client, page: page, compact: compact)
            }
        }.padding(.bottom, 14)
    }
}

private struct ProfileSwitcher: View {
    let client: Client
    let compact: Bool

    var body: some View {
        let name =
            client.hasUnselectedProfiles && client.trialProfile == nil
            ? L10n.t("sidebar.selectProfile") : client.active.displayName
        Menu {
            if !client.profiles.isEmpty {
                Section(L10n.t("sidebar.selectProfile")) {
                    ForEach(client.profiles) { profile in
                        let current = profile.id == client.active.id
                        Button {
                            client.activate(profile)
                        } label: {
                            if current {
                                Label(profile.displayName, systemImage: "checkmark")
                            } else {
                                Text(profile.displayName)
                            }
                        }.disabled(current || client.busy || !client.canSave)
                    }
                }
                Divider()
            }
            Button(L10n.t("menubar.manageProfiles"), systemImage: Page.profiles.symbol) {
                client.page = .profiles
            }
            AddMenu(client: client)
        } label: {
            HStack(spacing: 9) {
                Image(nsImage: IconArtwork.profileMark).renderingMode(.original)
                    .interpolation(.high).accessibilityHidden(true)
                if !compact {
                    Text(name).font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Ink.sub)
            }
            .padding(.horizontal, compact ? 4 : 10).frame(maxWidth: .infinity, minHeight: 38)
        }
        .menuStyle(.button).buttonStyle(RaisedButtonStyle()).menuIndicator(.hidden)
        .accessibilityLabel(L10n.t("sidebar.selectProfile")).accessibilityValue(name)
        .help(name + "\n" + L10n.t("overview.switchOrImportHelp"))
    }
}

struct RailItem: View {
    @Environment(\.liveUpdates) private var liveUpdates
    let client: Client
    let page: Page
    let compact: Bool
    @LocalState private var hover = false
    private var selected: Bool { client.page == page }
    var body: some View {
        Button {
            client.page = page
        } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol).font(.system(size: 14)).frame(
                    width: 19
                ).foregroundStyle(selected ? Ink.active : Ink.sub)
                if !compact {
                    Text(page.title).font(InterfaceFont.sidebar.weight(selected ? .medium : .regular)).lineLimit(1)
                    Spacer(minLength: 0)
                    if page == .profiles && !client.library.pending.isEmpty {
                        Text(String(client.library.pending.count)).monospacedDigit().font(.caption)
                            .foregroundStyle(Ink.active).padding(.horizontal, 6).frame(height: 17)
                            .background(Ink.active.opacity(0.12), in: Capsule())
                            .help(L10n.t("count.pendingProfiles", client.library.pending.count))
                    } else if liveUpdates, page == .connections, client.running {
                        Text(String(client.ledger.live.count)).monospacedDigit().font(.caption)
                            .foregroundStyle(Ink.sub).padding(.horizontal, 6).frame(height: 17)
                            .background(Ink.tone, in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 34)
            .foregroundStyle(Ink.label)
            .softSelection(selected, hovered: hover, radius: 8)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(page.title)
            .accessibilityLabel(page.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .onHover { hover = $0 }
    }
}

private struct WindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct CoreStatus: View {
    @Environment(\.liveUpdates) private var liveUpdates
    let client: Client
    var body: some View {
        HStack(spacing: 6) {
            StatusDot(on: client.running)
            Text(client.state).lineLimit(1).help(client.state)
            if liveUpdates, !client.busy, let start = client.started {
                Text(start, style: .timer).monospacedDigit().fixedSize()
            }
        }.font(.system(size: 12))
            .foregroundStyle(client.proxyEnabled && !client.running ? Color.orange : Ink.sub)
    }
}

struct RoutePicker: View {
    let client: Client
    var body: some View {
        ToolbarSegments {
            ForEach(Mode.allCases, id: \.self) { mode in
                let selected = mode == client.mode
                Button {
                    client.setMode(mode)
                } label: {
                    Text(mode.title).font(InterfaceFont.toolbar.weight(selected ? .medium : .regular))
                        .foregroundStyle(selected ? Ink.label : Ink.sub)
                        .padding(.horizontal, 4).frame(minWidth: 38, minHeight: 26)
                }.buttonStyle(LightButtonStyle(selected: selected)).accessibilityAddTraits(
                    selected ? .isSelected : [])
            }
        }
        .disabled(!client.running || client.busy)
        .help(client.running ? L10n.t("header.routePicker.help") : L10n.t("header.routePicker.disabledHelp"))
    }
}

struct WindowHeader: View {
    @Bindable var client: Client
    @Environment(\.colorScheme) private var scheme
    @FocusState private var searchFocused: Bool
    var searchPrompt: String? {
        switch client.page {
        case .connections: client.running ? L10n.t("header.search.requests") : nil
        case .nodes: L10n.t("header.search.proxies")
        case .rules: L10n.t("header.search.rules")
        case .logs: L10n.t("header.search.logs")
        default: nil
        }
    }
    var body: some View {
        HStack(spacing: 11) {
            if client.compactSidebar {
                NavigationControls(client: client)
                Text(client.page.title).font(InterfaceFont.windowTitle).fixedSize()
                    .accessibilityAddTraits(.isHeader)
            }
            CoreStatus(client: client)
                .help(client.version.isEmpty ? client.state : "Mihomo " + client.version + " · " + client.state)
            Spacer(minLength: 0)
            if let prompt = searchPrompt {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.callout).accessibilityHidden(true)
                    TextField(prompt, text: $client.search).textFieldStyle(.plain).font(.callout)
                        .focused($searchFocused).onExitCommand {
                            if client.search.isEmpty { searchFocused = false } else { client.search = "" }
                        }
                    if !client.search.isEmpty {
                        Button {
                            client.search = ""
                            searchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }.buttonStyle(.plain).accessibilityLabel(L10n.t("header.search.clear"))
                    }
                }.padding(.horizontal, 10).frame(minWidth: 130, idealWidth: 190, maxWidth: 222)
                    .frame(height: 30).foregroundStyle(Ink.sub).background(
                        Ink.sheet.opacity(0.78), in: RoundedRectangle(cornerRadius: 8)
                    ).overlay {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(
                            searchFocused ? Ink.active : Ink.line, lineWidth: searchFocused ? 1.5 : 0.5
                        )
                        .allowsHitTesting(false)
                    }.contentShape(Rectangle()).onTapGesture { searchFocused = true }
            }
            if client.running { RoutePicker(client: client).fixedSize() }
            Button {
                client.appearance = scheme == .dark ? .light : .dark
            } label: {
                Image(systemName: scheme == .dark ? "sun.max" : "moon").font(.system(size: 15))
                    .frame(width: 32, height: 32).foregroundStyle(Ink.sub).contentShape(Circle())
            }.buttonStyle(LightButtonStyle())
                .help(L10n.t("header.appearance.toggleHelp"))
                .accessibilityLabel(L10n.t("header.appearance.toggleHelp"))
                .contextMenu {
                    ForEach(Appearance.allCases, id: \.self) { item in
                        Button(item.title) { client.appearance = item }
                    }
                }
            KernelButton(client: client)
        }.background(DragSurface())
    }
}

struct KernelButton: View {
    let client: Client
    var compact = false
    var body: some View {
        Group {
            if client.busy {
                ProgressView().controlSize(.small).frame(width: compact ? 32 : 70, height: 30)
                    .help(client.state)
            } else if !client.running {
                Button(action: client.toggle) {
                    HStack(spacing: 5) {
                        Image(systemName: "power").fontWeight(.semibold)
                        if !compact { Text(L10n.t("command.start")) }
                    }
                }.buttonStyle(PrimaryActionStyle())
            } else {
                Button(action: client.toggle) {
                    HStack(spacing: 5) {
                        Image(systemName: "power").fontWeight(.medium)
                        if !compact { Text(L10n.t("command.stop")) }
                    }.padding(.horizontal, compact ? 0 : 12).frame(minWidth: 30, minHeight: 30)
                }.buttonStyle(RaisedButtonStyle())
            }
        }.fixedSize().disabled(client.busy || !client.canSave)
            .help(client.running ? L10n.t("command.stopCore") : L10n.t("command.startCore"))
            .accessibilityLabel(
                client.busy
                    ? client.state : client.running ? L10n.t("command.stopCore") : L10n.t("command.startCore"))
    }
}

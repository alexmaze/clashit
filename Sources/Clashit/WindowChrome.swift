import AppKit
import ClashCore
import ClashL10n
import SwiftUI

enum ChromeLayout {
    static let inset: CGFloat = 7
    static let headerHeight: CGFloat = 50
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
                Ink.rail.opacity(opaque ? 1 : 0.84)
            }
            .background(WindowTitlebar(identifier: identifier).allowsHitTesting(false))
            .foregroundStyle(Ink.label).tint(Ink.active)
            .ignoresSafeArea(.container, edges: .top)
    }
}

extension View {
    @MainActor func windowContentSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        return clipShape(shape).background {
            shape.fill(Ink.sheet).shadow(color: .black.opacity(0.12), radius: 5, y: 2)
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
                    .frame(width: client.compactSidebar ? 78 : min(226, max(181, bounds.size.width * 0.201)))
                    .padding(.vertical, ChromeLayout.inset)
                VStack(spacing: 0) {
                    WindowHeader(client: client)
                        .padding(.horizontal, edge - 6)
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

struct Sidebar: View {
    let client: Client
    var compact: Bool { client.compactSidebar }
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    client.compactSidebar.toggle()
                } label: {
                    Image(systemName: "sidebar.left").font(.system(size: 15))
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }.buttonStyle(LightButtonStyle()).foregroundStyle(Ink.sub)
                    .help(L10n.t("sidebar.toggleShortcutHelp"))
                    .accessibilityLabel(L10n.t("sidebar.toggle"))
                if compact { Spacer() }
            }
            .frame(height: ChromeLayout.sidebarRowHeight)
            .padding(.top, compact ? ChromeLayout.sidebarRowHeight : 0)
            .background(DragSurface())
            if !compact {
                HStack(spacing: 8) {
                    Image(nsImage: StatusMark.active).resizable().renderingMode(.template).foregroundStyle(
                        Ink.active
                    ).frame(
                        width: 19, height: 19
                    )
                    .accessibilityHidden(true)
                    PeakMark().frame(width: 67, height: 16)
                    Spacer()
                }.padding(.leading, 10).padding(.top, 15).padding(.bottom, 28)
            }
            group(L10n.t("sidebar.group.monitor"), [.home, .connections, .usage])
            group(L10n.t("sidebar.group.manage"), [.nodes, .rules, .profiles])
            group(L10n.t("sidebar.group.tools"), [.tools, .logs, .geo])
            Spacer(minLength: 2)
            HStack(spacing: 6) {
                if !compact {
                    Button {
                        client.page = .profiles
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "square.stack.3d.up").font(.system(size: 16))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(client.active.displayName).font(InterfaceFont.body).lineLimit(1)
                                Text(
                                    client.operation
                                        ?? (client.version.isEmpty
                                            ? "Mihomo · " + client.state : "Mihomo " + client.version)
                                ).font(.caption).foregroundStyle(Ink.quiet).lineLimit(1)
                            }
                        }
                    }.buttonStyle(.plain).help(client.active.displayName)
                    Spacer(minLength: 2)
                }
                Button {
                    client.revealSettings { openWindow(id: SceneID.settings) }
                } label: {
                    Image(systemName: "gearshape").font(.system(size: 16)).frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LightButtonStyle()).foregroundStyle(Ink.sub)
                .help(L10n.t("common.settingsShortcutHelp"))
                .accessibilityLabel(L10n.t("common.openSettings"))
                .overlay(alignment: .topTrailing) {
                    let hasKernelUpdate =
                        client.kernel.managed
                        && (client.kernel.offered != nil || client.kernel.state.pending != nil)
                    if hasKernelUpdate || client.appUpdate.available != nil || client.appUpdate.staged != nil {
                        Circle().fill(Ink.blue).frame(width: 7, height: 7).allowsHitTesting(false)
                            .accessibilityLabel(L10n.t("common.updateAvailable"))
                    }
                }
            }.padding(.horizontal, 6).padding(.vertical, 15)
        }
        .padding(.horizontal, 10)
    }
    func group(_ title: String, _ pages: [Page]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !compact {
                Text(title).font(.system(size: 11)).foregroundStyle(Ink.quiet).padding(
                    .leading, 11
                ).padding(.bottom, 4)
            }
            ForEach(pages) { page in
                RailItem(client: client, page: page, compact: compact)
            }
        }.padding(.bottom, 18)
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
                Image(systemName: page.symbol).font(.system(size: 15)).frame(
                    width: 19
                ).foregroundStyle(selected ? Ink.active : Ink.sub)
                if !compact {
                    Text(page.title).font(InterfaceFont.body).lineLimit(
                        1)
                    Spacer(minLength: 0)
                    if liveUpdates, page == .connections, client.running {
                        Text(String(client.ledger.live.count)).monospacedDigit().font(.caption).foregroundStyle(
                            Ink.quiet)
                    }
                }
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 35)
            .foregroundStyle(selected ? Ink.label : Ink.sub)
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
            if liveUpdates, let start = client.started {
                Text(start, style: .timer).monospacedDigit().fixedSize()
            }
        }.font(.system(size: 12))
            .foregroundStyle(client.proxyEnabled && !client.running ? Color.orange : Ink.sub)
    }
}

struct RoutePicker: View {
    let client: Client
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Mode.allCases, id: \.self) { mode in
                let selected = mode == client.mode
                Button {
                    client.setMode(mode)
                } label: {
                    Text(mode.title).font(InterfaceFont.toolbar)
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
            Text(client.page.title).font(InterfaceFont.windowTitle).fixedSize()
            Spacer()
            if let prompt = searchPrompt {
                HStack(spacing: 6) {
                    Button {
                        searchFocused = true
                    } label: {
                        Image(systemName: "magnifyingglass").font(.callout)
                    }.buttonStyle(.plain)
                        .help(L10n.t("header.search.shortcutHelp"))
                        .keyboardShortcut("f")
                        .accessibilityLabel(L10n.t("header.search.focus"))
                    TextField(prompt, text: $client.search).textFieldStyle(.plain).font(.callout)
                        .focused($searchFocused).onExitCommand {
                            if client.search.isEmpty { searchFocused = false } else { client.search = "" }
                        }
                    if !client.search.isEmpty {
                        Button {
                            client.search = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }.buttonStyle(.plain).accessibilityLabel(L10n.t("header.search.clear"))
                    }
                }.padding(.horizontal, 10).frame(width: 176, height: 30).foregroundStyle(Ink.sub).background(
                    Ink.tone, in: RoundedRectangle(cornerRadius: 6)
                ).overlay {
                    if searchFocused { RoundedRectangle(cornerRadius: 6).strokeBorder(Ink.active, lineWidth: 1.5) }
                }
            }
            if client.page == .home { CoreStatus(client: client) }
            RoutePicker(client: client)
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
    var body: some View {
        Button(action: client.toggle) {
            Group {
                if client.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "power").font(.system(size: 15))
                }
            }.frame(width: 32, height: 32).foregroundStyle(client.running ? Ink.blue : Ink.sub).contentShape(
                Circle())
        }.buttonStyle(LightButtonStyle()).disabled(client.busy || !client.canSave)
            .help(client.running ? L10n.t("command.stopCoreShortcutHelp") : L10n.t("command.startCoreShortcutHelp"))
            .accessibilityLabel(client.running ? L10n.t("command.stopCore") : L10n.t("command.startCore"))
    }
}

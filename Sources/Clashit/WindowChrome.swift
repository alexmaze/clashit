import AppKit
import ClashCore
import SwiftUI

enum ChromeLayout {
    static let inset: CGFloat = 7
    static let toolbarHeight: CGFloat = 52
    static let headerHeight: CGFloat = 58
    static let sidebarRowHeight = toolbarHeight - 2 * inset
}

/// The full-size content view draws the toolbar. Let AppKit position and
/// hit-test its own traffic lights, including during full-screen transitions.
private struct MainTitlebar: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.toolbarStyle = .unified
            if window.toolbar == nil {
                window.toolbar = NSToolbar(identifier: "Clashit.Main")
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

/// The native window keeps its traffic lights. Only the open space between controls is draggable.
struct DragSurface: NSViewRepresentable {
    final class Grip: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ nsView: Grip, context: Context) {}
}

struct AlpineWindow: View {
    let client: Client
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceMotion) var reduced

    var body: some View {
        GeometryReader { bounds in
            let edge = min(40, max(24, bounds.size.width * 0.033))
            let height = min(398, max(214, bounds.size.height * 0.36))
            HStack(spacing: 0) {
                Sidebar(client: client)
                    .frame(width: client.compactSidebar ? 78 : min(226, max(181, bounds.size.width * 0.203)))
                    .padding([.leading, .vertical], ChromeLayout.inset)
                ZStack(alignment: .top) {
                    if client.page == .home {
                        ZStack {
                            LandscapeView(scene: client.landscape, night: scheme == .dark)
                                .equatable().id(client.landscape).transition(.opacity)
                        }.frame(height: height)
                            .animation(reduced ? nil : .easeInOut(duration: 0.45), value: client.landscape)
                    }
                    VStack(spacing: 0) {
                        WindowHeader(client: client)
                            .padding(.horizontal, edge)
                            .frame(height: ChromeLayout.toolbarHeight)
                            .frame(height: ChromeLayout.headerHeight, alignment: .top)
                        if client.page != .home {
                            Rectangle().fill(Ink.line).frame(height: 1).padding(.horizontal, edge)
                        }
                        detail(edge: edge, height: height)
                            .padding(.horizontal, client.page == .home ? 0 : max(0, edge - 20))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
            .background(Ink.sheet)
            .animation(reduced ? nil : .easeInOut(duration: 0.2), value: client.compactSidebar)
        }
        .background(MainTitlebar().allowsHitTesting(false))
        .foregroundStyle(Ink.label).tint(Ink.blue)
        .onChange(of: client.page) { client.filter = "" }
        .ignoresSafeArea(.container, edges: .top)
    }
    @ViewBuilder func detail(edge: CGFloat, height: CGFloat) -> some View {
        switch client.page {
        case .home: Overview(client: client, edge: edge, sceneHeight: height)
        case .profiles: Profiles(client: client)
        case .nodes: Nodes(client: client)
        case .connections: Connections(client: client)
        case .usage: UsagePage(client: client)
        case .rules: RulesPage(client: client)
        case .tools: ToolsPage(client: client)
        case .logs: Logs(client: client)
        }
    }
}

struct Sidebar: View {
    let client: Client
    var compact: Bool { client.compactSidebar }
    @Environment(\.colorScheme) var scheme
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    client.compactSidebar.toggle()
                } label: {
                    Image(systemName: "sidebar.left").font(.system(size: 15, weight: .medium))
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Ink.sub).help("切换边栏 ⌃⌘S").accessibilityLabel("切换边栏")
                if compact { Spacer() }
            }
            .frame(height: ChromeLayout.sidebarRowHeight)
            .padding(.top, compact ? ChromeLayout.sidebarRowHeight : 0)
            .background(DragSurface())
            if !compact {
                HStack(spacing: 8) {
                    Image(nsImage: ClashitIcon.image).resizable().interpolation(.high).frame(width: 41, height: 41)
                        .accessibilityHidden(true)
                    PeakMark().frame(width: 87, height: 21)
                    Spacer()
                }.padding(.leading, 4).padding(.top, 16).padding(.bottom, 20)
            }
            group("监控", [.home, .connections, .usage])
            group("管理", [.nodes, .rules, .profiles])
            group("工具", [.tools, .logs])
            Spacer(minLength: 2)
            Divider().padding(.horizontal, 4)
            HStack(spacing: 6) {
                if !compact {
                    Button {
                        client.page = .profiles
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "square.stack.3d.up").font(.system(size: 16))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(client.active.name).fontWeight(.medium).lineLimit(1)
                                Text(
                                    client.version.isEmpty ? "Mihomo · " + client.state : "Mihomo " + client.version
                                ).font(.caption).foregroundStyle(Ink.quiet).lineLimit(1)
                            }
                        }
                    }.buttonStyle(.plain).help(client.active.name)
                    Spacer(minLength: 2)
                }
                SettingsLink { Image(systemName: "gearshape").font(.system(size: 16)).frame(width: 26, height: 28) }
                    .buttonStyle(.plain).foregroundStyle(Ink.sub).help("设置 ⌘,").accessibilityLabel("打开设置")
                    .overlay(alignment: .topTrailing) {
                        let hasKernelUpdate =
                            client.kernel.managed && (client.kernel.offered != nil || client.kernel.state.pending != nil)
                        if hasKernelUpdate || client.appUpdate.available != nil || client.appUpdate.staged != nil {
                            Circle().fill(Ink.blue).frame(width: 7, height: 7).allowsHitTesting(false)
                                .accessibilityLabel("有可用更新")
                        }
                    }
            }.padding(.horizontal, 6).padding(.vertical, 15)
        }
        .padding(.horizontal, 10)
        .background {
            let panel = RoundedRectangle(cornerRadius: 18, style: .continuous)
            panel.fill(Theme.shared.accent.sidebar)
                .overlay { panel.strokeBorder(.white.opacity(scheme == .dark ? 0.12 : 0.75), lineWidth: 0.8) }
                .shadow(color: Color.black.opacity(0.065), radius: 5, y: 2)
        }
    }
    func group(_ title: String, _ pages: [Page]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !compact {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.quiet).padding(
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
                Image(systemName: page.symbol).font(.system(size: 15, weight: selected ? .medium : .regular)).frame(
                    width: 19)
                if !compact {
                    Text(page.rawValue).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(
                        1)
                    Spacer(minLength: 0)
                    if page == .connections, client.running {
                        Text(String(client.ledger.live.count)).monospacedDigit().font(.caption).foregroundStyle(
                            Ink.quiet)
                    }
                }
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 35)
            .foregroundStyle(selected ? Ink.active : Ink.sub)
            .background(
                selected ? Ink.selected : (hover ? Ink.tone : Color.clear), in: RoundedRectangle(cornerRadius: 10)
            )
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(page.rawValue)
            .accessibilityLabel(page.rawValue)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .onHover { hover = $0 }
    }
}

struct GlassSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(.ultraThinMaterial, in: Capsule())
            .background(Ink.sheet.opacity(0.72), in: Capsule())
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(scheme == .dark ? 0.17 : 0.85), lineWidth: 0.75))
            .shadow(color: Color.black.opacity(0.09), radius: 2, y: 1)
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
                    Text(mode.title).font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Ink.active : Ink.sub)
                        .frame(width: 51, height: 25)
                        .background(selected ? Ink.selected.opacity(0.7) : .clear, in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(3).modifier(GlassSurface())
            .disabled(!client.running || client.busy)
            .help(client.running ? "切换出站模式" : "启动内核后可切换出站模式")
    }
}

struct WindowHeader: View {
    @Bindable var client: Client
    @Environment(\.colorScheme) private var scheme
    @FocusState private var searchFocused: Bool
    var searchPrompt: String? {
        switch client.page {
        case .connections: client.running ? "搜索请求" : nil
        case .nodes: "搜索节点"
        case .rules: "搜索规则"
        case .logs: "搜索事件"
        default: nil
        }
    }
    var body: some View {
        HStack(spacing: 11) {
            Text(client.page.rawValue).font(.system(size: 15, weight: .semibold)).fixedSize()
            Spacer()
            if let prompt = searchPrompt {
                HStack(spacing: 6) {
                    Button {
                        searchFocused = true
                    } label: {
                        Image(systemName: "magnifyingglass").font(.callout)
                    }.buttonStyle(.plain).help("搜索 ⌘F").keyboardShortcut("f").accessibilityLabel("聚焦搜索")
                    TextField(prompt, text: $client.search).textFieldStyle(.plain).font(.callout)
                        .focused($searchFocused).onExitCommand {
                            if client.search.isEmpty { searchFocused = false } else { client.search = "" }
                        }
                    if !client.search.isEmpty {
                        Button {
                            client.search = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                    }
                }.padding(.horizontal, 10).frame(width: 163, height: 30).foregroundStyle(Ink.sub).background(
                    Ink.tone, in: Capsule())
            }
            RoutePicker(client: client)
            Button {
                client.appearance = scheme == .dark ? .light : .dark
            } label: {
                Image(systemName: scheme == .dark ? "sun.max" : "moon").font(.system(size: 15))
                    .frame(width: 32, height: 32).foregroundStyle(Ink.sub).contentShape(Circle())
            }.buttonStyle(.plain).modifier(GlassSurface()).help("切换明暗外观").accessibilityLabel("切换明暗外观")
                .contextMenu {
                    ForEach(Appearance.allCases, id: \.self) { item in
                        Button(item.rawValue) { client.appearance = item }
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
                    Image(systemName: "power").font(.system(size: 15, weight: .semibold))
                }
            }.frame(width: 32, height: 32).foregroundStyle(client.running ? Ink.blue : Ink.sub).contentShape(
                Circle())
        }.buttonStyle(.plain).modifier(GlassSurface()).disabled(client.busy || !client.canSave)
            .help(client.running ? "停止内核 ⌘R" : "启动内核 ⌘R")
            .accessibilityLabel(client.running ? "停止内核" : "启动内核")
    }
}

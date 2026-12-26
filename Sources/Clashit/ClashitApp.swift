import ClashCore
import SwiftUI

@MainActor enum ClashitIcon {
    static let image: NSImage = {
        if let url = Bundle.main.url(forResource: "Clashit", withExtension: "icns"),
            let icon = NSImage(contentsOf: url)
        {
            return icon
        }
        return NSApp.applicationIconImage
    }()
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let client = Client()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.applicationIconImage = ClashitIcon.image
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        do {
            try client.stop()
            return .terminateNow
        } catch {
            let alert = NSAlert()
            alert.messageText = "未能恢复系统代理"
            alert.informativeText = error.localizedDescription + " 退出后可能需要手动恢复网络设置。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "仍然退出")
            if alert.runModal() == .alertSecondButtonReturn {
                client.forceStop()
                return .terminateNow
            }
            return .terminateCancel
        }
    }
}

@main
enum ClashitEntry {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.dropFirst().first == "--tun-service" {
            if args.count == 3, ["verify", "verify-proxy"].contains(args[2]) {
                guard isatty(STDIN_FILENO) == 1 else {
                    print("网络验收需要在交互式终端中运行。")
                    exit(64)
                }
                Task { @MainActor in
                    do {
                        try await TunnelVerification.perform(withProxy: args[2] == "verify-proxy")
                        exit(0)
                    } catch {
                        print(error.localizedDescription)
                        exit(1)
                    }
                }
                RunLoop.main.run()
                return
            }
            exit(TunnelRegistration.command(args))
        }
        ClashitApp.main()
    }
}

struct ClashitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var client: Client { delegate.client }

    var body: some Scene {
        Window("Clashit", id: "main") {
            MainView(client: client).preferredColorScheme(client.appearance.scheme)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1030, height: 705)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入配置文件…") { client.chooseFile() }
                    .keyboardShortcut("o").disabled(client.busy)
            }
            CommandGroup(after: .sidebar) {
                Button("切换边栏") { client.compactSidebar.toggle() }.keyboardShortcut(
                    "s", modifiers: [.control, .command])
            }
            CommandMenu("Clashit 操作") {
                Button(client.running ? "停止内核" : "启动内核") { client.toggle() }.keyboardShortcut("r").disabled(
                    client.busy || !client.canSave)
                Button("快速操作…") { client.palette = true }.keyboardShortcut("k")
                Divider()
                ForEach(Array(Page.allCases.enumerated()), id: \.offset) { index, page in
                    Button(page.rawValue) { client.page = page }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                }
            }
        }

        MenuBarExtra {
            MenuContent(client: client).preferredColorScheme(client.appearance.scheme)
        } label: {
            if client.showRate {
                Text(
                    "↓ " + rate(client.network.selected.points.last?.down ?? 0) + "  ↑ "
                        + rate(client.network.selected.points.last?.up ?? 0))
            } else {
                Image(nsImage: client.running ? StatusMark.active : StatusMark.idle)
                    .renderingMode(.template)
                    .accessibilityLabel("Clashit · " + client.state)
            }
        }

        .menuBarExtraStyle(.window)

        Settings { Preferences(client: client).preferredColorScheme(client.appearance.scheme) }
    }
}

struct Preferences: View {
    @Bindable var client: Client
    var body: some View {
        Form {
            Section("外观") {
                ThemePicker()
                Picker("窗口主题", selection: $client.appearance) {
                    ForEach(Appearance.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                }.pickerStyle(.segmented)
            }
            Section("菜单栏") {
                Toggle("显示实时上下行速率", isOn: $client.showRate)
                Text("跟随概览中选择的数据源。").font(.callout).foregroundStyle(.secondary)
            }
            TunnelSettings(client: client)
            Section("本机内核") {
                HStack {
                    TextField("可执行文件", text: $client.path)
                    Button("选择…") {
                        let panel = NSOpenPanel()
                        if panel.runModal() == .OK, let url = panel.url { client.path = url.path }
                    }
                }
                TextField("混合端口", value: $client.port, format: .number.grouping(.never))
                HStack {
                    Button("使用默认值") {
                        client.path = Engine.defaultPath
                        client.port = 7890
                    }
                    Button("选择空闲端口") {
                        do { client.port = try Engine.freePort() } catch { client.report(error) }
                    }
                }
            }.disabled(client.running || client.busy)
            Section {
                Text("只监听 127.0.0.1。停止内核后可以修改路径和端口。开启系统代理会更改当前网络的 HTTP、HTTPS 和 SOCKS 设置，停止或退出时会尝试恢复。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).tint(Ink.blue).frame(width: 520, height: 640)
    }
}

struct MainView: View {
    @Bindable var client: Client
    @LocalState private var targeted = false

    var body: some View {
        AlpineWindow(client: client)
            .frame(minWidth: 900, minHeight: 622)
            .dropDestination(for: URL.self) { urls, _ in
                guard urls.count == 1, let url = urls.first, url.isFileURL, !client.busy else { return false }
                client.importFile(url)
                return true
            } isTargeted: {
                targeted = $0
            }
            .overlay {
                if targeted {
                    Label("松开以导入 YAML 配置", systemImage: "arrow.down.doc")
                        .font(.title2).padding(30).background(
                            .regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .overlay(alignment: .bottom) {
                if let notice = client.notice {
                    Label(notice, systemImage: "checkmark.circle.fill").padding(.horizontal, 16).padding(
                        .vertical, 10
                    )
                    .background(.regularMaterial, in: Capsule()).shadow(radius: 6, y: 3).padding(20)
                    .transition(.move(edge: .bottom).combined(with: .opacity)).allowsHitTesting(false)
                }
            }.animation(.easeOut(duration: 0.2), value: client.notice)
            .sheet(isPresented: $client.palette) { CommandsPanel(client: client) }
            .sheet(isPresented: $client.showSubscription) { Subscription(client: client) }
            .sheet(item: $client.review) { profile in ProfileReview(client: client, profile: profile) }
            .sheet(item: $client.composer) { profile in Editor(client: client, profile: profile) }
            .sheet(
                isPresented: Binding(get: { client.ruleTarget != nil }, set: { if !$0 { client.ruleTarget = nil } })
            ) {
                RuleEditor(client: client, initial: client.ruleTarget ?? "")
            }
            .alert(
                "Clashit",
                isPresented: Binding(
                    get: { client.message != nil && client.ruleTarget == nil && client.composer == nil },
                    set: { if !$0 { client.message = nil } })
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(client.message ?? "")
            }
    }
}

struct CommandsPanel: View {
    let client: Client
    @LocalState private var input = ""
    @LocalState private var index = 0
    @FocusState private var focused: Bool
    struct Command: Identifiable {
        var id: String { title }
        let title: String
        let symbol: String
        let action: () -> Void
        init(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
            self.title = title
            self.symbol = symbol
            self.action = action
        }
    }
    var commands: [Command] {
        var actions = Page.allCases.map { page in Command(page.rawValue, page.symbol) { client.page = page } }
        actions += [
            Command(client.running ? "停止内核" : "启动内核", "power", client.toggle),
            Command("添加订阅", "link") { client.showSubscription = true },
            Command("复制终端代理命令", "terminal") {
                client.copy(
                    "export http_proxy=http://127.0.0.1:\(client.port) https_proxy=http://127.0.0.1:\(client.port) all_proxy=socks5h://127.0.0.1:\(client.port)"
                )
            },
        ]
        if client.running {
            actions += Mode.allCases.map { mode in
                Command("切换至" + mode.title + "模式", "arrow.triangle.branch") { client.setMode(mode) }
            }
            for group in client.groups where group.type == "Selector" {
                actions += (group.all ?? []).map { name in
                    Command("\(group.name)  →  \(name)", "point.3.connected.trianglepath.dotted") {
                        client.select(group.name, name)
                    }
                }
            }
        }
        return Array(
            actions.lazy.filter { input.isEmpty || $0.title.localizedCaseInsensitiveContains(input) }.prefix(8))
    }
    func execute(_ item: Command) {
        client.palette = false
        Task {
            try? await Task.sleep(for: .milliseconds(180))
            item.action()
        }
    }
    var body: some View {
        let items = commands
        VStack(spacing: 4) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("搜索页面、操作和节点…", text: $input).textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { if items.indices.contains(index) { execute(items[index]) } }
                    .onKeyPress(.downArrow) {
                        index = min(max(items.count - 1, 0), index + 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        index = max(0, index - 1)
                        return .handled
                    }
            }.font(.title3).padding(12)
            Divider()
            if items.isEmpty { Text("没有匹配的操作").foregroundStyle(.secondary).padding() }
            ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                Button {
                    execute(item)
                } label: {
                    HStack {
                        Image(systemName: item.symbol).frame(width: 24)
                        Text(item.title)
                        Spacer()
                        if index == offset { Image(systemName: "return") }
                    }.padding(9).background(
                        index == offset ? Color.accentColor.opacity(0.2) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(10).frame(width: 490)
            .onAppear { focused = true }
            .onChange(of: input) { index = 0 }
            .onExitCommand { client.palette = false }
    }
}

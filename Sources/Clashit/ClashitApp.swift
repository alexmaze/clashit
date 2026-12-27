import ClashCore
import ServiceManagement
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
    let client = Client(backgroundUpdates: true)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.applicationIconImage = ClashitIcon.image
        client.applySystemAppearance()
        client.applyDockVisibility()
        client.performAutoStartIfConfigured()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        client.kernelTask?.cancel()
        client.appUpdate.cancel()
        if client.installingAppUpdate {
            return .terminateNow
        }
        if client.tunnel.active {
            let client = self.client
            var finished = false
            let replyOnce: @MainActor () -> Void = {
                guard !finished else { return }
                finished = true
                sender.reply(toApplicationShouldTerminate: true)
            }
            let timeout = Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                client.forceStop()
                replyOnce()
            }
            Task { @MainActor in
                do { try await client.stopAsync() } catch { client.forceStop() }
                timeout.cancel()
                replyOnce()
            }
            return .terminateLater
        }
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

struct ClashitCommands: Commands {
    let client: Client
    @Environment(\.openWindow) private var openWindow

    private func revealMain() {
        client.ensureRegularActivationPolicy()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("导入配置文件…") {
                revealMain()
                client.chooseFile()
            }
            .keyboardShortcut("o").disabled(client.busy)
        }
        CommandGroup(after: .sidebar) {
            Button("切换边栏") {
                revealMain()
                client.compactSidebar.toggle()
            }.keyboardShortcut("s", modifiers: [.control, .command])
        }
        CommandMenu("Clashit 操作") {
            Button(client.running ? "停止内核" : "启动内核") { client.toggle() }.keyboardShortcut("r").disabled(
                client.busy || !client.canSave)
            Button("快速操作…") {
                revealMain()
                client.palette = true
            }.keyboardShortcut("k")
            Divider()
            ForEach(Array(Page.allCases.enumerated()), id: \.offset) { index, page in
                Button(page.rawValue) {
                    client.page = page
                    revealMain()
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
            }
        }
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
        .commands { ClashitCommands(client: client) }

        MenuBarExtra {
            MenuContent(client: client).preferredColorScheme(client.appearance.scheme)
        } label: {
            if client.showRate {
                let down = rate(client.network.selected.points.last?.down ?? 0)
                let up = rate(client.network.selected.points.last?.up ?? 0)
                Text("↓ \(down)  ↑ \(up)")
                    .monospacedDigit()
                    .accessibilityLabel("Clashit · \(client.state) · 下载 \(down) · 上传 \(up)")
            } else {
                Image(nsImage: client.running ? StatusMark.active : StatusMark.idle)
                    .renderingMode(.template)
                    .accessibilityLabel("Clashit · " + client.state)
            }
        }

        .menuBarExtraStyle(.window)

        Settings {
            Preferences(client: client)
                .preferredColorScheme(client.appearance.scheme)
                .onAppear { client.settingsVisible = true }
                .onDisappear {
                    client.settingsVisible = false
                    client.kernelChoice = false
                    client.appUpdate.confirmInstall = false
                }
        }
    }
}

struct Preferences: View {
    @Bindable var client: Client
    @Environment(\.scenePhase) private var phase
    var body: some View {
        @Bindable var appUpdate = client.appUpdate
        Form {
            Section("外观") {
                ThemePicker()
                Picker("窗口主题", selection: $client.appearance) {
                    ForEach(Appearance.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                }.pickerStyle(.segmented)
            }
            Section("启动与常驻") {
                HStack {
                    Toggle(
                        "开机时自动启动 Clashit",
                        isOn: Binding(
                            get: { client.loginItem.enabled },
                            set: { client.loginItem.setEnabled($0) }
                        )
                    )
                    Spacer()
                    Text(client.loginItem.summary).foregroundStyle(.secondary)
                    if client.loginItem.requiresApproval {
                        Button("前往授权") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let err = client.loginItem.error {
                    Text(err).font(.callout).foregroundStyle(.orange)
                }
                Toggle("启动时自动拉起内核并恢复接管", isOn: $client.autoStartOnLaunch)
                Text("将自动恢复上次方式（\(client.lastTakeover.title)）。若上次异常退出留下未恢复代理或待审查配置，将自动跳过以保证安全。")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("关闭主窗口时隐藏 Dock 图标", isOn: $client.hideDockWhenClosed)
                Text("仅保留顶部菜单栏图标，打开主窗口或设置时自动恢复。").font(.callout).foregroundStyle(.secondary)
            }
            Section("菜单栏") {
                Toggle("显示实时上下行速率", isOn: $client.showRate)
                Text("跟随概览中选择的数据源。").font(.callout).foregroundStyle(.secondary)
            }
            Section("系统代理") {
                TextField(
                    "绕过列表",
                    text: $client.proxyBypass,
                    prompt: Text("127.0.0.1, localhost, *.local, 192.168.0.0/16")
                ).disabled(client.proxyEnabled || client.busy)
                HStack {
                    Button("填入推荐绕过项") {
                        client.proxyBypass = SystemProxy.defaultBypassList.joined(separator: ", ")
                    }
                    Button("沿用系统默认") {
                        client.proxyBypass = ""
                    }
                }.disabled(client.proxyEnabled || client.busy)
                Text("多个域名或网段用逗号分隔。留空时沿用 macOS 原有代理例外；关闭系统代理时自动还原。").font(.callout).foregroundStyle(.secondary)
            }
            TunnelSettings(client: client)
            KernelSettingsView(client: client)
            Section("关于与更新") {
                LabeledContent("当前版本") {
                    Text("Clashit \(appUpdate.currentVersionString) (Build \(appUpdate.buildNumber)) · \(AppUpdater.arch)")
                        .textSelection(.enabled)
                }
                Toggle("每 24 小时检查应用正式版更新", isOn: $appUpdate.autoCheck)
                if let progress = appUpdate.progress {
                    HStack {
                        Text(progress >= 1 ? "正在校验与解压…" : "下载中 \(Int(progress * 100))%")
                        ProgressView(value: progress)
                        Button("取消") { appUpdate.cancel() }
                    }
                } else if let staged = appUpdate.staged {
                    HStack {
                        Text("已就绪 · Clashit \(staged.release.version.description)").foregroundStyle(Ink.green)
                        Spacer()
                        Button("立即重启并更新") { appUpdate.confirmInstall = true }
                            .buttonStyle(.borderedProminent).disabled(client.busy)
                        Button("取消") { appUpdate.discardStaged() }.disabled(client.busy)
                    }
                } else {
                    HStack {
                        if let release = appUpdate.available {
                            Text("新版本 \(release.version.description)").foregroundStyle(Ink.blue)
                            if release.asset != nil {
                                Button("一键下载并更新") { client.downloadAppUpdate() }
                                    .buttonStyle(.borderedProminent).disabled(client.busy)
                            }
                            Button("发布页") { NSWorkspace.shared.open(release.pageURL) }
                        } else if let last = appUpdate.lastCheckedAt {
                            Text("上次检查 \(last.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(appUpdate.checking ? "正在检查…" : "检查更新") {
                            appUpdate.check(force: true)
                        }.disabled(appUpdate.working || client.busy)
                    }
                }
                if let note = appUpdate.notice {
                    Text(note).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let release = appUpdate.available, !release.notes.isEmpty {
                    Text(release.notes).font(.caption).foregroundStyle(.secondary).lineLimit(5)
                        .textSelection(.enabled)
                }
            }
            .confirmationDialog(
                "立即安装 Clashit \(appUpdate.staged?.release.version.description ?? "") 并重启？",
                isPresented: $appUpdate.confirmInstall,
                titleVisibility: .visible
            ) {
                Button("停止内核并更新重启") { client.installStagedAppUpdate() }
                Button("稍后再说", role: .cancel) {}
            } message: {
                Text(
                    appUpdate.isAdHocSigned
                        ? "更新过程将停止当前内核、恢复系统代理并释放 TUN 路由。由于当前为临时签名构建，重启后 macOS 可能会再次提示钥匙串访问或 TUN 后台服务授权。"
                        : "更新过程将停止当前内核、恢复系统代理并释放 TUN 路由，随后自动替换为新版本并重启。"
                )
            }
            Section {
                Text("只监听 127.0.0.1。停止内核后可以修改路径和端口。开启系统代理会更改当前网络的 HTTP、HTTPS 和 SOCKS 设置，停止或退出时会尝试恢复。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).tint(Ink.blue)
        .frame(minWidth: 520, idealWidth: 520, minHeight: 620, idealHeight: 700)
        .onAppear { client.loginItem.refresh() }
        .onChange(of: phase) { client.loginItem.refresh() }
    }
}

struct MainView: View {
    @Bindable var client: Client
    @LocalState private var targeted = false

    var body: some View {
        AlpineWindow(client: client)
            .frame(minWidth: 900, minHeight: 622)
            .onAppear { client.mainWindowVisible = true }
            .onDisappear { client.mainWindowVisible = false }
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
                    get: {
                        client.message != nil && client.ruleTarget == nil && client.composer == nil
                            && client.review == nil && !client.showSubscription && !client.palette
                    },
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

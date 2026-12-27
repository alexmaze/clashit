import ClashCore
import ClashL10n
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
            alert.messageText = L10n.t("alert.quitProxyRestore.title")
            alert.informativeText = L10n.t("alert.quitProxyRestore.message", error.localizedDescription)
            alert.addButton(withTitle: L10n.t("common.cancel"))
            alert.addButton(withTitle: L10n.t("alert.quitProxyRestore.quitAnyway"))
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
                    print(L10n.t("tun.cli.interactiveRequired"))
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

enum SceneID {
    static let main = "main"
    static let settings = "settings"
}

struct SettingsWindowAnchor: NSViewRepresentable {
    let client: Client

    final class Anchor: NSView {
        weak var client: Client?
        private weak var observedWindow: NSWindow?

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach(to: window)
        }

        func attach(to window: NSWindow?) {
            guard observedWindow !== window else { return }
            if let old = observedWindow {
                NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: old)
                NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: old)
            }
            observedWindow = window
            guard let window else { return }
            window.isRestorable = false
            window.collectionBehavior.remove(.fullScreenPrimary)
            window.collectionBehavior.insert(.fullScreenAuxiliary)
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window)
            client?.markSettingsOpened(window: window)
        }

        @objc private func windowDidBecomeKey(_ notification: Notification) {
            client?.markSettingsOpened(window: observedWindow)
        }

        @objc private func windowWillClose(_ notification: Notification) {
            client?.markSettingsClosed()
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.client = client
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.client = client
        view.attach(to: view.window)
    }
}

struct ClashitCommands: Commands {
    let client: Client
    @Environment(\.openWindow) private var openWindow

    private func revealMain() {
        client.ensureRegularActivationPolicy()
        openWindow(id: SceneID.main)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func revealSettings() {
        client.revealSettings { openWindow(id: SceneID.settings) }
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L10n.t("common.settingsEllipsis")) {
                revealSettings()
            }
            .keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button(L10n.t("command.importProfile")) {
                revealMain()
                client.chooseFile()
            }
            .keyboardShortcut("o").disabled(client.busy)
        }
        CommandGroup(after: .sidebar) {
            Button(L10n.t("sidebar.toggle")) {
                revealMain()
                client.compactSidebar.toggle()
            }.keyboardShortcut("s", modifiers: [.control, .command])
        }
        CommandMenu(L10n.t("command.menuTitle")) {
            Button(client.running ? L10n.t("command.stopCore") : L10n.t("command.startCore")) { client.toggle() }
                .keyboardShortcut("r").disabled(client.busy || !client.canSave)
            Button(L10n.t("command.quickActions")) {
                revealMain()
                client.palette = true
            }.keyboardShortcut("k")
            Divider()
            ForEach(Array(Page.allCases.enumerated()), id: \.offset) { index, page in
                Button(page.title) {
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
    private var localization: Localization { Localization.shared }

    var body: some Scene {
        Window("Clashit", id: SceneID.main) {
            MainView(client: client)
                .preferredColorScheme(client.appearance.scheme)
                .environment(\.locale, localization.locale)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1030, height: 705)
        .commands { ClashitCommands(client: client) }

        MenuBarExtra {
            MenuContent(client: client)
                .preferredColorScheme(client.appearance.scheme)
                .environment(\.locale, localization.locale)
        } label: {
            if client.showRate {
                let down = rate(client.network.selected.points.last?.down ?? 0)
                let up = rate(client.network.selected.points.last?.up ?? 0)
                Text("↓ \(down)  ↑ \(up)")
                    .monospacedDigit()
                    .accessibilityLabel(L10n.t("menubar.accessibility.rate", client.state, down, up))
            } else {
                Image(nsImage: client.running ? StatusMark.active : StatusMark.idle)
                    .renderingMode(.template)
                    .accessibilityLabel(L10n.t("menubar.accessibility.idle", client.state))
            }
        }

        .menuBarExtraStyle(.window)

        Window(L10n.t("common.settings"), id: SceneID.settings) {
            Preferences(client: client)
                .preferredColorScheme(client.appearance.scheme)
                .environment(\.locale, localization.locale)
                .navigationTitle(L10n.t("common.settings"))
                .background(SettingsWindowAnchor(client: client).allowsHitTesting(false))
                .onAppear { client.markSettingsOpened() }
                .onDisappear { client.markSettingsClosed() }
        }
        .defaultSize(width: 560, height: 720)
        .windowResizability(.contentMinSize)
    }
}

struct Preferences: View {
    @Bindable var client: Client
    @Environment(\.scenePhase) private var phase
    var body: some View {
        @Bindable var appUpdate = client.appUpdate
        Form {
            Section(L10n.t("settings.appearanceLanguage.section")) {
                ThemePicker()
                Picker(L10n.t("settings.appearance.windowTheme"), selection: $client.appearance) {
                    ForEach(Appearance.allCases, id: \.self) { item in Text(item.title).tag(item) }
                }.pickerStyle(.segmented)
                Picker(
                    L10n.t("settings.language.label"),
                    selection: Binding(
                        get: { Localization.shared.selection },
                        set: { Localization.shared.selection = $0 }
                    )
                ) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.nativeTitle).tag(lang)
                    }
                }
                Text(L10n.t("settings.language.restartNote"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section(L10n.t("settings.startup.section")) {
                HStack {
                    Toggle(
                        L10n.t("settings.startup.launchAtLogin"),
                        isOn: Binding(
                            get: { client.loginItem.enabled },
                            set: { client.loginItem.setEnabled($0) }
                        )
                    )
                    Spacer()
                    Text(client.loginItem.summary).foregroundStyle(.secondary)
                    if client.loginItem.requiresApproval {
                        Button(L10n.t("settings.startup.approveButton")) {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    }
                }
                if let err = client.loginItem.error {
                    Text(err).font(.callout).foregroundStyle(.orange)
                }
                Toggle(L10n.t("settings.startup.autoStart"), isOn: $client.autoStartOnLaunch)
                Text(L10n.t("settings.startup.autoStartNote", client.lastTakeover.title))
                    .font(.callout).foregroundStyle(.secondary)
                Toggle(L10n.t("settings.startup.hideDock"), isOn: $client.hideDockWhenClosed)
                Text(L10n.t("settings.startup.hideDockNote")).font(.callout).foregroundStyle(.secondary)
            }
            Section(L10n.t("settings.menubar.section")) {
                Toggle(L10n.t("settings.menubar.showRate"), isOn: $client.showRate)
                Text(L10n.t("settings.menubar.showRateNote")).font(.callout).foregroundStyle(.secondary)
            }
            Section(L10n.t("settings.proxy.section")) {
                TextField(
                    L10n.t("settings.proxy.bypassLabel"),
                    text: $client.proxyBypass,
                    prompt: Text("127.0.0.1, localhost, *.local, 192.168.0.0/16")
                ).disabled(client.proxyEnabled || client.busy)
                HStack {
                    Button(L10n.t("settings.proxy.fillDefault")) {
                        client.proxyBypass = SystemProxy.defaultBypassList.joined(separator: ", ")
                    }
                    Button(L10n.t("settings.proxy.useSystemDefault")) {
                        client.proxyBypass = ""
                    }
                }.disabled(client.proxyEnabled || client.busy)
                Text(L10n.t("settings.proxy.bypassNote")).font(.callout).foregroundStyle(.secondary)
            }
            TunnelSettings(client: client)
            KernelSettingsView(client: client)
            Section(L10n.t("appUpdate.section")) {
                LabeledContent(L10n.t("appUpdate.currentVersion")) {
                    Text("Clashit \(appUpdate.currentVersionString) (Build \(appUpdate.buildNumber)) · \(AppUpdater.arch)")
                        .textSelection(.enabled)
                }
                Toggle(L10n.t("appUpdate.autoCheck"), isOn: $appUpdate.autoCheck)
                if let progress = appUpdate.progress {
                    HStack {
                        Text(
                            progress >= 1
                                ? L10n.t("appUpdate.verifyingAndExtracting")
                                : L10n.t("appUpdate.downloading", Int(progress * 100)))
                        ProgressView(value: progress)
                        Button(L10n.t("common.cancel")) { appUpdate.cancel() }
                    }
                } else if let staged = appUpdate.staged {
                    HStack {
                        Text(L10n.t("appUpdate.ready", staged.release.version.description)).foregroundStyle(Ink.green)
                        Spacer()
                        Button(L10n.t("appUpdate.restartAndUpdate")) { appUpdate.confirmInstall = true }
                            .buttonStyle(.borderedProminent).disabled(client.busy)
                        Button(L10n.t("common.cancel")) { appUpdate.discardStaged() }.disabled(client.busy)
                    }
                } else {
                    HStack {
                        if let release = appUpdate.available {
                            Text(L10n.t("appUpdate.newVersion", release.version.description)).foregroundStyle(Ink.blue)
                            if release.asset != nil {
                                Button(L10n.t("appUpdate.downloadAndUpdate")) { client.downloadAppUpdate() }
                                    .buttonStyle(.borderedProminent).disabled(client.busy)
                            }
                            Button(L10n.t("appUpdate.releasePage")) { NSWorkspace.shared.open(release.pageURL) }
                        } else if let last = appUpdate.lastCheckedAt {
                            Text(
                                L10n.t(
                                    "kernel.settings.lastChecked",
                                    L10n.date(last, date: .abbreviated, time: .shortened))
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(
                            appUpdate.checking ? L10n.t("kernel.settings.checking") : L10n.t("kernel.settings.checkNow")
                        ) {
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
                L10n.t("appUpdate.confirm.title", appUpdate.staged?.release.version.description ?? ""),
                isPresented: $appUpdate.confirmInstall,
                titleVisibility: .visible
            ) {
                Button(L10n.t("appUpdate.confirm.action")) { client.installStagedAppUpdate() }
                Button(L10n.t("appUpdate.confirm.later"), role: .cancel) {}
            } message: {
                Text(
                    appUpdate.isAdHocSigned
                        ? L10n.t("appUpdate.confirm.messageAdHoc")
                        : L10n.t("appUpdate.confirm.messageSigned")
                )
            }
            Section {
                Text(L10n.t("settings.footerNote"))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).tint(Ink.blue)
        .frame(minWidth: 560, idealWidth: 560, minHeight: 620, idealHeight: 720)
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
                    Label(L10n.t("drop.importYAML"), systemImage: "arrow.down.doc")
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
                Button(L10n.t("common.ok"), role: .cancel) {}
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
        var actions = Page.allCases.map { page in Command(page.title, page.symbol) { client.page = page } }
        actions += [
            Command(client.running ? L10n.t("command.stopCore") : L10n.t("command.startCore"), "power", client.toggle),
            Command(L10n.t("command.addSubscription"), "link") { client.showSubscription = true },
            Command(L10n.t("command.copyShellProxy"), "terminal") {
                client.copy(
                    "export http_proxy=http://127.0.0.1:\(client.port) https_proxy=http://127.0.0.1:\(client.port) all_proxy=socks5h://127.0.0.1:\(client.port)"
                )
            },
        ]
        if client.running {
            actions += Mode.allCases.map { mode in
                Command(L10n.t("command.switchMode", mode.title), "arrow.triangle.branch") { client.setMode(mode) }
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
                TextField(L10n.t("palette.searchPlaceholder"), text: $input).textFieldStyle(.plain)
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
            if items.isEmpty { Text(L10n.t("palette.empty")).foregroundStyle(.secondary).padding() }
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

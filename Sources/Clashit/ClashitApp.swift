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
        if let download = client.resourceUpdates.task {
            download.cancel()
            Task { @MainActor in
                await download.value
                sender.reply(toApplicationShouldTerminate: false)
                sender.terminate(nil)
            }
            return .terminateLater
        }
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
                NotificationCenter.default.removeObserver(
                    self, name: NSWindow.didBecomeKeyNotification, object: old)
            }
            observedWindow = window
            guard let window else { return }
            window.isRestorable = false
            window.collectionBehavior.remove(.fullScreenPrimary)
            window.collectionBehavior.insert(.fullScreenAuxiliary)
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification,
                object: window)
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
            .disabled(client.busy)
        }
        CommandGroup(after: .sidebar) {
            Button(L10n.t("navigation.back")) { client.navigate(back: true) }
                .disabled(client.previousPages.isEmpty || !client.mainWindowActive)
            Button(L10n.t("navigation.next")) { client.navigate(back: false) }
                .disabled(client.nextPages.isEmpty || !client.mainWindowActive)
            Divider()
            Button(L10n.t("sidebar.toggle")) {
                revealMain()
                client.compactSidebar.toggle()
            }
        }
        CommandMenu(L10n.t("command.menuTitle")) {
            Button(client.running ? L10n.t("command.stopCore") : L10n.t("command.startCore")) { client.toggle() }
                .disabled(client.busy || !client.canSave)
            Divider()
            ForEach(Page.allCases) { page in
                Button(page.title) {
                    client.page = page
                    revealMain()
                }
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
                .modifier(LiveWindow(client: client, surface: .main))
                .preferredColorScheme(client.appearance.scheme)
                .environment(\.locale, localization.locale)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1030, height: 705)
        .commands { ClashitCommands(client: client) }

        MenuBarExtra {
            MenuContent(client: client)
                .modifier(LiveWindow(client: client, surface: .menu))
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
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 560, height: 490)
        .windowResizability(.contentMinSize)
    }
}

enum SettingsTab: CaseIterable {
    case appearance, general, network, about
    var title: String {
        switch self {
        case .appearance: L10n.t("settings.appearanceLanguage.section")
        case .general: L10n.t("settings.tabs.general")
        case .network: L10n.t("settings.tabs.network")
        case .about: L10n.t("appUpdate.section")
        }
    }

    var shortTitle: String {
        switch self {
        case .appearance: L10n.t("settings.tabs.appearanceShort")
        case .about: L10n.t("settings.tabs.aboutShort")
        case .general, .network: title
        }
    }
}

private struct SettingsHeader: View {
    @Binding var tab: SettingsTab

    var body: some View {
        HStack(spacing: 0) {
            Text(L10n.t("common.settings")).font(InterfaceFont.windowTitle).fixedSize()
            Spacer(minLength: 16)
            ViewThatFits(in: .horizontal) {
                tabs(compact: false)
                tabs(compact: true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.t("settings.tabs.label"))
        }
        .padding(.leading, 94)
        .padding(.trailing, 18)
        .frame(height: ChromeLayout.headerHeight)
        .background(DragSurface())
    }

    private func tabs(compact: Bool) -> some View {
        ToolbarSegments {
            ForEach(SettingsTab.allCases, id: \.self) { item in
                let selected = item == tab
                Button {
                    tab = item
                } label: {
                    Text(compact ? item.shortTitle : item.title)
                        .font(InterfaceFont.toolbar)
                        .foregroundStyle(selected ? Ink.label : Ink.sub)
                        .padding(.horizontal, 5).frame(minWidth: 38, minHeight: 26)
                }.buttonStyle(LightButtonStyle(selected: selected))
                    .help(item.title)
                    .accessibilityLabel(item.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.fixedSize()
    }
}

struct Preferences: View {
    @LocalState private var tab: SettingsTab

    init(client: Client, initialTab: SettingsTab = .appearance) {
        self.client = client
        _tab = LocalState(initialValue: initialTab)
    }
    @Bindable var client: Client
    @Environment(\.scenePhase) private var phase
    var body: some View {
        @Bindable var appUpdate = client.appUpdate
        VStack(spacing: 0) {
            // macOS scroll views can extend their hit region under a transparent titlebar.
            SettingsHeader(tab: $tab).zIndex(1)
            Group {
                if tab == .appearance {
                    appearance
                } else {
                    Form {
                        switch tab {
                        case .appearance: EmptyView()
                        case .general: general
                        case .network: network
                        case .about: updates
                        }
                    }.id(tab).formStyle(.grouped).scrollContentBackground(.hidden)
                }
            }
            .lineSpacing(2)
            .windowContentSurface()
            .contentShape(Rectangle())
            .padding([.horizontal, .bottom], 8)
        }
        .modifier(WindowChrome(identifier: "Clashit.Settings"))
        .frame(minWidth: 560, idealWidth: 560, minHeight: 410, idealHeight: 490)
        .onAppear { client.loginItem.refresh() }
        .onChange(of: phase) { client.loginItem.refresh() }
        // Updates can finish while a different settings tab is visible.
        .confirmationDialog(L10n.t("kernel.confirm.title"), isPresented: $client.kernelChoice) {
            Button(L10n.t("kernel.settings.restartAndApply")) { client.restartWithPendingKernel() }
            Button(L10n.t("kernel.confirm.nextStart"), role: .cancel) {}
        } message: {
            Text(L10n.t("kernel.confirm.message", client.kernel.state.pending?.version.description ?? ""))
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
    }

    private var appearance: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.t("settings.appearance.windowTheme")).font(InterfaceFont.groupTitle)
                HStack(spacing: 16) {
                    ForEach(Appearance.allCases, id: \.self) { mode in
                        AppearanceOption(mode: mode, selected: mode == client.appearance) {
                            client.appearance = mode
                        }
                    }
                }.padding(.bottom, 4)
                Hairline()
                ThemePicker()
                Hairline()
                PairRow(L10n.t("settings.language.label")) {
                    ChoiceMenu(title: Localization.shared.selection.nativeTitle) {
                        Picker(
                            L10n.t("settings.language.label"),
                            selection: Binding(
                                get: { Localization.shared.selection },
                                set: { Localization.shared.selection = $0 })
                        ) {
                            ForEach(AppLanguage.allCases) { lang in Text(lang.nativeTitle).tag(lang) }
                        }.pickerStyle(.inline)
                    }
                }
                Text(L10n.t("settings.language.restartNote")).font(.callout).foregroundStyle(Ink.quiet)
            }.padding(22).frame(maxWidth: 680)
        }.scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var general: some View {
        Section(L10n.t("settings.startup.section")) {
            Toggle(isOn: Binding(get: { client.loginItem.enabled }, set: { client.loginItem.setEnabled($0) })) {
                Text(L10n.t("settings.startup.launchAtLogin"))
                if client.loginItem.requiresApproval { Text(client.loginItem.summary) }
            }.help(client.loginItem.summary)
            if client.loginItem.requiresApproval {
                Button(L10n.t("settings.startup.approveButton")) {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            if let err = client.loginItem.error {
                Text(err).font(.callout).foregroundStyle(.orange)
            }
            Toggle(isOn: $client.autoStartOnLaunch) {
                Text(L10n.t("settings.startup.autoStart"))
                Text(L10n.t("settings.startup.autoStartNote", client.lastTakeover.title)).foregroundStyle(Ink.quiet)
            }
            Toggle(isOn: $client.hideDockWhenClosed) {
                Text(L10n.t("settings.startup.hideDock"))
                Text(L10n.t("settings.startup.hideDockNote")).foregroundStyle(Ink.quiet)
            }
        }
        Section(L10n.t("settings.menubar.section")) {
            Toggle(isOn: $client.showRate) {
                Text(L10n.t("settings.menubar.showRate"))
                Text(L10n.t("settings.menubar.showRateNote")).foregroundStyle(Ink.quiet)
            }
        }
    }

    @ViewBuilder private var network: some View {
        Section(L10n.t("page.requests")) {
            Toggle(isOn: Binding(get: { client.alwaysFindProcess }, set: { client.setAlwaysFindProcess($0) })) {
                Text(L10n.t("settings.processLookup.title"))
                Text(L10n.t("settings.processLookup.note")).foregroundStyle(Ink.quiet)
            }.disabled(client.busy || client.review != nil)
            if let mode = client.launch?.audit.profileProcessMode {
                Text(L10n.t("settings.processLookup.profile", mode)).font(.callout).foregroundStyle(.secondary)
            }
            if let error = client.processLookupError {
                Text(error).font(.callout).foregroundStyle(.orange)
            }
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
        Section {
            Text(L10n.t("settings.footerNote")).font(.callout).foregroundStyle(Ink.sub)
        }
    }

    private var updates: some View {
        @Bindable var appUpdate = client.appUpdate
        return Section(L10n.t("appUpdate.section")) {
            HStack(spacing: 14) {
                Image(nsImage: ClashitIcon.image).resizable().frame(width: 58, height: 58).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    PeakMark().frame(width: 79, height: 19)
                    Text("\(appUpdate.currentVersionString) (Build \(appUpdate.buildNumber)) · \(AppUpdater.arch)")
                        .monospacedDigit().textSelection(.enabled).foregroundStyle(Ink.sub)
                        .accessibilityLabel(
                            L10n.t("appUpdate.currentVersion") + " " + appUpdate.currentVersionString)
                }
                Spacer()
            }.padding(.vertical, 6)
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

    }
}

struct MainView: View {
    @Bindable var client: Client
    @Environment(\.accessibilityReduceMotion) private var reduced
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
                    .foregroundStyle(Ink.label).background {
                        RoundedRectangle(cornerRadius: 8).fill(Ink.rail).shadow(
                            color: .black.opacity(0.2), radius: 6, y: 3)
                    }.padding(20)
                    .transition(.opacity).allowsHitTesting(false)
                }
            }.animation(reduced ? nil : .easeOut(duration: 0.18), value: client.notice)
            .sheet(isPresented: $client.showSubscription) { Subscription(client: client).themedSheet() }
            .sheet(item: $client.review) { profile in ProfileReview(client: client, profile: profile).themedSheet()
            }
            .sheet(item: $client.composer) { profile in Editor(client: client, profile: profile).themedSheet() }
            .sheet(
                isPresented: Binding(get: { client.ruleTarget != nil }, set: { if !$0 { client.ruleTarget = nil } })
            ) {
                RuleEditor(client: client, initial: client.ruleTarget ?? "").themedSheet()
            }
            .alert(
                "Clashit",
                isPresented: Binding(
                    get: {
                        client.message != nil && client.ruleTarget == nil && client.composer == nil
                            && client.review == nil && !client.showSubscription
                    },
                    set: { if !$0 { client.message = nil } })
            ) {
                Button(L10n.t("common.ok"), role: .cancel) {}
            } message: {
                Text(client.message ?? "")
            }
    }
}

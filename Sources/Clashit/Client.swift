import ClashCore
import ClashL10n
import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable, Identifiable {
    case home
    case connections
    case usage
    case nodes
    case rules
    case profiles
    case tools
    case logs
    case geo
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: L10n.t("page.overview")
        case .connections: L10n.t("page.requests")
        case .usage: L10n.t("page.traffic")
        case .nodes: L10n.t("page.proxies")
        case .rules: L10n.t("page.rules")
        case .profiles: L10n.t("profiles.libraryTitle")
        case .tools: L10n.t("page.diagnostics")
        case .logs: L10n.t("page.logs")
        case .geo: L10n.t("resources.title")
        }
    }
    var symbol: String {
        switch self {
        case .home: "waveform.path.ecg"
        case .connections: "arrow.left.arrow.right"
        case .usage: "chart.bar"
        case .nodes: "point.3.connected.trianglepath.dotted"
        case .rules: "arrow.triangle.branch"
        case .profiles: "folder"
        case .tools: "magnifyingglass"
        case .logs: "terminal"
        case .geo: "globe.asia.australia"
        }
    }
}

enum NavigationSection: CaseIterable {
    case monitor, proxy, tools

    var title: String {
        switch self {
        case .monitor: L10n.t("sidebar.group.monitor")
        case .proxy: L10n.t("sidebar.group.proxy")
        case .tools: L10n.t("sidebar.group.tools")
        }
    }

    var pages: [Page] {
        switch self {
        case .monitor: [.home, .connections, .usage]
        case .proxy: [.nodes, .rules, .profiles]
        case .tools: [.tools, .logs, .geo]
        }
    }
}

struct LogEntry: Identifiable {
    enum Level: String, CaseIterable {
        case debug, info, warning, error
        var title: String {
            switch self {
            case .debug: L10n.t("logLevel.debug")
            case .info: L10n.t("logLevel.info")
            case .warning: L10n.t("logLevel.warning")
            case .error: L10n.t("logLevel.error")
            }
        }
    }

    let id = UUID()
    let date = Date()
    let text: String
    let kind: Level
    var level: String { kind.title }
    init(_ line: String) {
        let redacted = line.replacingOccurrences(
            of: #"https?://[^\s"']+"#, with: "[URL]", options: .regularExpression)
        kind =
            redacted.contains("level=error") || redacted.contains("level=fatal")
            ? .error
            : redacted.contains("level=warning")
                ? .warning
                : redacted.contains("level=debug") ? .debug : .info
        if let range = redacted.range(of: " msg=\""), redacted.hasSuffix("\"") {
            text = String(redacted[range.upperBound...].dropLast())
        } else {
            text = redacted
        }
    }
}

@MainActor @Observable final class NetworkModel {
    var adapter = Adapter.current()
    var meter = Meter()
    var core = Meter()
    var showCore = false
    var seconds = 60
    var selected: Meter { showCore ? core : meter }
    private(set) var pollingEnabled = false
    private var pollTask: Task<Void, Never>?

    init() {}

    func setPolling(_ active: Bool) {
        guard pollingEnabled != active else { return }
        pollingEnabled = active
        if active {
            meter.resetBaseline()
            pollTask?.cancel()
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.sampleOnce()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
            meter.resetBaseline()
        }
    }

    func sampleOnce() async {
        let snapshot = await Task.detached(priority: .utility) { Adapter.current() }.value
        guard !Task.isCancelled else { return }
        if adapter.name != snapshot.name { meter = Meter() }
        adapter = snapshot
        meter.record(time: Date(), down: snapshot.received, up: snapshot.sent, interface: snapshot.name)
    }

    func resetBaselines() {
        meter.resetBaseline()
        core.resetBaseline()
    }
}

@MainActor @Observable final class Client {
    let directory: URL
    let network = NetworkModel()
    let proxy: SystemProxy
    let tunnel = TunnelCoordinator()
    let store: ProfileStore
    let history: HistoryStore
    var canSave = true
    // A covered or minimized window is still open for Dock policy.
    @ObservationIgnored weak var mainWindow: NSWindow? {
        didSet {
            if oldValue !== mainWindow { applyDockVisibility() }
        }
    }
    // A retiring observer must not suspend a replacement window.
    private var activeWindows = [UUID: WindowActivity.Surface]()
    var mainWindowActive: Bool { activeWindows.values.contains(.main) }
    var menuPopoverVisible: Bool { activeWindows.values.contains(.menu) }

    func setWindowActivity(_ surface: WindowActivity.Surface?, id: UUID) {
        guard activeWindows[id] != surface else { return }
        activeWindows[id] = surface
        updateNetworkPolling()
    }

    var settingsVisible = false {
        didSet { applyDockVisibility() }
    }
    @ObservationIgnored weak var settingsWindow: NSWindow?
    var hideDockWhenClosed = UserDefaults.standard.bool(forKey: "hideDockWhenClosed") {
        didSet {
            UserDefaults.standard.set(hideDockWhenClosed, forKey: "hideDockWhenClosed")
            applyDockVisibility()
        }
    }
    var autoStartOnLaunch = UserDefaults.standard.bool(forKey: "autoStartOnLaunch") {
        didSet { UserDefaults.standard.set(autoStartOnLaunch, forKey: "autoStartOnLaunch") }
    }
    var lastTakeover = TakeoverMode(rawValue: UserDefaults.standard.string(forKey: "lastTakeover") ?? "") ?? .none {
        didSet { UserDefaults.standard.set(lastTakeover.rawValue, forKey: "lastTakeover") }
    }
    var proxyBypass = UserDefaults.standard.string(forKey: "proxyBypass") ?? "" {
        didSet { UserDefaults.standard.set(proxyBypass, forKey: "proxyBypass") }
    }
    var proxyBypassList: [String]? {
        let items = SystemProxy.parseBypassList(proxyBypass)
        return items.isEmpty ? nil : items
    }
    let loginItem = LaunchAtLogin()
    let appUpdate: AppUpdateState
    var installingAppUpdate = false
    var logLevel: LogLevel = .info
    private let processDefaults: UserDefaults
    private(set) var alwaysFindProcess: Bool
    private(set) var processLookupError: String?
    var showRate = UserDefaults.standard.bool(forKey: "showRate") {
        didSet {
            UserDefaults.standard.set(showRate, forKey: "showRate")
            updateNetworkPolling()
        }
    }
    private var lifecycle: LifecycleMonitor?
    private var sleeping = false
    private var wakeGraceUntil = Date.distantPast
    var launch: Engine.Launch?
    var monitor: Task<Void, Never>?
    var exitCheck: Task<Void, Never>?
    var exitIssue: String?
    var probe: Task<Void, Never>?
    private var probeFlow: Loopback.Flow?
    private(set) var batch: Task<Void, Never>? {
        didSet { batchOrder = batch == nil ? nil : delays }
    }
    // Keep only the ranking fixed while live latency and failure badges update.
    private var batchOrder: [String: Int]?
    var rankingDelays: [String: Int] { batchOrder ?? delays }
    private var toastTask: Task<Void, Never>?
    let kernel: KernelManager
    let updater: KernelUpdater
    var kernelTask: Task<Void, Never>?
    var nextKernelAttempt = Date.distantPast
    var path: String { kernel.path }
    var kernelChoice = false
    var port: Int = {
        if let saved = UserDefaults.standard.object(forKey: "port") as? Int, (1024...65535).contains(saved) {
            return saved
        }
        if let preferred = try? Engine.freePort(7890) { return preferred }
        if let fallback = try? Engine.freePort(17890) { return fallback }
        return (try? Engine.freePort(0)) ?? 17890
    }()
    {
        didSet {
            let clamped = min(65535, max(1024, port))
            if clamped != port {
                port = clamped
                return
            }
            UserDefaults.standard.set(port, forKey: "port")
        }
    }
    enum ResourceTab { case geo, rules }
    var resourceTab: ResourceTab = .geo
    let ruleResources: RuleResources
    let resourceUpdates = ResourceUpdates()
    var geoRevision: UUID?
    var page: Page = .home {
        didSet {
            guard page != oldValue, !movingThroughHistory else { return }
            previousPages.append(oldValue)
            if previousPages.count > 64 { previousPages.removeFirst() }
            nextPages.removeAll()
        }
    }
    private var movingThroughHistory = false
    private(set) var previousPages: [Page] = []
    private(set) var nextPages: [Page] = []

    func navigate(back: Bool) {
        guard let destination = back ? previousPages.popLast() : nextPages.popLast() else { return }
        if back { nextPages.append(page) } else { previousPages.append(page) }
        movingThroughHistory = true
        page = destination
        movingThroughHistory = false
    }
    var compactSidebar: Bool {
        didSet { processDefaults.set(compactSidebar, forKey: "compactSidebar") }
    }
    var appearance = Appearance(persisted: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            applySystemAppearance()
        }
    }
    private(set) var groups: [Proxy] = []
    private(set) var outlet = Outlet(mode: .rule, rules: [], proxies: [:], fallback: nil)

    private func recomputeRoutingSummary() {
        let nextGroups = proxies.values.filter { $0.all != nil && $0.hidden != true }.sorted { a, b in
            if a.name == b.name { return false }
            if a.name == "GLOBAL" { return mode == .global }
            if b.name == "GLOBAL" { return mode != .global }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        let nextOutlet = Outlet(
            mode: mode, rules: rules, proxies: proxies,
            fallback: nextGroups.first(where: { $0.name != "GLOBAL" })?.name
        )
        if groups != nextGroups { groups = nextGroups }
        outlet = nextOutlet
    }

    func updateNetworkPolling() {
        network.setPolling(mainWindowActive || menuPopoverVisible || showRate)
    }
    var filter = ""
    var search: String {
        get { page == .connections ? connectionQuery : filter }
        set { if page == .connections { connectionQuery = newValue } else { filter = newValue } }
    }
    var usageDimension: TrafficDimension = .host
    var message: String?
    enum IssueSource: Equatable {
        case mode, logs, connection, diagnostics
        case selection(String)
        case subscription(UUID)
    }
    struct InlineIssue {
        let source: IssueSource
        let text: String
    }
    var inlineIssue: InlineIssue?
    private(set) var unconfirmedGroups = Set<String>()
    private(set) var switchingGroups = Set<String>()
    private var proxyRequest = 0
    private var appliedRequest = 0
    var updatingProfile: UUID?

    func reportInline(_ error: Error, source: IssueSource, message: String? = nil) {
        let detail = error is URLError ? L10n.t("common.networkRequestFailed") : error.localizedDescription
        inlineIssue = InlineIssue(source: source, text: message ?? detail)
        let log = message.map { $0 + " " + detail } ?? detail
        append("level=error msg=\"\(log)\"")
    }

    func resolve(_ source: IssueSource) {
        if inlineIssue?.source == source { inlineIssue = nil }
    }
    var notice: String?
    var operation: String?
    var busy: Bool { operation != nil }
    var started: Date?
    var running: Bool { started != nil }
    var proxyEnabled = false
    var version = ""
    var library = ProfileLibrary() {
        didSet {
            if oldValue.current?.revision != library.current?.revision {
                loadPreview()
                resetTests()
            }
        }
    }
    var profiles: [Profile] { library.verified }
    var trialProfile: Profile? {
        didSet {
            loadPreview()
            resetTests()
        }
    }
    var editingTemplates = false
    var refreshingTemplate: UUID?
    var review: Profile?
    var recoveryProblem: String?
    var hasUnselectedProfiles: Bool { library.current == nil && (!profiles.isEmpty || !library.pending.isEmpty) }
    func loadPreview() {
        let source = active
        previewLoading = true
        offline = nil
        Task {
            let result = await Task.detached { try? OfflineProfile(source) }.value
            if active.id == source.id, active.yaml == source.yaml, active == source {
                offline = result
                previewLoading = false
            }
        }
    }
    var active: Profile { trialProfile ?? library.current ?? .local }
    var builtIn: Bool { active.id == Profile.local.id }
    var mode: Mode = .rule {
        didSet { if oldValue != mode { recomputeRoutingSummary() } }
    }
    var proxies = [String: Proxy]() {
        didSet { recomputeRoutingSummary() }
    }
    var stats: Statistics?
    private(set) var rulesFailure: String?
    var rules = [RouteRule]() {
        didSet { recomputeRoutingSummary() }
    }
    var ledger = Ledger()
    var reportCard: Loopback.Report?
    var logs = [LogEntry]()
    var delays = [String: Int]()
    var failures = [String: ProbeFailure]()
    var probeTarget: ProbeTarget = {
        let prefs = UserDefaults.standard
        return
            (try? ProbeTarget(prefs.string(forKey: "testURL") ?? "", seconds: prefs.integer(forKey: "testSeconds")))
            ?? .standard
    }()
    var testGeneration = UUID()
    var diagnosticNode = ""
    var dnsFailureHost: String?
    var nodeResult: (node: String, delay: Int, adapter: Adapter)?
    var offline: OfflineProfile?
    var previewLoading = false
    var testing = Set<String>()
    var showSubscription = false
    var ruleTarget: String?
    var composer: Profile?
    var connectionQuery = ""
    var includeRecent = false
    var state: String {
        if let operation { return operation }
        if proxyEnabled && !running { return L10n.t("state.restoreProxy") }
        return running ? L10n.t("state.running") : L10n.t("state.stopped")
    }

    init(
        directory: URL = URL.applicationSupportDirectory.appendingPathComponent("Clashit", isDirectory: true),
        storage: ProfileStore? = nil, localPort: Int? = nil, kernelStore: KernelStore? = nil,
        updater: KernelUpdater = KernelUpdater(), backgroundUpdates: Bool = false,
        processDefaults: UserDefaults = .standard
    ) {
        self.directory = directory
        ruleResources = RuleResources(directory: directory)
        self.updater = updater
        self.processDefaults = processDefaults
        compactSidebar = processDefaults.bool(forKey: "compactSidebar")
        alwaysFindProcess = processDefaults.bool(forKey: "alwaysFindProcess")
        appUpdate = AppUpdateState(directory: directory)
        kernel = KernelManager(
            store: kernelStore ?? .application(directory: directory),
            legacyPath: UserDefaults.standard.string(forKey: "binary"))
        history = HistoryStore(directory: directory)
        store = storage ?? ProfileStore(directory: directory)
        if let localPort { port = localPort }
        proxy = SystemProxy(directory: directory)
        do {
            try Engine.directory(directory)
            Engine.cleanupOrphanedCore(in: directory)
            appUpdate.cleanupUnusedStaging()
            history.prune()
            proxyEnabled = proxy.hasBackup
            library = try store.library()
            for revision in library.revisions {
                if try ResourceStaging(directory: directory, revision: revision).recover() {
                    recoveryProblem = L10n.t("updateProxy.interrupted")
                }
            }
            resourceUpdates.refreshPending(self)
            Engine.removeAbandonedRuntimeFiles(in: directory, known: library.revisions)
            if library.trial != nil {
                var state = library
                state.abort(
                    L10n.t("error.profile.abortedOnCrash"),
                    warning: L10n.t("error.profile.abortedOnCrashWarning"))
                try persist(state)
            }
            if hasUnselectedProfiles || library.warning != nil { page = .profiles }
            loadPreview()
            if proxyEnabled { message = L10n.t("client.unrecoveredProxyOnLaunch") }
        } catch {
            canSave = false
            report(error)
        }
        updateNetworkPolling()
        if backgroundUpdates {
            lifecycle = LifecycleMonitor(
                onWillSleep: { [weak self] in self?.handleWillSleep() },
                onDidWake: { [weak self] in self?.handleDidWake() },
                onNetworkChange: { [weak self] in self?.handleNetworkChange() }
            )
            checkKernel()
            appUpdate.check()
        }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                self.history.prune()
                self.checkSubscriptions()
                if backgroundUpdates { self.checkRulePacks() }
                if backgroundUpdates {
                    self.checkKernel()
                    self.appUpdate.check()
                }
            }
        }
    }

    func append(_ output: String) {
        if running {
            for line in output.split(whereSeparator: \.isNewline) {
                if let host = DNSRepair.endpoint(in: String(line)) {
                    dnsFailureHost = host
                    let affected = failures.compactMap { name, failure in
                        (failure == .unknown || failure == .resolve) && offline?.servers[name]?.lowercased() == host
                            ? name : nil
                    }
                    for name in affected { failures[name] = .dns }
                }
            }
        }
        logs.append(contentsOf: output.split(whereSeparator: \.isNewline).map { LogEntry(String($0)) })
        if logs.count > 500 { logs.removeFirst(logs.count - 500) }
    }

    func toast(_ text: String) {
        notice = text
        toastTask?.cancel()
        toastTask = Task {
            do {
                try await Task.sleep(for: .seconds(2.5))
                notice = nil
            } catch {}
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        toast(L10n.t("common.copied"))
    }

    func report(_ error: Error) {
        message = error is URLError ? L10n.t("common.networkRequestFailed") : error.localizedDescription
        append("level=error msg=\"\(message ?? L10n.t("common.operationFailed"))\"")
    }

    func job(_ title: String, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        operation = title
        Task {
            defer { operation = nil }
            do { try await action() } catch { report(error) }
        }
    }

    private func handleWillSleep() {
        sleeping = true
        network.resetBaselines()
    }

    private func handleDidWake() {
        sleeping = false
        wakeGraceUntil = Date().addingTimeInterval(5)
        network.resetBaselines()
        Task { await network.sampleOnce() }
    }

    private func handleNetworkChange() {
        let previousName = network.adapter.name
        Task {
            await network.sampleOnce()
            let currentName = network.adapter.name
            if !previousName.isEmpty, !currentName.isEmpty, previousName != currentName {
                append("level=info msg=\"\(L10n.t("client.networkSwitchedLog", previousName, currentName))\"")
                if proxyEnabled && running && !busy {
                    toast(L10n.t("client.networkSwitchedToast", network.adapter.displayLabel))
                }
            }
        }
    }

    func toggle() {
        guard !busy else { return }
        if running {
            if tunnel.active || ruleResources.live?.records.isEmpty == false {
                job(L10n.t("state.stopping")) { try await self.stopAsync() }
            } else {
                do { try stop() } catch { report(error) }
            }
        } else {
            job(L10n.t("state.starting")) { try await self.startRequested() }
        }
    }

    func start(tunnelHandle: FileHandle? = nil) async throws {
        guard canSave, !hasUnselectedProfiles || trialProfile != nil else {
            page = .profiles
            throw Problem(L10n.t("error.profile.noSelected"))
        }
        guard !proxyEnabled else { throw Problem(L10n.t("error.profile.disableProxyFirst")) }
        _ = try Engine.freePort(port)
        let item = try await prepare(active, tunnelHandle: tunnelHandle)
        launch = item
        do {
            if item.audit.dynamicResources {
                let previous = operation
                let start = Date()
                operation = L10n.t("state.loadingProviders")
                defer { operation = previous }
                do {
                    version = try await item.start()
                } catch let problem as Problem {
                    guard let profile = try? OfflineProfile(active),
                        sawRealityFailure(since: start, profile: profile)
                    else { throw problem }
                    throw Problem(problem.message + " " + L10n.t("activation.error.realityObserved"))
                }
            } else {
                version = try await item.start()
            }
            try await synchronize(item)
            if trialProfile == nil, let id = active.revision, let name = library.mode(for: id),
                let preferred = Mode(rawValue: name)
            {
                if mode != preferred {
                    try await item.api.changeMode(preferred)
                    try await synchronize(item)
                }
            }
            if trialProfile == nil {
                let choices = library.remembered(active)
                for (group, choice) in choices
                where proxies[group]?.type == "Selector" && proxies[group]?.now != choice {
                    guard proxies[group]?.all?.contains(choice) == true else {
                        if group == "GLOBAL" && mode != .global { continue }
                        throw Problem(L10n.t("activation.error.nodeMissingFromGroup"))
                    }
                    try await item.api.select(group: group, name: choice)
                }
                if !choices.isEmpty { try await synchronize(item) }
            }
            started = Date()
            ruleResources.refresh(self)
            ledger = Ledger()
            network.core = Meter()
            if kernel.state.trial == nil { startMonitor(item) }
        } catch {
            forceStop()
            throw error
        }
    }

    func stopAsync() async throws {
        if ruleResources.live?.records.isEmpty == false, ruleResources.updating == nil {
            await ruleResources.refresh(self, replacing: true, timeout: 0.25)?.value
        }
        if tunnel.active {
            await tunnel.finishRouting()
        }
        try stop()
    }

    func stop() throws {
        if proxy.hasBackup { try proxy.restore() }
        proxyEnabled = false
        forceStop()
    }

    func forceStop() {
        cancelExitCheck()
        tunnel.release()
        monitor?.cancel()
        monitor = nil
        probe?.cancel()
        probe = nil
        probeFlow = nil
        kernelChoice = false
        resetTests()
        ruleResources.disconnect()
        launch?.stop()
        history.flush()
        launch = nil
        processLookupError = nil
        version = ""
        started = nil
        stats = nil
        network.showCore = false
        network.core = Meter()
        reportCard = nil
        switchingGroups.removeAll()
        unconfirmedGroups.removeAll()
        switch inlineIssue?.source {
        case .subscription: break
        default: inlineIssue = nil
        }
        proxies = [:]
        rules = []
        rulesFailure = nil
        delays = [:]
        testing = []
        ledger = Ledger()
    }

    func toggleProxy() {
        guard !busy, !tunnel.active else { return }
        defer { proxyEnabled = proxy.hasBackup }
        do {
            if proxy.hasBackup {
                try proxy.restore()
                lastTakeover = .none
            } else if launch?.process.isRunning == true && running {
                do {
                    try proxy.enable(port: port, bypass: proxyBypassList)
                    lastTakeover = .proxy
                } catch {
                    try proxy.restore()
                    throw error
                }
            }
        } catch { report(error) }
    }

    func synchronize(_ item: Engine.Launch) async throws {
        async let mode = item.api.mode()
        async let proxies = item.api.proxies()
        async let rules = try? item.api.rules()
        async let level = try? item.api.logLevel()
        let result = try await (mode, proxies, rules, level)
        guard item.process === launch?.process else { throw CancellationError() }
        self.mode = result.0
        self.proxies = result.1
        self.rules = result.2 ?? []
        rulesFailure = result.2 == nil ? L10n.t("rules.unavailable") : nil
        if let level = result.3 { self.logLevel = level }
    }

    func startMonitor(_ item: Engine.Launch) {
        monitor = Task { await self.poll(item) }
    }

    private func poll(_ item: Engine.Launch) async {
        var errors = 0
        var tick = 0
        while !Task.isCancelled {
            do {
                guard item.process.isRunning else { throw Problem(L10n.t("error.engine.unexpectedExit")) }
                var snapshot = try await item.api.statistics()
                try Task.checkCancellation()
                if let probeFlow, let path = Bundle.main.executablePath {
                    probeFlow.attribute(&snapshot, executable: path)
                }
                stats = snapshot
                let now = Date()
                network.core.record(
                    time: now, down: UInt64(clamping: snapshot.downloadTotal),
                    up: UInt64(clamping: snapshot.uploadTotal))
                history.record(ledger.record(snapshot, time: now), profile: active.id, time: now)
                tick += 1
                if tick % 12 == 0 && !busy { try await refresh(item) }
                if tick % 4 == 0 && page == .rules && mainWindowActive && !busy { await updateRules(item) }
                errors = 0
            } catch {
                if Task.isCancelled || launch?.process !== item.process { return }
                let dead = !item.process.isRunning
                if dead && busy { return }
                let inSleepGrace = sleeping || Date() < wakeGraceUntil
                if !dead && inSleepGrace {
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                if !busy { errors += 1 }
                if dead || errors >= 3 {
                    let rootCause = error
                    do {
                        try await stopAsync()
                        report(rootCause)
                    } catch {
                        forceStop()
                        report(rootCause)
                    }
                    return
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func updateRules(_ item: Engine.Launch) async {
        do {
            let result = try await item.api.rules()
            guard launch?.process === item.process else { return }
            rules = result
            rulesFailure = nil
        } catch {
            guard !Task.isCancelled, launch?.process === item.process else { return }
            rulesFailure = LogEntry(error.localizedDescription).text
        }
    }

    func refresh(_ item: Engine.Launch) async throws {
        proxyRequest += 1
        let request = proxyRequest
        let result = try await item.api.proxies()
        guard item.process === launch?.process else { return }
        applyProxySnapshot(result, request: request)
    }

    func applyProxySnapshot(_ result: [String: Proxy], request: Int) {
        guard request > appliedRequest else { return }
        appliedRequest = request
        // Even an unchanged snapshot can confirm a selection after a failed readback.
        if proxies != result { proxies = result }
        for group in unconfirmedGroups where result[group]?.now != nil {
            unconfirmedGroups.remove(group)
            resolve(.selection(group))
        }
    }

    func perform(_ source: IssueSource? = nil, _ action: @escaping @MainActor (Engine.Launch) async throws -> Void)
    {
        guard !busy, running, let item = launch else { return }
        Task {
            do {
                try await action(item)
                if launch?.process === item.process, let source { resolve(source) }
            } catch {
                guard launch?.process === item.process else { return }
                if let source { reportInline(error, source: source) } else { report(error) }
            }
        }
    }

    func setMode(_ value: Mode) {
        perform(.mode) { item in
            try await item.api.changeMode(value)
            if self.launch?.process === item.process { self.mode = value }
        }
    }

    func setAlwaysFindProcess(_ enabled: Bool) {
        guard !busy, enabled != alwaysFindProcess else { return }
        processLookupError = nil
        job(L10n.t("settings.processLookup.title")) {
            if let item = self.launch, item.audit.profileProcessMode == nil {
                do {
                    try await item.api.setAlwaysFindProcess(enabled)
                    guard self.launch?.process === item.process else { return }
                } catch {
                    self.processLookupError = L10n.t("settings.processLookup.failed")
                    return
                }
            }
            self.processDefaults.set(enabled, forKey: "alwaysFindProcess")
            self.alwaysFindProcess = enabled
        }
    }

    func setLogLevel(_ value: LogLevel) {
        perform(.logs) { item in
            try await item.api.changeLogLevel(value)
            if self.launch?.process === item.process {
                self.logLevel = value
                self.toast(L10n.t("client.logLevelToast", value.title))
            }
        }
    }

    func disconnectAllConnections() {
        guard let item = launch, running, !busy else { return }
        job(L10n.t("client.disconnectAllJob")) {
            try await item.api.disconnectAll()
            self.toast(L10n.t("client.disconnectAllToast"))
        }
    }

    func select(_ group: String, _ name: String) {
        guard let item = launch, running, !busy, proxies[group]?.type == "Selector",
            switchingGroups.insert(group).inserted
        else { return }
        Task {
            defer { if launch?.process === item.process { switchingGroups.remove(group) } }
            do {
                try await item.api.select(group: group, name: name)
                guard launch?.process === item.process else { return }
                delays[group] = nil
                failures[group] = nil
                try await refresh(item)
                guard launch?.process === item.process else { return }
                guard proxies[group]?.now == name else { throw Problem(L10n.t("common.operationFailed")) }
                if !builtIn && library.trial == nil {
                    var db = library
                    var choices = db.remembered(active)
                    choices[group] = name
                    db.remember(choices, for: active)
                    try persist(db)
                }
                resolve(.selection(group))
                toast("\(group)  →  \(name)")
            } catch {
                guard launch?.process === item.process else { return }
                markUnconfirmed(group, requested: name, error: error)
            }
        }
    }

    func markUnconfirmed(_ group: String, requested: String, error: Error) {
        // A read started before the failed change cannot confirm the new state.
        appliedRequest = max(appliedRequest, proxyRequest)
        unconfirmedGroups.insert(group)
        reportInline(error, source: .selection(group), message: L10n.t("feedback.route", requested))
    }

    func recheckSelection(_ issue: InlineIssue) {
        guard case .selection(let group) = issue.source, let item = launch, running, !busy,
            switchingGroups.insert(group).inserted
        else { return }
        Task {
            defer { if launch?.process === item.process { switchingGroups.remove(group) } }
            do { try await refresh(item) } catch {
                if launch?.process === item.process, unconfirmedGroups.contains(group) {
                    reportInline(error, source: issue.source, message: issue.text)
                }
            }
        }
    }

    func test(_ name: String) {
        guard running, !busy, !testing.contains(name) else { return }
        let generation = testGeneration
        let target = probeTarget
        testing.insert(name)
        perform { item in
            let result = await item.api.measure(name, target: target)
            guard self.launch?.process === item.process, generation == self.testGeneration else { return }
            self.record(result, for: name)
            self.testing.remove(name)
        }
    }

    private var batchNames = Set<String>()
    func cancelBatch() {
        batch?.cancel()
        batch = nil
        testing.subtract(batchNames)
        batchNames = []
    }
    func benchmark(_ names: [String]) {
        guard let item = launch, running else { return }
        let target = probeTarget
        runBatch(names) { name in await item.api.measure(name, target: target) }
    }

    func runBatch(
        _ names: [String], measure: @escaping @Sendable (String) async -> Result<Int, ProbeFailure>
    ) {
        guard batch == nil else { return }
        let targets = Set(names).subtracting(testing).subtracting(["REJECT", "REJECT-DROP"])
        let generation = testGeneration
        batchNames = targets
        testing.formUnion(targets)
        batch = Task {
            await withTaskGroup(of: (String, Result<Int, ProbeFailure>).self) { group in
                var pending = targets.makeIterator()
                func schedule(_ name: String) {
                    group.addTask { (name, await measure(name)) }
                }
                for _ in 0..<5 { if let name = pending.next() { schedule(name) } }
                for await (name, time) in group {
                    guard !Task.isCancelled, generation == testGeneration else { return }
                    record(time, for: name)
                    testing.remove(name)
                    batchNames.remove(name)
                    if let next = pending.next() { schedule(next) }
                }
            }
            if !Task.isCancelled {
                batch = nil
                toast(L10n.t("client.benchmarkDoneToast"))
            }
        }
    }

    func diagnose() {
        guard builtIn, probe == nil, !busy else { return }
        if !running {
            job(L10n.t("client.startDirectCoreJob")) {
                try await self.start()
                self.beginProbe()
            }
        } else {
            beginProbe()
        }
    }
    private func beginProbe() {
        reportCard = nil
        network.showCore = true
        probe = Task {
            do {
                let result = try await Loopback.run(port: port) { flow in
                    await MainActor.run { if !Task.isCancelled { self.probeFlow = flow } }
                }
                try Task.checkCancellation()
                reportCard = result
                append(L10n.t("count.loopbackBytes", result.bytes))
                toast(L10n.t("client.loopbackPassedToast"))
            } catch { if !Task.isCancelled { report(error) } }
            if !Task.isCancelled {
                probe = nil
                probeFlow = nil
            }
        }
    }

    func disconnect(_ id: String) { perform(.connection) { try await $0.api.disconnect(id) } }
}

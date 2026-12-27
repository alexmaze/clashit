import ClashCore
import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable, Identifiable {
    case home = "概览"
    case connections = "请求查看器"
    case usage = "流量统计"
    case nodes = "策略组"
    case rules = "分流规则"
    case profiles = "配置文件"
    case tools = "网络诊断"
    case logs = "事件日志"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .home: "waveform.path.ecg"
        case .connections: "arrow.left.arrow.right"
        case .usage: "chart.bar"
        case .nodes: "point.3.connected.trianglepath.dotted"
        case .rules: "arrow.triangle.branch"
        case .profiles: "doc.text"
        case .tools: "magnifyingglass"
        case .logs: "terminal"
        }
    }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let text: String
    let level: String
    init(_ line: String) {
        let redacted = line.replacingOccurrences(
            of: #"https?://[^\s"']+"#, with: "[URL]", options: .regularExpression)
        level =
            redacted.contains("level=error") || redacted.contains("level=fatal")
            ? "错误"
            : redacted.contains("level=warning")
                ? "警告"
                : redacted.contains("level=debug") ? "调试" : "信息"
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
    private var pollingEnabled = false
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
    var mainWindowVisible = false {
        didSet {
            updateNetworkPolling()
            applyDockVisibility()
        }
    }
    var menuPopoverVisible = false {
        didSet { updateNetworkPolling() }
    }
    var settingsVisible = false {
        didSet { applyDockVisibility() }
    }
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
    var probe: Task<Void, Never>?
    private var probeFlow: Loopback.Flow?
    var batch: Task<Void, Never>?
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
    }() {
        didSet {
            let clamped = min(65535, max(1024, port))
            if clamped != port {
                port = clamped
                return
            }
            UserDefaults.standard.set(port, forKey: "port")
        }
    }
    var page: Page = .home
    var compactSidebar = UserDefaults.standard.bool(forKey: "compactSidebar") {
        didSet { UserDefaults.standard.set(compactSidebar, forKey: "compactSidebar") }
    }
    var appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            applySystemAppearance()
        }
    }
    private(set) var groups: [Proxy] = []
    private(set) var outlet = Outlet(mode: .rule, rules: [], proxies: [:], fallback: nil)
    private(set) var landscape: Landscape = .summit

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
        groups = nextGroups
        outlet = nextOutlet
        landscape = Landscape(node: nextOutlet.destination)
    }

    func updateNetworkPolling() {
        network.setPolling(mainWindowVisible || menuPopoverVisible || showRate)
    }
    var filter = ""
    var search: String {
        get { page == .connections ? connectionQuery : filter }
        set { if page == .connections { connectionQuery = newValue } else { filter = newValue } }
    }
    var usageDimension: TrafficDimension = .host
    var message: String?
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
    var review: Profile?
    var recoveryProblem: String?
    var hasUnselectedProfiles: Bool { library.current == nil && (!profiles.isEmpty || !library.pending.isEmpty) }
    func loadPreview() {
        let source = active
        previewLoading = true
        offline = nil
        Task {
            let result = await Task.detached { try? OfflineProfile(source) }.value
            if active.id == source.id, active.yaml == source.yaml, active.overrides == source.overrides {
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
    var palette = false
    var ruleTarget: String?
    var composer: Profile?
    var connectionQuery = ""
    var includeRecent = false
    var state: String {
        if let operation { return operation }
        if proxyEnabled && !running { return "请恢复系统代理" }
        return running ? "运行中" : "已停止"
    }

    init(
        directory: URL = URL.applicationSupportDirectory.appendingPathComponent("Clashit", isDirectory: true),
        storage: ProfileStore? = nil, localPort: Int? = nil, kernelStore: KernelStore? = nil,
        updater: KernelUpdater = KernelUpdater(), backgroundUpdates: Bool = false
    ) {
        self.directory = directory
        self.updater = updater
        appUpdate = AppUpdateState(directory: directory)
        kernel = KernelManager(store: kernelStore ?? .application(directory: directory),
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
            Engine.removeAbandonedRuntimeFiles(in: directory, known: library.revisions)
            if library.trial != nil {
                var state = library
                state.abort("上次验证中断，未提交。", warning: "上次切换中断。请核对系统代理和 TUN，再重新验证已提交版本。")
                try persist(state)
            }
            if hasUnselectedProfiles || library.warning != nil { page = .profiles }
            loadPreview()
            if proxyEnabled { message = "上次退出时系统代理未恢复。请先关闭「系统代理」来恢复原有设置。" }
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
        toast("已复制到剪贴板")
    }

    func report(_ error: Error) {
        message = error is URLError ? "网络请求未完成，请检查网络后重试。" : error.localizedDescription
        append("level=error msg=\"\(message ?? "操作失败")\"")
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
                append("level=info msg=\"主网络接口已切换：\(previousName) → \(currentName)\"")
                if proxyEnabled && running && !busy {
                    toast("网络已切换至 \(network.adapter.label)，如代理未生效请重新开关系统代理")
                }
            }
        }
    }

    func toggle() {
        guard !busy else { return }
        if running {
            if tunnel.active {
                job("正在停止") { try await self.stopAsync() }
            } else {
                do { try stop() } catch { report(error) }
            }
        } else {
            job("正在启动") { try await self.startRequested() }
        }
    }

    func start(tunnelHandle: FileHandle? = nil) async throws {
        guard canSave, !hasUnselectedProfiles || trialProfile != nil else {
            page = .profiles
            throw Problem("还没有已选定的可用配置，请先审查并验证。")
        }
        guard !proxyEnabled else { throw Problem("请先关闭系统代理，恢复之前的网络设置。") }
        if let host = probeTarget.url.host {
            let audit = try Configuration.audit(active, port: port, tunnel: tunnelHandle != nil)
            try audit.requireReady()
            try await audit.checkExternalResolvers(host)
        }
        _ = try Engine.freePort(port)
        let item = try await prepare(active, tunnelHandle: tunnelHandle)
        launch = item
        do {
            version = try await item.start()
            try await synchronize(item)
            if trialProfile == nil, let id = active.revision, let proof = library.evidence[id],
                let name = proof.mode, let preferred = Mode(rawValue: name)
            {
                if mode != preferred {
                    try await item.api.changeMode(preferred)
                    try await synchronize(item)
                }
            }
            started = Date()
            ledger = Ledger()
            network.core = Meter()
            if kernel.state.trial == nil { startMonitor(item) }
        } catch {
            forceStop()
            throw error
        }
    }

    func stopAsync() async throws {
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
        tunnel.release()
        monitor?.cancel()
        monitor = nil
        probe?.cancel()
        probe = nil
        probeFlow = nil
        kernelChoice = false
        resetTests()
        launch?.stop()
        history.flush()
        launch = nil
        version = ""
        started = nil
        stats = nil
        network.showCore = false
        network.core = Meter()
        reportCard = nil
        proxies = [:]
        rules = []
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
                guard item.process.isRunning else { throw Problem("Mihomo 意外退出。") }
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
                if tick % 4 == 0 && page == .rules && mainWindowVisible && !busy { await updateRules(item) }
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
        if let result = try? await item.api.rules(), launch?.process === item.process { rules = result }
    }

    func refresh(_ item: Engine.Launch) async throws {
        let result = try await item.api.proxies()
        if item.process === launch?.process { proxies = result }
    }

    func perform(_ action: @escaping @MainActor (Engine.Launch) async throws -> Void) {
        guard !busy, running, let item = launch else { return }
        Task {
            do { try await action(item) } catch { if launch?.process === item.process { report(error) } }
        }
    }

    func setMode(_ value: Mode) {
        perform { item in
            try await item.api.changeMode(value)
            if self.launch?.process === item.process { self.mode = value }
        }
    }

    func setLogLevel(_ value: LogLevel) {
        perform { item in
            try await item.api.changeLogLevel(value)
            if self.launch?.process === item.process {
                self.logLevel = value
                self.toast("日志级别已设为「\(value.title)」")
            }
        }
    }

    func disconnectAllConnections() {
        guard let item = launch, running, !busy else { return }
        job("断开全部连接") {
            try await item.api.disconnectAll()
            self.toast("已断开全部活动连接")
        }
    }

    func select(_ group: String, _ name: String) {
        perform { item in
            try await item.api.select(group: group, name: name)
            if self.launch?.process === item.process {
                self.delays[group] = nil
                self.failures[group] = nil
            }
            try await self.refresh(item)
            if self.launch?.process === item.process { self.toast("\(group)  →  \(name)") }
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
        guard let item = launch, running, batch == nil else { return }
        let targets = Set(names).subtracting(testing).subtracting(["REJECT", "REJECT-DROP"])
        let target = probeTarget
        let generation = testGeneration
        batchNames = targets
        testing.formUnion(targets)
        batch = Task {
            await withTaskGroup(of: (String, Result<Int, ProbeFailure>).self) { group in
                var pending = targets.makeIterator()
                func schedule(_ name: String) {
                    group.addTask { (name, await item.api.measure(name, target: target)) }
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
                toast("测速完成")
            }
        }
    }

    func diagnose() {
        guard builtIn, probe == nil, !busy else { return }
        if !running {
            job("启动直连内核") {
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
                append("本机 HTTP CONNECT 验证通过，双向 \(result.bytes) 字节。")
                toast("回环验证通过 · 双向传输正常")
            } catch { if !Task.isCancelled { report(error) } }
            if !Task.isCancelled {
                probe = nil
                probeFlow = nil
            }
        }
    }

    func disconnect(_ id: String) { perform { try await $0.api.disconnect(id) } }
}

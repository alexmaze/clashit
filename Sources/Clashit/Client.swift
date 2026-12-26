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
            ? "错误" : redacted.contains("level=warning") ? "警告" : "信息"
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
    init() {
        Task { [weak self] in
            while !Task.isCancelled {
                let snapshot = await Task.detached(priority: .utility) { Adapter.current() }.value
                guard let self else { return }
                if adapter.name != snapshot.name { meter = Meter() }
                adapter = snapshot
                meter.record(time: Date(), down: snapshot.received, up: snapshot.sent)
                try? await Task.sleep(for: .seconds(1))
            }
        }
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
    var showRate = UserDefaults.standard.bool(forKey: "showRate") {
        didSet { UserDefaults.standard.set(showRate, forKey: "showRate") }
    }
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
    var port = UserDefaults.standard.object(forKey: "port") as? Int ?? ((try? Engine.freePort(7890)) ?? 17890) {
        didSet { UserDefaults.standard.set(port, forKey: "port") }
    }
    var page: Page = .home
    var compactSidebar = UserDefaults.standard.bool(forKey: "compactSidebar") {
        didSet { UserDefaults.standard.set(compactSidebar, forKey: "compactSidebar") }
    }
    var appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "appearance") }
    }
    var outlet: Outlet {
        Outlet(
            mode: mode, rules: rules, proxies: proxies, fallback: groups.first(where: { $0.name != "GLOBAL" })?.name
        )
    }
    var landscape: Landscape { Landscape(node: outlet.destination) }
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
    var mode: Mode = .rule
    var proxies = [String: Proxy]()
    var stats: Statistics?
    var rules = [RouteRule]()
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
    var groups: [Proxy] {
        proxies.values.filter { $0.all != nil && $0.hidden != true }.sorted { a, b in
            if a.name == b.name { return false }
            if a.name == "GLOBAL" { return mode == .global }
            if b.name == "GLOBAL" { return mode != .global }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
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
        kernel = KernelManager(store: kernelStore ?? .application(directory: directory),
            legacyPath: UserDefaults.standard.string(forKey: "binary"))
        history = HistoryStore(directory: directory)
        store = storage ?? ProfileStore(directory: directory)
        if let localPort { port = localPort }
        proxy = SystemProxy(directory: directory)
        do {
            try Engine.directory(directory)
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
        if backgroundUpdates { checkKernel() }
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                self.history.prune()
                self.checkSubscriptions()
                if backgroundUpdates { self.checkKernel() }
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

    func toggle() {
        guard !busy else { return }
        if running {
            do { try stop() } catch { report(error) }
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
            } else if launch?.process.isRunning == true && running {
                do { try proxy.enable(port: port) } catch {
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
        let result = try await (mode, proxies, rules)
        guard item.process === launch?.process else { throw CancellationError() }
        self.mode = result.0
        self.proxies = result.1
        self.rules = result.2 ?? []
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
                if tick % 4 == 0 && page == .rules && !busy { await updateRules(item) }
                errors = 0
            } catch {
                if Task.isCancelled || launch?.process !== item.process { return }
                if !busy { errors += 1 }
                if !item.process.isRunning || errors >= 3 {
                    do {
                        try stop()
                        report(error)
                    } catch {
                        forceStop()
                        report(error)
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

    func select(_ group: String, _ name: String) {
        perform { item in
            try await item.api.select(group: group, name: name)
            if self.launch?.process === item.process { self.resetTests() }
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

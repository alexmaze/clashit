import AppKit
import ClashCore
import Foundation
import ServiceManagement

enum TakeoverMode: String, CaseIterable {
    case none
    case proxy
    case tun

    var title: String {
        switch self {
        case .none: "仅内核代理"
        case .proxy: "系统代理"
        case .tun: "TUN 智能接管"
        }
    }
}

@MainActor @Observable final class LaunchAtLogin {
    var status: SMAppService.Status = SMAppService.mainApp.status
    var error: String?

    var enabled: Bool { status == .enabled }
    var requiresApproval: Bool { status == .requiresApproval }

    var summary: String {
        switch status {
        case .enabled: "已开启"
        case .requiresApproval: "等待系统批准"
        case .notRegistered, .notFound: "未开启"
        @unknown default: "未知状态"
        }
    }

    func refresh() {
        status = SMAppService.mainApp.status
        if status == .enabled { error = nil }
    }

    func setEnabled(_ enable: Bool) {
        error = nil
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refresh()
            if enable && status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            refresh()
            self.error = error.localizedDescription
        }
    }
}

@MainActor @Observable final class AppUpdateState {
    private let updater: AppUpdater
    let currentVersionString: String
    let buildNumber: String
    let currentVersion: AppVersion?
    let repository: String
    let stagingRoot: URL
    var autoCheck: Bool {
        didSet { UserDefaults.standard.set(autoCheck, forKey: "appAutoCheck") }
    }
    var checking = false
    var progress: Double?
    var available: AppRelease?
    var staged: StagedAppUpdate?
    var confirmInstall = false
    var notice: String?
    var lastCheckedAt: Date?
    private var task: Task<Void, Never>?

    var working: Bool { checking || progress != nil }
    var isAdHocSigned: Bool { AppUpdater.teamIdentifier(of: Bundle.main.bundleURL) == nil }

    init(
        directory: URL = URL.applicationSupportDirectory.appendingPathComponent("Clashit", isDirectory: true),
        updater: AppUpdater = AppUpdater()
    ) {
        self.updater = updater
        stagingRoot = directory.appendingPathComponent("AppUpdates", isDirectory: true)
        let info = Bundle.main.infoDictionary ?? [:]
        let short = (info["CFBundleShortVersionString"] as? String) ?? "0.5.0"
        currentVersionString = short
        buildNumber = (info["CFBundleVersion"] as? String) ?? "11"
        currentVersion = AppVersion(short)
        let bundledRepo = (info["ClashitReleaseRepository"] as? String) ?? ""
        repository = AppUpdater.validatedRepository(bundledRepo) ?? AppUpdater.defaultRepository
        autoCheck = UserDefaults.standard.object(forKey: "appAutoCheck") as? Bool ?? true
        if let ts = UserDefaults.standard.object(forKey: "appLastCheckedAt") as? TimeInterval {
            lastCheckedAt = Date(timeIntervalSince1970: ts)
        }
    }

    func cleanupUnusedStaging() {
        AppUpdater.cleanupOldStaging(in: stagingRoot, keeping: staged?.directory)
    }

    func due(at now: Date = .now) -> Bool {
        guard autoCheck else { return false }
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= 86400
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    func discardStaged() {
        if let dir = staged?.directory {
            try? FileManager.default.removeItem(at: dir)
        }
        staged = nil
        confirmInstall = false
    }

    func check(force: Bool = false, now: Date = .now) {
        guard !working else { return }
        guard force || due(at: now) else { return }
        checking = true
        if force { notice = nil }
        task?.cancel()
        task = Task {
            defer {
                checking = false
                task = nil
            }
            do {
                let release = try await updater.latest(repository: repository)
                try Task.checkCancellation()
                lastCheckedAt = now
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "appLastCheckedAt")
                if let current = currentVersion, release.version > current {
                    if staged?.release.version != release.version { discardStaged() }
                    available = release
                    notice = "发现新版本 Clashit \(release.version)"
                } else {
                    available = nil
                    discardStaged()
                    if force { notice = "当前已是最新正式版（\(currentVersionString)）。" }
                }
            } catch {
                if !Task.isCancelled && force {
                    notice = error.localizedDescription
                }
            }
        }
    }

    func download(onReady: @escaping @MainActor () -> Void) {
        guard let release = available, !working else { return }
        guard release.asset != nil else {
            notice = "当前发布未提供 \(AppUpdater.arch) 安装包，请前往发布页手动下载。"
            return
        }
        discardStaged()
        progress = 0
        notice = nil
        let expectedTeam = AppUpdater.teamIdentifier(of: Bundle.main.bundleURL)
        let root = stagingRoot
        let updater = self.updater
        task?.cancel()
        task = Task { [weak self] in
            defer {
                self?.progress = nil
                self?.task = nil
            }
            do {
                let result = try await updater.downloadAndVerify(
                    release, stagingRoot: root, expectedTeamID: expectedTeam
                ) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, let previous = self.progress else { return }
                        self.progress = max(previous, fraction)
                    }
                }
                try Task.checkCancellation()
                guard let self else { return }
                self.staged = result
                self.notice = "Clashit \(release.version) 已通过 SHA-256 与签名校验。"
                onReady()
            } catch {
                self?.notice = Task.isCancelled ? "已取消下载应用更新。" : error.localizedDescription
            }
        }
    }

    static func canReplaceBundle(at url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        guard url.pathExtension == "app",
            !path.contains("/AppTranslocation/"),
            !path.hasPrefix("/Volumes/")
        else { return false }
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        return fm.isWritableFile(atPath: parent.path) && fm.isWritableFile(atPath: path)
    }

    static func spawnReplacer(pid: Int32, targetApp: URL, stagedApp: URL, stagingDirectory: URL) throws {
        let script = """
            pid="$1"
            target="$2"
            staged="$3"
            work="$4"
            backup="${target}.clashit-backup-$$"
            i=0
            while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do
                sleep 0.1
                i=$((i + 1))
            done
            if kill -0 "$pid" 2>/dev/null; then
                exit 1
            fi
            if /bin/mv "$target" "$backup"; then
                if /bin/mv "$staged" "$target"; then
                    /bin/rm -rf "$backup" "$work"
                    /usr/bin/open -n "$target"
                    exit 0
                else
                    /bin/mv "$backup" "$target" 2>/dev/null || true
                    exit 1
                fi
            fi
            exit 1
            """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c", script, "ClashitUpdater",
            String(pid), targetApp.path, stagedApp.path, stagingDirectory.path,
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }
}

extension Client {
    func applySystemAppearance() {
        guard NSApp != nil else { return }
        NSApp.appearance = appearance.nsAppearance
    }

    func applyDockVisibility() {
        guard NSApp != nil else { return }
        let shouldHide = hideDockWhenClosed && !mainWindowVisible && !settingsVisible
        let desired: NSApplication.ActivationPolicy = shouldHide ? .accessory : .regular
        if NSApp.activationPolicy() != desired {
            NSApp.setActivationPolicy(desired)
        }
    }

    func ensureRegularActivationPolicy() {
        guard NSApp != nil else { return }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    func downloadAppUpdate() {
        guard !busy else { return }
        appUpdate.download { [weak self] in
            guard let self else { return }
            if self.settingsVisible {
                self.appUpdate.confirmInstall = true
            } else {
                self.toast("Clashit \(self.appUpdate.staged?.release.version.description ?? "") 已校验就绪，请在设置中重启更新")
            }
        }
    }

    func installStagedAppUpdate() {
        guard let staged = appUpdate.staged, !busy else { return }
        let bundleURL = Bundle.main.bundleURL
        guard AppUpdateState.canReplaceBundle(at: bundleURL) else {
            let revealTarget = copyVerifiedArchiveForManualInstall(staged) ?? staged.archiveURL
            NSWorkspace.shared.activateFileViewerSelecting([revealTarget])
            appUpdate.notice = "当前运行目录不可直接替换，已在 Finder 中定位已校验安装包，请手动拖入「应用程序」。"
            toast("已在 Finder 中显示已校验安装包")
            return
        }
        job("正在准备更新并重启") {
            self.kernelTask?.cancel()
            try await self.stopAsync()
            AppUpdater.cleanupOldStaging(in: self.appUpdate.stagingRoot, keeping: staged.directory)
            try AppUpdateState.spawnReplacer(
                pid: getpid(),
                targetApp: bundleURL,
                stagedApp: staged.appURL,
                stagingDirectory: staged.directory
            )
            self.installingAppUpdate = true
            NSApp.terminate(nil)
        }
    }

    private func copyVerifiedArchiveForManualInstall(_ staged: StagedAppUpdate) -> URL? {
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            return nil
        }
        let target = downloads.appendingPathComponent(staged.archiveURL.lastPathComponent)
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.copyItem(at: staged.archiveURL, to: target)
            return target
        } catch {
            return nil
        }
    }

    func performAutoStartIfConfigured() {
        guard autoStartOnLaunch, !running, !busy else { return }
        guard canSave, !hasUnselectedProfiles, !proxy.hasBackup,
            library.trial == nil, library.warning == nil, kernel.state.trial == nil
        else {
            append("level=warning msg=\"检测到上次存在未恢复状态或待审查配置，已跳过启动自动拉起。\"")
            return
        }
        let target = lastTakeover
        job("启动自动恢复") {
            try await self.startRequested()
            switch target {
            case .none:
                break
            case .proxy:
                try self.proxy.enable(port: self.port, bypass: self.proxyBypassList)
                self.proxyEnabled = self.proxy.hasBackup
            case .tun:
                self.tunnel.refresh()
                if self.tunnel.status == .enabled {
                    try await self.startTunnel()
                } else {
                    self.append("level=warning msg=\"TUN 辅助服务未就绪，本次仅启动内核。\"")
                }
            }
        }
    }
}

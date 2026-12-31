import AppKit
import ClashCore
import ClashL10n
import Foundation
import ServiceManagement

enum TakeoverMode: String, CaseIterable {
    case none
    case proxy
    case tun

    var title: String {
        switch self {
        case .none: L10n.t("takeover.none")
        case .proxy: L10n.t("takeover.proxy")
        case .tun: L10n.t("takeover.tun")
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
        case .enabled: L10n.t("settings.startup.status.enabled")
        case .requiresApproval: L10n.t("settings.startup.status.requiresApproval")
        case .notRegistered, .notFound: L10n.t("settings.startup.status.notRegistered")
        @unknown default: L10n.t("settings.startup.status.unknown")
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
    private var nextAttempt = Date.distantPast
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
        let short = (info["CFBundleShortVersionString"] as? String) ?? "0.10.1"
        currentVersionString = short
        buildNumber = (info["CFBundleVersion"] as? String) ?? "23"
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
        guard autoCheck, now >= nextAttempt else { return false }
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
        nextAttempt = now.addingTimeInterval(3600)
        if force { notice = nil }
        task?.cancel()
        task = Task {
            defer {
                checking = false
                task = nil
            }
            do {
                let release = try await updater.latest(repository: repository, currentVersion: currentVersion)
                try Task.checkCancellation()
                lastCheckedAt = now
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "appLastCheckedAt")
                if let current = currentVersion, release.version > current {
                    if staged?.release.version != release.version { discardStaged() }
                    available = release
                    notice = L10n.t("appUpdate.notice.found", release.version.description)
                } else {
                    available = nil
                    discardStaged()
                    if force { notice = L10n.t("appUpdate.notice.upToDate", currentVersionString) }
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
            notice = L10n.t("appUpdate.notice.noArchAsset", AppUpdater.arch)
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
                self.notice = L10n.t("appUpdate.notice.verified", release.version.description)
                onReady()
            } catch {
                self?.notice = Task.isCancelled ? L10n.t("appUpdate.notice.cancelled") : error.localizedDescription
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
        let shouldHide = hideDockWhenClosed && mainWindow == nil && !settingsVisible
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

    func markSettingsOpened(window: NSWindow? = nil) {
        if let window { settingsWindow = window }
        settingsVisible = true
    }

    func markSettingsClosed() {
        settingsVisible = false
        kernelChoice = false
        appUpdate.confirmInstall = false
    }

    func bringSettingsToFront() {
        guard NSApp != nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        guard let window = settingsWindow, window.isVisible || window.isMiniaturized else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func revealSettings(using openWindow: () -> Void) {
        let wasAccessory = NSApp != nil && NSApp.activationPolicy() != .regular
        ensureRegularActivationPolicy()
        openWindow()
        bringSettingsToFront()
        DispatchQueue.main.async { [weak self] in
            self?.bringSettingsToFront()
        }
        if wasAccessory {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
                guard let self, self.settingsVisible || self.settingsWindow?.isVisible == true else { return }
                self.bringSettingsToFront()
            }
        }
    }

    func downloadAppUpdate() {
        guard !busy else { return }
        appUpdate.download { [weak self] in
            guard let self else { return }
            if self.settingsVisible {
                self.appUpdate.confirmInstall = true
            } else {
                self.toast(
                    L10n.t("appUpdate.toast.readyInSettings", self.appUpdate.staged?.release.version.description ?? ""))
            }
        }
    }

    func installStagedAppUpdate() {
        guard let staged = appUpdate.staged, !busy else { return }
        let bundleURL = Bundle.main.bundleURL
        guard AppUpdateState.canReplaceBundle(at: bundleURL) else {
            let revealTarget = copyVerifiedArchiveForManualInstall(staged) ?? staged.archiveURL
            NSWorkspace.shared.activateFileViewerSelecting([revealTarget])
            appUpdate.notice = L10n.t("appUpdate.notice.manualInstall")
            toast(L10n.t("appUpdate.toast.revealedInFinder"))
            return
        }
        job(L10n.t("appUpdate.job.preparing")) {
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
            append("level=warning msg=\"\(L10n.t("client.autoStartSkippedLog"))\"")
            return
        }
        let target = lastTakeover
        job(L10n.t("client.autoStartJob")) {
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
                    self.append("level=warning msg=\"\(L10n.t("client.autoStartTunNotReadyLog"))\"")
                }
            }
        }
    }
}

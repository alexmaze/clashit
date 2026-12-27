import AppKit
import Foundation
import SystemConfiguration

private final class DynamicStoreBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    private var pending: DispatchWorkItem?
    private let queue = DispatchQueue(label: "app.clashit.macos.network-monitor", qos: .utility)
    private var store: SCDynamicStore?

    init(onChange: @escaping @Sendable () -> Void) {
        handler = onChange
        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            let box = Unmanaged<DynamicStoreBox>.fromOpaque(info).takeUnretainedValue()
            box.schedule()
        }
        if let created = SCDynamicStoreCreate(nil, "Clashit.NetworkMonitor" as CFString, callback, &context) {
            let keys = [
                "State:/Network/Global/IPv4",
                "State:/Network/Global/IPv6",
                "State:/Network/Global/DNS",
            ] as CFArray
            SCDynamicStoreSetNotificationKeys(created, keys, nil)
            SCDynamicStoreSetDispatchQueue(created, queue)
            store = created
        }
    }

    private func schedule() {
        queue.async { [self] in
            pending?.cancel()
            let item = DispatchWorkItem { [self] in
                let action = lock.withLock { handler }
                action?()
            }
            pending = item
            queue.asyncAfter(deadline: .now() + 0.3, execute: item)
        }
    }

    func stop() {
        lock.withLock { handler = nil }
        if let store {
            SCDynamicStoreSetDispatchQueue(store, nil)
            self.store = nil
        }
        queue.sync {
            pending?.cancel()
            pending = nil
        }
    }

    deinit {
        stop()
    }
}

/// Observes macOS sleep/wake and primary network changes so the client can pause
/// error accounting across sleep and refresh adapter / proxy state immediately.
@MainActor final class LifecycleMonitor {
    private var observers = [NSObjectProtocol]()
    private var networkBox: DynamicStoreBox?

    init(
        onWillSleep: @escaping @MainActor () -> Void,
        onDidWake: @escaping @MainActor () -> Void,
        onNetworkChange: @escaping @MainActor () -> Void
    ) {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in onWillSleep() }
            })
        observers.append(
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in onDidWake() }
            })
        networkBox = DynamicStoreBox {
            Task { @MainActor in onNetworkChange() }
        }
    }

    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
        observers.removeAll()
        networkBox?.stop()
        networkBox = nil
    }
}

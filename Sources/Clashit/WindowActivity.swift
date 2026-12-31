import SwiftUI

// SwiftUI can keep a closed Window or MenuBarExtra in its view graph.
// Keep the observer mounted even while live content is suspended.
private struct LiveUpdatesKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var liveUpdates: Bool {
        get { self[LiveUpdatesKey.self] }
        set { self[LiveUpdatesKey.self] = newValue }
    }
}

struct LiveWindow: ViewModifier {
    let client: Client
    let surface: WindowActivity.Surface

    func body(content: Content) -> some View {
        let active = surface == .main ? client.mainWindowActive : client.menuPopoverVisible
        content
            .environment(\.liveUpdates, active)
            .background(WindowActivity(client: client, surface: surface).allowsHitTesting(false))
    }
}

struct WindowActivity: NSViewRepresentable {
    let client: Client
    let surface: Surface
    enum Surface { case main, menu }

    final class Anchor: NSView {
        weak var client: Client?
        var surface: Surface = .main
        private let id = UUID()
        private var pending: Task<Void, Never>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                if surface == .main { client?.mainWindow = window }
                for name in [
                    NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                    NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                    NSWindow.willCloseNotification,
                ] {
                    center.addObserver(self, selector: #selector(changed), name: name, object: window)
                }
            }
            scheduleUpdate()
        }

        @objc private func changed(_ notification: Notification) {
            // SwiftUI may reuse the same view and window across close/reopen.
            if surface == .main, let window = notification.object as? NSWindow {
                if notification.name == NSWindow.willCloseNotification, client?.mainWindow === window {
                    client?.mainWindow = nil
                } else if notification.name == NSWindow.didBecomeKeyNotification {
                    client?.mainWindow = window
                }
            }
            scheduleUpdate()
        }

        // Let AppKit finish ordering the window and coalesce notifications.
        private func scheduleUpdate() {
            pending?.cancel()
            pending = Task { @MainActor [weak self, weak client, id, surface] in
                guard !Task.isCancelled else { return }
                let active =
                    self?.window.map {
                        $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
                    } ?? false
                client?.setWindowActivity(active ? surface : nil, id: id)
            }
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            pending?.cancel()
            Task { @MainActor [weak client, id] in client?.setWindowActivity(nil, id: id) }
            client = nil
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.client = client
        view.surface = surface
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {}

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.detach()
    }
}

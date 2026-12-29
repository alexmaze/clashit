import ClashCore
import SwiftUI
import Testing

@testable import Clashit

@MainActor @Test func pollingTracksWindowsAndMenuBarRateIndependently() throws {
    _ = NSApplication.shared
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let oldRate = UserDefaults.standard.object(forKey: "showRate")
    let client = Client(directory: dir)
    defer {
        client.network.setPolling(false)
        UserDefaults.standard.set(oldRate, forKey: "showRate")
        try? FileManager.default.removeItem(at: dir)
    }
    let main = UUID()
    let menu = UUID()
    let replacement = UUID()
    client.showRate = false
    #expect(!client.network.pollingEnabled)
    client.setWindowActivity(.main, id: main)
    #expect(client.network.pollingEnabled && client.mainWindowActive)
    client.setWindowActivity(.menu, id: menu)
    client.setWindowActivity(nil, id: main)
    #expect(!client.mainWindowActive && client.menuPopoverVisible && client.network.pollingEnabled)
    client.setWindowActivity(.menu, id: replacement)
    client.setWindowActivity(nil, id: menu)
    #expect(client.menuPopoverVisible)
    client.setWindowActivity(nil, id: replacement)
    #expect(!client.menuPopoverVisible && !client.network.pollingEnabled)
    client.showRate = true
    #expect(client.network.pollingEnabled && !client.mainWindowActive)
    client.showRate = false
    #expect(!client.network.pollingEnabled)
}

@MainActor @Test func hiddenConnectionsResumeWithCurrentRows() async throws {
    _ = NSApplication.shared
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    client.started = Date()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 960, height: 660),
        styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    func record(_ count: Int) throws {
        let rows = (0..<count).map { i -> [String: Any] in
            ["id": "test-\(i)", "metadata": ["host": "test.example"], "download": 123, "upload": 0]
        }
        let data = try JSONSerialization.data(
            withJSONObject: ["downloadTotal": 123 * count, "uploadTotal": 0, "connections": rows])
        let stats = try JSONDecoder().decode(Statistics.self, from: data)
        client.stats = stats
        client.ledger.record(stats)
    }
    func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let result = table(in: child) { return result }
        }
        return nil
    }
    func content(_ live: Bool) -> some View {
        Connections(client: client).environment(\.liveUpdates, live)
    }
    try record(2)
    let root = NSHostingView(rootView: content(true))
    window.contentView = root
    func checkRows(_ count: Int?) async throws {
        for _ in 0..<40 {
            root.layoutSubtreeIfNeeded()
            if table(in: root)?.numberOfRows == count { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(table(in: root)?.numberOfRows == count)
    }
    try await checkRows(2)
    root.rootView = content(false)
    try await checkRows(nil)
    try record(4)
    try await checkRows(nil)
    root.rootView = content(true)
    try await checkRows(4)
}

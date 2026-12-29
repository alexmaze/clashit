import ClashCore
import SwiftUI
import Testing

@testable import Clashit

@MainActor @Test func menuSizeIsStableAcrossKernelTransitions() throws {
    _ = NSApplication.shared
    let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = Client(directory: directory)
    func menuSize() -> NSSize {
        NSHostingView(rootView: MenuContent(client: client)).fittingSize
    }

    let idle = menuSize()
    #expect(idle == NSSize(width: 396, height: 340))
    client.operation = "正在启动"
    #expect(menuSize() == idle)
    client.operation = nil
    client.started = Date()
    client.proxies = try JSONDecoder().decode(
        [String: Proxy].self,
        from: Data(
            """
            {
              "默认出口":{"name":"默认出口","type":"Selector","all":["DIRECT","REJECT"],"now":"DIRECT"},
              "GLOBAL":{"name":"GLOBAL","type":"Selector","all":["默认出口","DIRECT"],"now":"默认出口"}
            }
            """.utf8))
    #expect(menuSize() == idle)
    try client.preview([.local, Profile(name: String(repeating: "配置", count: 20), yaml: Profile.example)])
    client.message = String(repeating: "测试错误", count: 20)
    #expect(menuSize() == idle)
    client.message = nil
    try client.stop()
    #expect(menuSize() == idle)
}

@MainActor @Test func settingsWindowLifecycleAndReveal() throws {
    _ = NSApplication.shared
    let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = Client(directory: directory)

    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.isRestorable = true
    window.collectionBehavior = [.fullScreenPrimary]

    let anchor = SettingsWindowAnchor.Anchor()
    anchor.client = client
    window.contentView = anchor
    anchor.attach(to: window)

    #expect(!window.isRestorable)
    #expect(!window.collectionBehavior.contains(.fullScreenPrimary))
    #expect(window.standardWindowButton(.zoomButton)?.isEnabled == false)
    #expect(client.settingsWindow === window)
    #expect(client.settingsVisible)

    client.kernelChoice = true
    client.appUpdate.confirmInstall = true
    window.close()
    #expect(!client.settingsVisible)
    #expect(!client.kernelChoice)
    #expect(!client.appUpdate.confirmInstall)

    NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    #expect(client.settingsVisible)

    var opened = 0
    client.revealSettings { opened += 1 }
    #expect(opened == 1)
}

@MainActor @Test func settingsUsesUnifiedTitlebar() async throws {
    _ = NSApplication.shared
    let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = Client(directory: directory)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 560, height: 490),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let root = NSHostingView(
        rootView: Preferences(client: client)
            .background(SettingsWindowAnchor(client: client).allowsHitTesting(false)))
    window.contentView = root
    try await Task.sleep(for: .milliseconds(100))
    root.layoutSubtreeIfNeeded()

    #expect(window.titleVisibility == .hidden)
    #expect(window.titlebarAppearsTransparent)
    #expect(window.titlebarSeparatorStyle == .none)
    #expect(window.toolbarStyle == .unified)
    #expect(window.toolbar != nil)
    #expect(window.standardWindowButton(.zoomButton)?.isEnabled == false)
    #expect(root.fittingSize.width == 560)
    let close = try #require(window.standardWindowButton(.closeButton))
    let closeFrame = close.convert(close.bounds, to: nil)
    #expect(closeFrame.minY >= window.frame.height - ChromeLayout.headerHeight)
    let point = NSPoint(x: 158, y: window.frame.height - ChromeLayout.headerHeight / 2)
    let container = try #require(root.superview)
    let hit = root.hitTest(container.convert(point, from: nil))
    #expect(hit is DragSurface.Grip)
    let tabPoint = NSPoint(x: window.frame.width - 52, y: point.y)
    let tabHit = root.hitTest(container.convert(tabPoint, from: nil))
    #expect(tabHit != nil && !(tabHit is DragSurface.Grip) && !(tabHit is NSScrollView))
}

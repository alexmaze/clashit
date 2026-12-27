import ClashCore
import ClashL10n
import SwiftUI
import Testing

@testable import Clashit

@MainActor @Test func allAccentPalettesAreOpaque() {
    for choice in Accent.allCases {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                #expect(NSColor(choice.sidebar).alphaComponent == 1)
                #expect(NSColor(choice.ink).alphaComponent == 1)
            }
        }
    }
}

// Render offscreen with test data only, without connecting to a running controller.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CLASHIT_PREVIEW_DIR"] != nil))
func previewAppearance() async throws {
    _ = NSApplication.shared
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["CLASHIT_PREVIEW_DIR"]))
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let client = Client(directory: dir)
    if let icon = NSImage(
        contentsOf: output.deletingLastPathComponent().appendingPathComponent(
            "Clashit.app/Contents/Resources/Clashit.icns"))
    {
        NSApp.applicationIconImage = icon
    }
    try client.preview([
        Profile(
            name: "本地示例",
            yaml: """
                proxy-providers: {Remote: {type: http}}
                proxy-groups:
                  - {name: 节点选择, type: select, proxies: [自动选择, DIRECT, 东京, 新加坡, 旧金山]}
                  - {name: 自动选择, type: url-test, proxies: [东京, 新加坡, 旧金山]}
                  - {name: 工作, type: select, proxies: [DIRECT], use: [Remote]}
                rules:
                  - DOMAIN-SUFFIX,example.org,工作
                  - MATCH,节点选择
                """)
    ])
    client.offline = try OfflineProfile(client.active)
    func save<V: View>(_ view: V, _ filename: String, _ size: NSSize, night: Bool) async throws {
        let root = NSHostingView(
            rootView: view.environment(\.colorScheme, night ? .dark : .light).frame(
                width: size.width, height: size.height))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        window.titleVisibility = .hidden
        window.contentView = root
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(350))
        root.layoutSubtreeIfNeeded()
        let container = root.superview ?? root
        let rep = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
        container.cacheDisplay(in: container.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: output.appendingPathComponent(filename))
    }
    let size = NSSize(width: 980, height: 680)
    let candidate = Profile(
        name: "示例订阅",
        yaml: """
            dns:
              enable: true
              listen: 0.0.0.0:7874
              nameserver: [system]
              proxy-server-nameserver: [127.0.0.1:7874]
            proxies:
              - {name: Demo, type: http, server: example.org, port: 3128}
            rules: ["MATCH,Demo"]
            """)
    try await Localization.shared.withMainLanguage(.zhHans) {
        try await save(
            ProfileReview(client: client, profile: candidate)
                .environment(\.locale, Localization.shared.locale),
            "Review.png", NSSize(width: 660, height: 620), night: true)
        client.page = .nodes
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Offline.png", size, night: true)
        client.page = .connections
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Empty.png", size, night: false)
        try await save(
            Preferences(client: client).environment(\.locale, Localization.shared.locale),
            "Appearance.png", NSSize(width: 560, height: 720), night: true)
        try await save(
            Form { KernelSettingsView(client: client) }.formStyle(.grouped)
                .environment(\.locale, Localization.shared.locale),
            "Kernel.png", NSSize(width: 560, height: 360), night: false)
        try await save(
            MenuContent(client: client).environment(\.locale, Localization.shared.locale),
            "Menu.png", NSSize(width: 396, height: 340), night: false)
    }

    try await Localization.shared.withMainLanguage(.en) {
        client.page = .home
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Overview-en.png", size, night: false)
        client.page = .nodes
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Offline-en.png", size, night: true)
        try await save(
            Preferences(client: client).environment(\.locale, Localization.shared.locale),
            "Settings-en.png", NSSize(width: 560, height: 720), night: true)
        try await save(
            MenuContent(client: client).environment(\.locale, Localization.shared.locale),
            "Menu-en.png", NSSize(width: 396, height: 340), night: false)
        try await save(
            ProfileReview(client: client, profile: candidate).environment(\.locale, Localization.shared.locale),
            "Review-en.png", NSSize(width: 660, height: 620), night: true)
    }
}

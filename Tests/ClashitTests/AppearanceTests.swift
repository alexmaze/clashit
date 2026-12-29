import ClashCore
import ClashL10n
import SwiftUI
import Testing

@testable import Clashit

@MainActor @Test func toolbarSelectionFillsTheHoverBounds() throws {
    _ = NSApplication.shared
    func render<V: View>(_ view: V) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    }

    // Use a transparent label so only the highlight and its shadow contribute pixels.
    for width: CGFloat in [24, 70] {
        let label = Color.clear.frame(width: width, height: 26)
        let selected = try render(Button(action: {}) { label }.buttonStyle(LightButtonStyle(selected: true)))
        let hover = try render(
            label.padding(.horizontal, 4).frame(minWidth: 28, minHeight: 28)
                .softSelection(false, hovered: true))
        let both = try render(
            label.padding(.horizontal, 4).frame(minWidth: 28, minHeight: 28)
                .softSelection(true, hovered: true))
        #expect(selected.size == hover.size)
        #expect(selected.size == both.size)
        let x = selected.pixelsWide / 2
        let y = selected.pixelsHigh / 2
        for (i, j) in [(0, y), (2 * x - 1, y), (x, 0), (x, 2 * y - 1)] {
            let fill = try #require(selected.colorAt(x: i, y: j))
            #expect(fill.alphaComponent > 0.95)
            #expect(try #require(hover.colorAt(x: i, y: j)).alphaComponent > 0.02)
            #expect(both.colorAt(x: i, y: j) == fill)
        }
    }
}

@MainActor @Test func allThemePalettesAreOpaque() {
    #expect(ColorTheme.allCases.count == 11)
    for choice in ColorTheme.allCases {
        let palette = choice.palette
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                for color in [
                    palette.surface, palette.rail, palette.selected, palette.text,
                    palette.accent, palette.upload,
                ] {
                    #expect(NSColor(color.color).alphaComponent == 1)
                }
            }
        }
    }
}

@MainActor @Test func legacyAccentCannotOverrideTheme() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let theme = Theme(defaults: defaults)
    #expect(theme.choice == .standard)
    for legacy in ["霁蓝", "rose"] {
        defaults.set(legacy, forKey: "accent")
        theme.choice = .dracula
        let migrated = Theme(defaults: defaults)
        #expect(migrated.choice == .dracula)
        #expect(migrated.palette.accent == ColorTheme.dracula.palette.accent)
        migrated.choice = .everforest
        #expect(migrated.palette.accent == ColorTheme.everforest.palette.accent)
        let restored = Theme(defaults: defaults)
        #expect(restored.choice == .everforest)
        #expect(restored.palette.accent == ColorTheme.everforest.palette.accent)
    }
}

@Test func connectionPlaceholdersRespectFiltersAndSnapshot() {
    var filter = ConnectionFilter()
    func state(snapshot: Bool = true, paused: Bool = false, query: String = "") -> ConnectionPlaceholder {
        ConnectionPlaceholder(hasSnapshot: snapshot, paused: paused, query: query, filter: filter)
    }
    #expect(state(snapshot: false, query: "Safari") == .loading)
    #expect(state() == .waiting)
    #expect(state(paused: true) == .paused)
    #expect(state(snapshot: false, paused: true) == .paused)
    #expect(state(query: "Safari") == .search("Safari"))
    filter.network = "tcp"
    #expect(state() == .filtered)
    #expect(state(paused: true, query: "Safari") == .search("Safari"))
    filter = ConnectionFilter()
    filter.process = "Safari"
    #expect(state() == .filtered)
    filter = ConnectionFilter()
    filter.policy = "DIRECT"
    #expect(state() == .filtered)
}

@MainActor @Test func profileMarkAndDefaultThemeShareIconColors() throws {
    let palette = ColorTheme.standard.palette
    #expect(palette.accent == Shades(IconArtwork.deepBlue, IconArtwork.brightBlue))
    #expect(palette.downloadStroke == palette.accent)
    #expect(!IconArtwork.profileMark.isTemplate)
    let mark = NSBitmapImageRep(cgImage: IconArtwork.render(pixels: 128, markOnly: true))
    // The tile would cover the area beside the peak. The mark must be transparent there.
    let background = try #require(mark.colorAt(x: 30, y: 30))
    let peak = try #require(mark.colorAt(x: 64, y: 45)?.usingColorSpace(.sRGB))
    #expect(background.alphaComponent == 0)
    #expect(peak.alphaComponent == 1 && peak.blueComponent > peak.redComponent)
}

@Test func themeTextContrast() {
    func luminance(_ rgb: Int) -> Double {
        func linear(_ shift: Int) -> Double {
            let c = Double((rgb >> shift) & 255) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    }
    func contrast(_ a: Int, _ b: Int) -> Double {
        let x = luminance(a)
        let y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    for item in ColorTheme.allCases {
        let p = item.palette
        for ink in [p.text, p.secondary, p.muted, p.accent, p.upload] {
            #expect(contrast(ink.light, p.surface.light) >= 4.5, "\(item) light")
            #expect(contrast(ink.dark, p.surface.dark) >= 4.5, "\(item) dark")
        }
        #expect(contrast(p.muted.light, p.rail.light) >= 4.5)
        #expect(contrast(p.muted.dark, p.rail.dark) >= 4.5)
        for stroke in [p.downloadStroke, p.uploadStroke] {
            #expect(contrast(stroke.light, p.surface.light) >= 3, "\(item) light graph")
            #expect(contrast(stroke.dark, p.surface.dark) >= 3, "\(item) dark graph")
        }
        // Selected controls use regular text and an accent-colored navigation symbol.
        #expect(contrast(p.text.light, p.selected.light) >= 4.5)
        #expect(contrast(p.text.dark, p.selected.dark) >= 4.5)
        #expect(contrast(p.accent.light, p.selected.light) >= 3)
        #expect(contrast(p.accent.dark, p.selected.dark) >= 3)
    }
}

@MainActor @Test func failedSelectionKeepsLastConfirmedRoute() throws {
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let client = Client(directory: dir)
    func snapshot(_ target: String) throws -> [String: Proxy] {
        let json = #"{"network":{"name":"network","type":"Selector","all":["a","b"],"now":"\#(target)"}}"#
        return try JSONDecoder().decode([String: Proxy].self, from: Data(json.utf8))
    }
    client.applyProxySnapshot(try snapshot("a"), request: 1)
    client.markUnconfirmed("network", requested: "b", error: URLError(.timedOut))
    #expect(client.inlineIssue?.source == .selection("network"))
    #expect(client.notice == nil && client.message == nil)
    client.applyProxySnapshot(try snapshot("b"), request: 1)
    #expect(client.unconfirmedGroups.contains("network") && client.outlet.destination == "a")
    client.applyProxySnapshot(try snapshot("b"), request: 2)
    #expect(client.unconfirmedGroups.isEmpty && client.inlineIssue == nil)
    #expect(client.outlet.destination == "b")
}

// Render offscreen with test data only, without connecting to a running controller.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CLASHIT_PREVIEW_DIR"] != nil))
func previewAppearance() async throws {
    _ = NSApplication.shared
    let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let output = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["CLASHIT_PREVIEW_DIR"]))
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let suite = UUID().uuidString
    let layoutDefaults = try #require(UserDefaults(suiteName: suite))
    defer { layoutDefaults.removePersistentDomain(forName: suite) }
    let client = Client(directory: dir, processDefaults: layoutDefaults)
    if let icon = NSImage(
        contentsOf: output.deletingLastPathComponent().appendingPathComponent(
            "Clashit.app/Contents/Resources/Clashit.icns"))
    {
        NSApp.applicationIconImage = icon
    }
    var adapter = Adapter()
    adapter.name = "en0"
    adapter.label = "Wi-Fi"
    adapter.ip = "192.0.2.17"
    adapter.router = "192.0.2.1"
    adapter.dns = [adapter.router]
    client.network.adapter = adapter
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
            rootView: view.defaultAppStorage(layoutDefaults).environment(\.colorScheme, night ? .dark : .light)
                .frame(maxWidth: .infinity, maxHeight: .infinity))
        let isPanel = filename.hasPrefix("Menu")
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: isPanel
                ? [.borderless] : [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: night ? .darkAqua : .aqua)
        if filename.hasPrefix("Settings") || filename.hasPrefix("Appearance") || filename.hasPrefix("Kernel") {
            window.title = L10n.t("common.settings")
        } else {
            window.titleVisibility = .hidden
        }
        window.contentView = root

        defer { window.close() }
        if window.toolbar != nil {
            root.safeAreaRegions = []
            window.setFrame(NSRect(origin: .zero, size: size), display: false)
        }
        try await Task.sleep(for: .milliseconds(350))
        root.layoutSubtreeIfNeeded()
        let container = root.superview ?? root
        let rep = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
        container.cacheDisplay(in: container.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: output.appendingPathComponent(filename))
    }
    let size = NSSize(width: 980, height: 680)
    let previousChoice = Theme.shared.choice
    let previousValue = UserDefaults.standard.string(forKey: "colorTheme")
    defer {
        Theme.shared.choice = previousChoice
        UserDefaults.standard.set(previousValue, forKey: "colorTheme")
    }
    Theme.shared.choice = .standard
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
            ProfileReview(client: client, profile: candidate).themedSheet()
                .environment(\.locale, Localization.shared.locale),
            "Review.png", NSSize(width: 660, height: 620), night: true)
        let stopped = Client(directory: dir.appendingPathComponent("stopped"), processDefaults: layoutDefaults)
        try stopped.preview([Profile(name: "TAG", yaml: client.active.yaml)])
        stopped.network.adapter = adapter
        stopped.page = .home
        let start = Date().addingTimeInterval(-24)
        var received: UInt64 = 0
        var sent: UInt64 = 0
        for second in 0...24 {
            received += [971, 2910, 720, 12300, 2130, 3520, 680, 1280][second % 8]
            sent += [971, 1360, 3260, 720, 180, 2470][second % 6]
            stopped.network.meter.record(
                time: start.addingTimeInterval(Double(second)), down: received, up: sent)
        }
        try await save(
            AlpineWindow(client: stopped).environment(\.locale, Localization.shared.locale),
            "Stopped.png", NSSize(width: 1029, height: 674), night: true)
        stopped.compactSidebar = true
        try await save(
            AlpineWindow(client: stopped).environment(\.locale, Localization.shared.locale),
            "Compact.png", NSSize(width: 900, height: 622), night: true)
        stopped.compactSidebar = false
        try stopped.preview([
            Profile(name: "工作网络 · Very Long Profile Name · Singapore 03", yaml: client.active.yaml)
        ])
        stopped.proxyEnabled = true
        try await save(
            AlpineWindow(client: stopped).environment(\.locale, Localization.shared.locale),
            "Restore.png", NSSize(width: 900, height: 622), night: false)
        for page in [Page.home, .rules, .logs, .tools] {
            client.page = page
            try await save(
                AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
                "Idle-\(page.rawValue).png", NSSize(width: 900, height: 622), night: false)
        }
        try await save(
            Subscription(client: client).themedSheet().environment(\.locale, Localization.shared.locale),
            "Subscription.png", NSSize(width: 445, height: 245), night: false)
        client.page = .geo
        let geo = GeoStore(directory: dir, revision: try #require(client.active.revision))
        try geo.install(Data(count: 8_595_934), database: .country, replacing: nil)
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Geo.png", size, night: false)
        client.page = .nodes
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Offline.png", size, night: true)
        client.page = .connections
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Empty.png", size, night: false)
        Theme.shared.choice = .dracula
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Empty-dark.png", size, night: true)
        client.page = .usage
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Usage-empty.png", size, night: true)
        client.page = .rules
        client.offline = nil
        client.previewLoading = false
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Preview-error.png", size, night: true)
        client.offline = try OfflineProfile(client.active)
        client.page = .connections
        try await save(
            Preferences(client: client).environment(\.locale, Localization.shared.locale),
            "Appearance.png", NSSize(width: 560, height: 490), night: true)
        try await save(
            Preferences(client: client, initialTab: .network)
                .environment(\.locale, Localization.shared.locale),
            "Kernel.png", NSSize(width: 560, height: 600), night: false)
        for tab in [SettingsTab.general, .about] {
            try await save(
                Preferences(client: client, initialTab: tab).environment(\.locale, Localization.shared.locale),
                "Settings-\(tab).png", NSSize(width: 560, height: 490), night: true)
        }
        try await save(
            MenuContent(client: client).environment(\.locale, Localization.shared.locale),
            "Menu.png", NSSize(width: 396, height: 340), night: false)
    }

    Theme.shared.choice = .standard
    try await Localization.shared.withMainLanguage(.en) {
        client.page = .geo
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Geo-en.png", NSSize(width: 900, height: 622), night: true)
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
            "Settings-en.png", NSSize(width: 560, height: 490), night: true)
        try await save(
            MenuContent(client: client).environment(\.locale, Localization.shared.locale),
            "Menu-en.png", NSSize(width: 396, height: 340), night: false)
        try await save(
            ProfileReview(client: client, profile: candidate).themedSheet().environment(
                \.locale, Localization.shared.locale),
            "Review-en.png", NSSize(width: 660, height: 620), night: true)
    }

    // Exercise running views with synthetic snapshots only. No engine or proxy is started.
    let names = [
        "香港 · 01", "东京 · 02", "新加坡 · 03", "London · 04", "洛杉矶 · 05",
        "San Francisco · California · A deliberately long node name for truncation · 06",
    ]
    let group = "节点选择"
    let fixture = try JSONSerialization.data(
        withJSONObject: [
            ["name": group, "type": "Selector", "now": names[0], "all": names],
            ["name": "自动选择", "type": "URLTest", "now": names[1], "all": Array(names.prefix(3))],
        ]
            + names.enumerated().map {
                ["name": $0.element, "type": $0.offset.isMultiple(of: 2) ? "Shadowsocks" : "Trojan", "udp": true]
            })
    let nodes = try JSONDecoder().decode([Proxy].self, from: fixture)
    client.proxies = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, $0) })
    client.delays = Dictionary(uniqueKeysWithValues: zip(names, [36, 68, 92, 218, 164, 178]))
    client.version = "v1.19.36"
    client.started = Date().addingTimeInterval(-787)
    client.stats = try JSONDecoder().decode(
        Statistics.self, from: Data(#"{"downloadTotal":0,"uploadTotal":0,"connections":[]}"#.utf8))
    client.proxyEnabled = true
    client.network.showCore = true
    defer {
        client.started = nil
        client.proxyEnabled = false
    }
    try await Localization.shared.withMainLanguage(.zhHans) {
        client.page = .connections
        Theme.shared.choice = .everforest
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Waiting.png", size, night: false)
        client.connectionQuery = "Safari"
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "No-matches.png", size, night: false)
        client.connectionQuery = ""
        Theme.shared.choice = .standard
    }
    let now = Date()
    var down: UInt64 = 0
    var up: UInt64 = 0
    for n in 0...60 {
        let time = now.addingTimeInterval(TimeInterval(n - 60))
        let x = Double(n)
        down += UInt64(1_290_000 + 690000 * sin(x * 0.4) + 340000 * cos(x * 0.91))
        up += UInt64(224000 + 98000 * cos(x * 0.61) + 48000 * sin(x))
        client.network.core.record(time: time, down: down, up: up)
        let connections: [[String: Any]] = ["Safari", "git-remote-https", "App Store"].enumerated().map { i, app in
            [
                "id": String(i),
                "metadata": [
                    "host": "demo\(i).example.org", "process": app, "network": "tcp",
                    "processPath": i == 0
                        ? "/Applications/Safari.app/Contents/MacOS/Safari"
                        : "/System/Applications/\(app).app/Contents/MacOS/\(app)",
                ],
                "download": Int(down) / ((i + 1) * 2), "upload": Int(up) / ((i + 1) * 2),
                "rule": "Match", "chains": [i == 2 ? "DIRECT" : names[0]],
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "downloadTotal": down, "uploadTotal": up, "connections": connections,
        ])
        client.ledger.record(try JSONDecoder().decode(Statistics.self, from: data), time: time)
    }
    try await Localization.shared.withMainLanguage(.zhHans) {
        for (page, file) in [
            (Page.home, "Overview"), (.nodes, "Nodes"), (.connections, "Requests"), (.profiles, "Profiles"),
        ] {
            client.page = page
            try await save(
                AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
                file + ".png", NSSize(width: 980, height: 704), night: true)
        }
        layoutDefaults.set(NodeLayout.grid.rawValue, forKey: "nodeLayout")
        client.page = .nodes
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Grid.png", size, night: false)
        try await save(
            MenuContent(client: client).environment(\.locale, Localization.shared.locale),
            "Menu-live.png", NSSize(width: 396, height: 340), night: true)

        client.page = .home
        for theme in ColorTheme.allCases {
            Theme.shared.choice = theme
            for dark in [false, true] {
                try await save(
                    AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
                    "Theme-\(theme.rawValue)-\(dark ? "dark" : "light").png", size, night: dark)
            }
        }
        Theme.shared.choice = .standard
        client.page = .nodes
        let original = client.proxies
        let key = NodeDestination.key(for: client.active)
        defer {
            client.proxies = original
            layoutDefaults.removeObject(forKey: key)
            layoutDefaults.set(NodeLayout.grid.rawValue, forKey: "nodeLayout")
        }
        for title in ["AI 服务", "开发服务", "流媒体", "Telegram", "Apple", "Microsoft", "广告拦截", "兜底分流"] {
            let choice = ["Apple", "Microsoft"].contains(title) ? "DIRECT" : title == "广告拦截" ? "REJECT" : group
            let data = try JSONSerialization.data(withJSONObject: [
                "name": title, "type": "Selector", "now": choice, "all": [choice] + names,
            ])
            client.proxies[title] = try JSONDecoder().decode(Proxy.self, from: data)
        }
        layoutDefaults.set(NodeDestination.group(group).preference, forKey: key)
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Group-sidebar.png", NSSize(width: 900, height: 622), night: false)
        layoutDefaults.set(NodeDestination.overview.preference, forKey: key)
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Group-overview.png", size, night: true)
    }
    try await Localization.shared.withMainLanguage(.en) {
        client.page = .home
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Running-en.png", NSSize(width: 900, height: 622), night: false)
        client.compactSidebar = true
        client.page = .connections
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Compact-requests.png", NSSize(width: 900, height: 622), night: false)
        client.compactSidebar = false
        client.page = .home
        let previous = client.proxies
        let longRoute = try JSONSerialization.data(withJSONObject: [
            "name": group, "type": "Selector", "now": names[5], "all": names,
        ])
        client.proxies[group] = try JSONDecoder().decode(Proxy.self, from: longRoute)
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Long-route.png", NSSize(width: 900, height: 622), night: false)
        client.proxies = previous
        for page in [Page.connections, .profiles, .logs] {
            client.page = page
            try await save(
                AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
                "Small-\(page.rawValue).png", NSSize(width: 900, height: 622), night: false)
        }
        client.page = .nodes
        client.markUnconfirmed(group, requested: names[5], error: URLError(.timedOut))
        try await save(
            AlpineWindow(client: client).environment(\.locale, Localization.shared.locale),
            "Nodes-en.png", NSSize(width: 900, height: 622), night: false)
        try await save(
            MenuContent(client: client).environment(\.locale, Localization.shared.locale),
            "Menu-error.png", NSSize(width: 396, height: 340), night: false)
    }
}

@MainActor @Test func subscriptionFieldValidation() {
    #expect(SubscriptionField.parse("  https://example.org/profile?t=abc\n")?.query == "t=abc")
    for input in ["", "http://example.org", "https://", "https:///path", "https://a.org\nhttps://b.org"] {
        #expect(SubscriptionField.parse(input) == nil)
    }
}

@MainActor @Test func appearanceControlsFitSmallSettingsWindow() async {
    _ = NSApplication.shared
    for language in [AppLanguage.en, .zhHans] {
        await Localization.shared.withMainLanguage(language) {
            let row = HStack(spacing: 16) {
                ForEach(Appearance.allCases, id: \.self) { mode in
                    AppearanceOption(mode: mode, selected: true, action: {})
                }
            }
            for view in [AnyView(row), AnyView(ThemePicker())] {
                let measured = NSHostingView(rootView: view).fittingSize
                #expect(measured.width <= 500)
            }
        }
    }
}

@Test func sidebarFollowsPageMenuOrder() {
    let pages = NavigationSection.allCases.flatMap(\.pages)
    #expect(pages == Page.allCases)
}

@MainActor @Test func navigationRestoresPagesAndDropsForwardBranch() {
    let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = Client(directory: directory)
    client.navigate(back: true)
    client.page = .nodes
    client.page = .nodes
    client.page = .logs
    client.navigate(back: true)
    #expect(client.page == .nodes)
    client.navigate(back: false)
    #expect(client.page == .logs)
    client.navigate(back: true)
    client.navigate(back: true)
    #expect(client.page == .home)
    client.page = .profiles
    client.navigate(back: false)
    #expect(client.page == .profiles && client.nextPages.isEmpty)
    for _ in 0..<50 {
        client.page = .tools
        client.page = .nodes
    }
    #expect(client.previousPages.count == 64)
}

@MainActor @Test func graphScaleAndCurveRespectSamples() {
    let unit = 1_048_576.0
    #expect(Scope.verticalScale(peak: 0).ceiling == 1024)
    #expect(Scope.verticalScale(peak: 2.1 * unit).ceiling == 2.5 * unit)
    for i in 0...50 {
        let peak = pow(1.4, Double(i)) * 1024
        let scale = Scope.verticalScale(peak: peak)
        #expect(scale.ceiling >= peak && scale.ceiling < peak * 1.5)
        #expect((3...5).contains(scale.ticks))
    }
    let points = [
        CGPoint(x: 0, y: 12), CGPoint(x: 3, y: 0), CGPoint(x: 10, y: 2),
        CGPoint(x: 19, y: 16), CGPoint(x: 19.2, y: 4),
    ]
    var vertices = [CGPoint]()
    func checkVertex(_ element: Path.Element) {
        switch element {
        case .move(let p), .line(let p): vertices.append(p)
        case .curve(let p, let a, let b):
            let last = vertices.last ?? p
            let bounds = min(last.y, p.y)...max(last.y, p.y)
            #expect(bounds.contains(a.y) && bounds.contains(b.y))
            vertices.append(p)
        default: Issue.record("Unexpected curve element")
        }
    }
    Scope.curve(points).forEach(checkVertex)
    // SwiftUI.Path can store fractional coordinates at single precision.
    #expect(vertices.count == points.count)
    for (actual, sample) in zip(vertices, points) {
        #expect(abs(actual.x - sample.x) <= CGFloat(Float(sample.x).ulp))
        #expect(abs(actual.y - sample.y) <= CGFloat(Float(sample.y).ulp))
    }
}

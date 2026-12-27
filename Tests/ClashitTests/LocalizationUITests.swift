import ClashCore
import ClashL10n
import SwiftUI
import Testing
import TunnelKit

@testable import Clashit

@Suite(.serialized)
struct LocalizationUITests {
    @Test func legacyUserDefaultsValuesDecodeCleanly() {
        #expect(Accent(persisted: "霁蓝") == .blue)
        #expect(Accent(persisted: "松绿") == .jade)
        #expect(Accent(persisted: "鸢紫") == .violet)
        #expect(Accent(persisted: "琥珀") == .amber)
        #expect(Accent(persisted: "蔷薇") == .rose)
        #expect(Accent(persisted: "石墨") == .graphite)
        #expect(Accent(persisted: "blue") == .blue)
        #expect(Accent(persisted: "graphite") == .graphite)

        #expect(Appearance(persisted: "跟随系统") == .system)
        #expect(Appearance(persisted: "浅色") == .light)
        #expect(Appearance(persisted: "深色") == .dark)
        #expect(Appearance(persisted: "system") == .system)
        #expect(Appearance(persisted: "dark") == .dark)
    }

    @Test func tunnelWireErrorsLocalizeAcrossXPC() {
        let encoded = TunnelWireError.configureFailed(interface: "utun9", detail: "add 1.1.1.0/24").encoded
        let utun = TunnelWireError.utunDenied.encoded

        Localization.shared.withLanguage(.en) {
            let msg = TunnelWireError.localize(encoded)
            #expect(msg.contains("utun9"))
            #expect(msg.contains("add 1.1.1.0/24"))
            #expect(msg.contains("VPN"))
            #expect(TunnelWireError.localize(utun).contains("utun"))
        }
        Localization.shared.withLanguage(.zhHans) {
            let msg = TunnelWireError.localize(encoded)
            #expect(msg.contains("utun9"))
            #expect(msg.contains("add 1.1.1.0/24"))
            #expect(msg.contains("无法配置"))
            #expect(TunnelWireError.localize(utun).contains("macOS"))
        }
    }

    @MainActor @Test func menuSizeIsStableInBothLanguages() async throws {
        _ = NSApplication.shared
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = Client(directory: directory)

        for language in [AppLanguage.en, .zhHans] {
            await Localization.shared.withMainLanguage(language) {
                @MainActor func menuSize() -> NSSize {
                    NSHostingView(
                        rootView: MenuContent(client: client).environment(\.locale, Localization.shared.locale)
                    ).fittingSize
                }
                let idle = menuSize()
                #expect(idle.width == 396 && idle.height == 340)
                client.operation = L10n.t("state.starting")
                #expect(menuSize() == idle)
                client.operation = nil
                client.message = String(repeating: "Long diagnostic error message ", count: 6)
                #expect(menuSize() == idle)
                client.message = nil
            }
        }
    }

    @Test func accentAndPageTitlesSwitchLive() {
        Localization.shared.withLanguage(.en) {
            #expect(Page.home.title == "Overview")
            #expect(Page.connections.title == "Requests")
            #expect(Page.usage.title == "Traffic")
            #expect(Page.nodes.title == "Proxies")
            #expect(Page.rules.title == "Rules")
            #expect(Page.profiles.title == "Profiles")
            #expect(Page.tools.title == "Diagnostics")
            #expect(Page.logs.title == "Logs")
            #expect(Accent.blue.title == "Alpine")
        }
        Localization.shared.withLanguage(.zhHans) {
            #expect(Page.home.title == "概览")
            #expect(Page.connections.title == "请求查看器")
            #expect(Page.usage.title == "流量统计")
            #expect(Page.nodes.title == "策略组")
            #expect(Page.rules.title == "分流规则")
            #expect(Page.profiles.title == "配置文件")
            #expect(Page.tools.title == "网络诊断")
            #expect(Page.logs.title == "事件日志")
            #expect(Accent.blue.title == "霁蓝")
        }
    }
}

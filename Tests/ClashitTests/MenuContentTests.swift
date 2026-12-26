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
    #expect(idle.width > 0 && idle.height > 0)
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

import ClashL10n
import Foundation
import Testing

@testable import ClashCore

@Test func outletFollowsActualModeAndActiveRule() throws {
    let proxies = try JSONDecoder().decode(
        [String: Proxy].self,
        from: Data(
            """
            {
              "GLOBAL":{"name":"GLOBAL","type":"Selector","now":"US 02"},
              "默认":{"name":"默认","type":"Selector","now":"优选"},
              "优选":{"name":"优选","type":"URLTest","now":"东京 01"}
            }
            """.utf8))
    let rules = try JSONDecoder().decode(
        [RouteRule].self,
        from: Data(
            """
            [
              {"type":"Domain","index":0,"payload":"example.com","proxy":"DIRECT"},
              {"type":"Match","index":1,"payload":"","proxy":"REJECT","extra":{"disabled":true}},
              {"type":"MATCH","index":2,"payload":"","proxy":"默认"}
            ]
            """.utf8))
    let rule = Outlet(mode: .rule, rules: rules, proxies: proxies, fallback: "GLOBAL")
    #expect(rule.route == ["默认", "优选", "东京 01"])
    #expect(rule.group == "默认")
    #expect(rule.name == "东京 01")
    let global = Outlet(mode: .global, rules: rules, proxies: proxies, fallback: nil)
    #expect(global.group == "GLOBAL")
    #expect(global.destination == "US 02")
    let direct = Outlet(mode: .direct, rules: rules, proxies: proxies, fallback: nil)
    #expect(direct.name == L10n.t("outlet.direct"))
    #expect(direct.group == nil)
}

@Test func incompleteOrCyclicGroupsDoNotLoop() throws {
    let proxies = try JSONDecoder().decode(
        [String: Proxy].self,
        from: Data(
            """
            {"A":{"name":"A","type":"Selector","now":"B"},"B":{"name":"B","type":"Selector","now":"A"}}
            """.utf8))
    let outlet = Outlet(mode: .rule, rules: [], proxies: proxies, fallback: "A")
    #expect(outlet.route == ["A", "B"])
    #expect(Outlet(mode: .rule, rules: [], proxies: [:], fallback: nil).destination == "DIRECT")
}

@Test func landscapesUseLocalNamesAndCodes() {
    #expect(Landscape(node: "🇭🇰 优选 03") == .harbour)
    #expect(Landscape(node: "新加坡 A") == .bay)
    #expect(Landscape(node: "HK01 / 低延迟") == .harbour)
    #expect(Landscape(node: "sgp02") == .bay)
    #expect(Landscape(node: "sFo-02") == .pacific)
    #expect(Landscape(node: "DE 01") == .alps)
    #expect(Landscape(node: "东京 01") == .summit)
    #expect(Landscape(node: "business") == .summit)
}

@Test func appRatesTrackLiveProcessesAndElapsedTime() throws {
    func snapshot(_ n: Int) throws -> Statistics {
        try JSONDecoder().decode(
            Statistics.self,
            from: Data(
                """
                {"downloadTotal":\(n),"uploadTotal":\(n),"connections":[
                  {"id":"a","metadata":{"process":"Mail"},"chains":["DIRECT"],"download":\(n),"upload":2},
                  {"id":"b","metadata":{"process":"Mail"},"chains":["Tokyo","Default"],"download":3,"upload":\(n)},
                  {"id":"c","metadata":{"process":"Notes"},"chains":["DIRECT"],"download":4,"upload":\(n)}
                ]}
                """.utf8))
    }
    var ledger = Ledger()
    let t = Date()
    ledger.record(try snapshot(40), time: t)
    #expect(ledger.activeApps.allSatisfy { $0.bytesPerSecond == 0 })
    ledger.record(try snapshot(140), time: t.addingTimeInterval(2))
    let first = try #require(ledger.activeApps.first)
    #expect(first.id == "Mail")
    #expect(first.connections == 2)
    #expect(first.policies == ["Tokyo", "DIRECT"])
    #expect(first.samples == [0, 100])
    #expect(ledger.activeApps.last?.bytesPerSecond == 50)
    for sec in 3...45 { ledger.record(try snapshot(140 + sec), time: t.addingTimeInterval(Double(sec))) }
    #expect(ledger.activeApps.first?.samples.count == 40)
    ledger.record(try snapshot(10000), time: t.addingTimeInterval(65))
    #expect(ledger.activeApps.first?.samples == [0])
    ledger.record(
        Statistics(downloadTotal: 0, uploadTotal: 0, memory: nil, connections: nil), time: t.addingTimeInterval(66))
    #expect(ledger.activeApps.isEmpty)
}

@Test func probeAttributionRequiresBothLoopbackPorts() throws {
    var data = try JSONDecoder().decode(
        Statistics.self,
        from: Data(
            """
            {"downloadTotal":0,"uploadTotal":0,"connections":[
              {"id":"our","metadata":{"sourceIP":"127.0.0.1","sourcePort":"43201","destinationIP":"127.0.0.1","destinationPort":"51515"},"download":0,"upload":0},
              {"id":"another","metadata":{"sourceIP":"127.0.0.1","sourcePort":"43202","destinationIP":"127.0.0.1","destinationPort":"51515"},"download":0,"upload":0}
            ]}
            """.utf8))
    let flow = Loopback.Flow(source: 43201, target: 51515)
    flow.attribute(&data, executable: "/Applications/Clashit.app/Contents/MacOS/Clashit")
    let connections = try #require(data.connections)
    #expect(connections[0].process == "Clashit")
    #expect(connections[1].process == "未知进程")
}

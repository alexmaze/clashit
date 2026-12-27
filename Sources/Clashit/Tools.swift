import ClashCore
import Darwin
import SwiftUI

private enum Resolver {
    static func lookup(_ host: String) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) {
            var first: UnsafeMutablePointer<addrinfo>?
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            let status = getaddrinfo(host, nil, &hints, &first)
            guard status == 0, let head = first else { throw Problem("未找到地址，请检查主机名或 DNS 设置。") }
            defer { freeaddrinfo(head) }
            var addresses = [String]()
            var ptr = first
            while let current = ptr {
                let addr = current.pointee
                var output = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr.ai_addr, addr.ai_addrlen, &output, socklen_t(output.count), nil, 0, NI_NUMERICHOST) == 0
                {
                    let ip = String(
                        decoding: output.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
                    if !addresses.contains(ip) { addresses.append(ip) }
                }
                ptr = addr.ai_next
            }
            return addresses
        }.value
    }
}

struct ToolsPage: View {
    let client: Client
    @LocalState private var host = "localhost"
    @LocalState private var result = [String]()
    @LocalState private var kernelResult = ""
    @LocalState private var duration = ""
    @LocalState private var loading = false
    @LocalState private var status = ""
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                DiagnosisPanel(client: client)
                InterfacePanel(client: client)
                Panel {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle("内核检查", "stethoscope") {
                            Button("检查") { check() }
                        }
                        PairRow("Mihomo") { Text(client.path).textSelection(.enabled) }
                        PairRow("混合端口") { Text("127.0.0.1:\(String(client.port))").monospacedDigit() }
                        if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                    }
                }
                Panel {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle("HTTP 回环实测", "arrow.triangle.2.circlepath") {
                            Button(client.probe == nil ? "开始实测" : "传输中…") { client.diagnose() }
                                .disabled(!client.builtIn || client.probe != nil || client.busy)
                        }
                        Text(
                            client.builtIn
                                ? "启动直连内核，通过本机代理传输并逐字节校验数据。仅使用回环地址，不更改系统代理。" : "仅内置直连配置可运行此测试，避免将回环请求发送给外部节点。"
                        ).foregroundStyle(.secondary)
                        if client.probe != nil || client.reportCard != nil {
                            Scope(points: client.network.core.points, seconds: 15, compact: true)
                                .frame(height: 72).padding(12).background(
                                    Ink.tone, in: RoundedRectangle(cornerRadius: 10)
                                )
                        }
                        if let report = client.reportCard {
                            HStack {
                                Label("双向校验通过", systemImage: "checkmark.seal.fill").foregroundStyle(Ink.green)
                                Spacer()
                                Text(
                                    "建连 " + String(format: "%.2f ms", report.elapsedMS) + "  ·  "
                                        + bytes(report.bytes))
                                Text(report.date, style: .time).foregroundStyle(.secondary)
                            }
                            Button("查看本机请求") {
                                client.connectionQuery = "127.0.0.1"
                                client.includeRecent = true
                                client.page = .connections
                            }.buttonStyle(.link)
                        }
                    }
                }
                Panel {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle("DNS 对照查询", "globe") {
                            Text(duration).foregroundStyle(.secondary)
                        }
                        HStack {
                            TextField("主机名", text: $host).textFieldStyle(.roundedBorder).onSubmit(lookup)
                            Button("查询", action: lookup)
                                .disabled(loading || host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }.controlSize(.large)
                        if !kernelResult.isEmpty {
                            Text("Mihomo · " + kernelResult).foregroundStyle(Ink.sub).textSelection(.enabled)
                        }
                        if !result.isEmpty { Text("macOS").font(.caption).foregroundStyle(.secondary) }
                        ForEach(result, id: \.self) { ip in
                            PairRow(ip.contains(":") ? "IPv6" : "IPv4") {
                                Button(ip) { client.copy(ip) }.buttonStyle(.plain).font(
                                    .system(.body, design: .monospaced))
                            }
                        }
                    }
                }
            }.padding(20)
        }
        .onAppear(perform: check)
        .onChange(of: client.running) { check() }
        .onChange(of: client.port) { check() }
        .onChange(of: client.path) { check() }
    }
    func check() {
        if !FileManager.default.isExecutableFile(atPath: client.path) {
            status = "未找到可执行文件，请在设置中选择内核。"
            return
        }
        if client.running {
            client.perform { item in status = "控制器在线 · Mihomo " + (try await item.api.version()) }
        } else {
            do {
                _ = try Engine.freePort(client.port)
                status = (1024...65535).contains(client.port) ? "内核文件可执行 · 混合端口可用" : "端口必须在 1024–65535 之间"
            } catch { status = error.localizedDescription }
        }
    }
    func lookup() {
        let hostname = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loading, !hostname.isEmpty else { return }
        loading = true
        let api = client.launch?.api
        kernelResult = api == nil ? "内核未运行" : "正在查询…"
        result = []
        duration = "正在解析…"
        Task {
            let start = Date()
            do {
                result = try await Resolver.lookup(hostname)
                duration = String(format: "%.1f ms", Date().timeIntervalSince(start) * 1000)
            } catch { duration = error.localizedDescription }
            if let api {
                var answers = [String]()
                for v6 in [false, true] {
                    do { answers += try await api.queryDNS(hostname, ipv6: v6) } catch {
                        answers.append((v6 ? "AAAA · " : "A · ") + error.localizedDescription)
                    }
                }
                kernelResult = answers.isEmpty ? "无记录" : answers.joined(separator: "  ·  ")
            }
            loading = false
        }
    }
}

struct InterfacePanel: View {
    let client: Client
    var body: some View {
        let info = client.network.adapter
        Panel {
            VStack(spacing: 12) {
                SectionTitle("网络环境", "network") {
                    Text(info.name.isEmpty ? "未连接" : "已连接").foregroundStyle(Ink.sub).font(.callout)
                }
                Divider()
                PairRow("网络接口") {
                    HStack(spacing: 7) {
                        StatusDot(on: !info.name.isEmpty)
                        Text(info.label)
                        if info.name != info.label {
                            Text(info.name).foregroundStyle(.secondary).font(.system(.callout, design: .monospaced))
                        }
                    }
                }
                PairRow("本机地址") { address(info.ip) }
                PairRow("默认网关") { address(info.router) }
                PairRow("DNS") { address(info.dns.joined(separator: ", ")) }
            }
        }
    }
    func address(_ text: String) -> some View {
        Button(text.isEmpty ? "—" : text) { client.copy(text) }
            .monospacedDigit().buttonStyle(.plain).disabled(text.isEmpty).help(text)
    }
}

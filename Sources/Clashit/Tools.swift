import ClashCore
import ClashL10n
import Darwin
import SwiftUI

private enum Resolver {
    static func lookup(_ host: String) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) {
            var first: UnsafeMutablePointer<addrinfo>?
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            let status = getaddrinfo(host, nil, &hints, &first)
            guard status == 0, let head = first else { throw Problem(L10n.t("tools.dns.lookupFailed")) }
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
    @Environment(\.liveUpdates) private var liveUpdates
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
                        SectionTitle(L10n.t("tools.coreCheck.title"), "stethoscope") {
                            Button(L10n.t("tools.coreCheck.action")) { check() }
                        }
                        PairRow("Mihomo") { Text(client.path).textSelection(.enabled) }
                        PairRow(L10n.t("overview.mixedPort")) {
                            Text("127.0.0.1:\(String(client.port))").monospacedDigit()
                        }
                        if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                    }
                }
                Panel {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(L10n.t("tools.loopback.title"), "arrow.triangle.2.circlepath") {
                            Button(
                                client.probe == nil
                                    ? L10n.t("tools.loopback.start") : L10n.t("tools.loopback.running")
                            ) { client.diagnose() }
                            .disabled(!client.builtIn || client.probe != nil || client.busy)
                        }
                        Text(
                            client.builtIn
                                ? L10n.t("tools.loopback.builtInNote")
                                : L10n.t("tools.loopback.nonBuiltInNote")
                        ).foregroundStyle(.secondary)
                        if liveUpdates, client.probe != nil || client.reportCard != nil {
                            Scope(points: client.network.core.points, seconds: 15, compact: true)
                                .frame(height: 72).padding(12).background(
                                    Ink.tone, in: RoundedRectangle(cornerRadius: 10)
                                )
                        }
                        if let report = client.reportCard {
                            HStack {
                                Label(L10n.t("tools.loopback.passed"), systemImage: "checkmark.seal.fill")
                                    .foregroundStyle(Ink.green)
                                Spacer()
                                Text(
                                    L10n.t(
                                        "tools.loopback.summary",
                                        String(format: "%.2f", report.elapsedMS),
                                        bytes(report.bytes)))
                                Text(report.date, style: .time).foregroundStyle(.secondary)
                            }
                            Button(L10n.t("tools.loopback.viewRequests")) {
                                client.connectionQuery = "127.0.0.1"
                                client.includeRecent = true
                                client.page = .connections
                            }.buttonStyle(.link)
                        }
                    }
                }
                Panel {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(L10n.t("tools.dns.title"), "globe") {
                            Text(duration).foregroundStyle(.secondary)
                        }
                        HStack {
                            TextField(L10n.t("tools.dns.hostname"), text: $host).modifier(FieldSurface())
                                .onSubmit(lookup)
                            Button(L10n.t("tools.dns.query"), action: lookup)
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
        .onChange(of: Localization.shared.resolved) { check() }
    }
    func check() {
        if !FileManager.default.isExecutableFile(atPath: client.path) {
            status = L10n.t("tools.coreCheck.missing")
            return
        }
        if client.running {
            client.perform(.diagnostics) { item in
                status = L10n.t("tools.coreCheck.online", try await item.api.version())
            }
        } else {
            do {
                _ = try Engine.freePort(client.port)
                status =
                    (1024...65535).contains(client.port)
                    ? L10n.t("tools.coreCheck.ready")
                    : L10n.t("tools.coreCheck.invalidPort")
            } catch { status = error.localizedDescription }
        }
    }
    func lookup() {
        let hostname = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loading, !hostname.isEmpty else { return }
        loading = true
        let api = client.launch?.api
        kernelResult = api == nil ? L10n.t("tools.dns.coreStopped") : L10n.t("tools.dns.querying")
        result = []
        duration = L10n.t("tools.dns.resolving")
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
                kernelResult = answers.isEmpty ? L10n.t("tools.dns.noRecords") : answers.joined(separator: "  ·  ")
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
                SectionTitle(L10n.t("tools.interface.title"), "network") {
                    Text(info.name.isEmpty ? L10n.t("common.disconnected") : L10n.t("common.connected"))
                        .foregroundStyle(Ink.sub).font(.callout)
                }
                Hairline()
                PairRow(L10n.t("tools.interface.name")) {
                    HStack(spacing: 7) {
                        StatusDot(on: !info.name.isEmpty)
                        Text(info.displayLabel)
                        if !info.name.isEmpty && info.name != info.label {
                            Text(info.name).foregroundStyle(.secondary).font(.system(.callout, design: .monospaced))
                        }
                    }
                }
                PairRow(L10n.t("tools.interface.ip")) { address(info.ip) }
                PairRow(L10n.t("tools.interface.gateway")) { address(info.router) }
                PairRow("DNS") { address(info.dns.joined(separator: ", ")) }
            }
        }
    }
    func address(_ text: String) -> some View {
        Button(text.isEmpty ? "—" : text) { client.copy(text) }
            .monospacedDigit().buttonStyle(.plain).disabled(text.isEmpty).help(text)
    }
}

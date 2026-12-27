import ClashCore
import SwiftUI

struct PendingVersions: View {
    let client: Client
    @LocalState private var discard: Candidate?
    var body: some View {
        if let warning = client.recoveryProblem ?? client.library.warning {
            Panel {
                VStack(alignment: .leading, spacing: 9) {
                    Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(
                        "系统代理备份\(client.proxy.hasBackup ? "存在" : "未持有") · TUN \(client.tunnel.active ? "接管中" : "未接管")"
                    )
                    if client.running {
                        Button("复核当前出口") { client.recheck() }
                    } else if let current = client.library.current {
                        Button("重新检查") { client.activate(current) }
                    }
                }
            }
        }
        if !client.library.pending.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("待处理 · \(client.library.pending.count)", systemImage: "tray.full").font(.headline)
                    Spacer()
                    Text(client.library.current == nil ? "尚未启用" : "不影响已选版本").foregroundStyle(.secondary)
                }
                ForEach(client.library.pending) { item in
                    let p = item.profile
                    Panel(padding: 14) {
                        HStack(spacing: 12) {
                            Symbol(item.needsSource ? "arrow.down.doc" : "doc.text.magnifyingglass", 34)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.name).font(.headline).lineLimit(1)
                                Text(item.reason ?? "等待审查 · " + item.received.formatted()).font(.callout)
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if item.needsSource {
                                if let url = p.subscription {
                                    Button("重新获取") { client.subscribe(url, replacing: p) }
                                } else {
                                    Button("导入源文件") { client.chooseFile() }
                                }
                            } else {
                                Button("审查") { client.activate(p) }.buttonStyle(.borderedProminent)
                            }
                            Menu {
                                if !item.needsSource {
                                    Button("查看原文与编辑…") { client.composer = p }
                                    if let url = p.subscription {
                                        Button("重新获取") { client.subscribe(url, replacing: p) }.disabled(
                                            client.library.full(p.id))
                                    }
                                }
                                Button("放弃此版本…", role: .destructive) { discard = item }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                    }
                }
            }.disabled(client.busy)
                .alert(
                    "放弃待处理的版本？", isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }),
                    presenting: discard
                ) { item in
                    Button("放弃", role: .destructive) { client.discard(item) }
                    Button("取消", role: .cancel) {}
                } message: { _ in
                    Text("此版本将从新配置库移除，已验证版本不会改变。")
                }
        }
    }
}

struct ProfileReview: View {
    let client: Client
    let profile: Profile
    @Environment(\.dismiss) private var dismiss
    @LocalState private var tab = 1
    @LocalState private var audit: ConfigurationAudit?
    @LocalState private var issue: String?
    @LocalState private var changes = [String]()
    @LocalState private var consent = false
    @LocalState private var mode: Mode = .rule
    @LocalState private var nodes = [String]()
    @LocalState private var node = ""
    @LocalState private var confirmRevoke = false
    private var old: Profile? { client.profiles.first { $0.id == profile.id } }
    private var ready: Bool {
        guard let audit, !audit.blocked, !client.busy else { return false }
        return (!audit.needsConsent || consent) && !(mode == .global && !nodes.isEmpty && node.isEmpty)
    }
    private func load() async {
        let prior = profile.revision.flatMap { client.library.evidence[$0] }
        mode = (client.running ? client.mode == .global : prior?.mode == "global") ? .global : .rule
        let previous = old
        let port = client.port
        let tun = client.tunnel.active
        let p = profile
        do {
            let (plan, diff, names) = try await Task.detached(priority: .userInitiated) {
                let result = try Configuration.audit(p, port: port, tunnel: tun)
                let diff = try Configuration.changes(p, comparedTo: previous)
                let names = try OfflineProfile(p).servers.keys.sorted()
                return (result, diff, names)
            }.value
            changes = diff
            nodes = names
            if p.id == client.active.id, names.contains(client.outlet.destination) {
                node = client.outlet.destination
            } else if let saved = prior?.selections?["GLOBAL"], names.contains(saved) {
                node = saved
            }
            audit = plan
        } catch { issue = (error as? Problem)?.message ?? "无法安全解析原文。" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                Symbol("doc.text.magnifyingglass", 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.name).font(.title2.bold()).lineLimit(1)
                    Text(
                        (profile.subscription == nil ? "本地配置" : "订阅") + " · " + profile.updated.formatted() + " · "
                            + bytes(profile.yaml.utf8.count)
                    )
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if let audit {
                    Label(
                        audit.blocked ? "存在冲突" : audit.needsConsent ? "需要授权" : "审查配置",
                        systemImage: audit.blocked ? "exclamationmark.triangle" : "shield"
                    )
                    .foregroundStyle(audit.blocked || audit.needsConsent ? Color.orange : Ink.blue)
                }
            }
            Picker("配置阶段", selection: $tab) {
                Text("原文摘要").tag(0)
                Text("生效配置").tag(1)
                Text("实际验证").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if let audit {
                        if tab == 2 {
                            evidence
                        } else {
                            if !changes.isEmpty {
                                Text("与已验证版本相比 · " + changes.joined(separator: "、")).foregroundStyle(.secondary)
                            }
                            if tab == 1 {
                                Text("以下为内核将收到的设置。原文保持不变，敏感值默认遮蔽。").foregroundStyle(.secondary)
                                if let prior = old?.dnsAuthorization, prior != audit.listener {
                                    Text("旧授权 \(prior.address) 不覆盖新解析策略，不能沿用。").foregroundStyle(.orange)
                                }
                            }
                            rows(
                                tab == 0
                                    ? audit.sourceRows
                                    : audit.rows.filter { $0.kind != .original }
                                        + audit.rows.filter { $0.kind == .original })
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.background(Ink.tone.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            if let audit, audit.needsConsent, !audit.blocked, let dns = audit.listener {
                Toggle(isOn: $consent) {
                    Text("允许「\(profile.name)」在 \(dns.address) 提供本机 DNS").fontWeight(.medium)
                    Text("同机应用可查询，局域网不可访问。同一来源且解析范围不变时沿用，停止内核后可撤销。")
                        .font(.callout).foregroundStyle(.secondary)
                }.toggleStyle(.checkbox)
            }
            if audit?.blocked == false {
                HStack {
                    Picker("验证并使用", selection: $mode) {
                        Text("规则").tag(Mode.rule)
                        Text("全局").tag(Mode.global)
                    }.pickerStyle(.segmented).frame(width: 185)
                    if mode == .global && !nodes.isEmpty {
                        Picker("出口", selection: $node) {
                            Text("选择节点").tag("")
                            ForEach(nodes, id: \.self) { Text($0).tag($0) }
                        }.frame(maxWidth: 285)
                    }
                }
                if mode == .global && !nodes.isEmpty && node.isEmpty {
                    Text("请先选择一个全局出口节点，然后再启动验证。").font(.callout).foregroundStyle(.orange)
                }
            }
            Text(
                client.running
                    ? "应用将重启内核并中断连接。若验证失败将尝试恢复原版本，既有连接可能需要重新建立。" : "应用将启动内核并发起 HTTPS 验证。失败时停止试用，不会自动开启系统代理或 TUN。"
            )
            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                if old?.dnsAuthorization != nil {
                    Button("撤销监听授权…") { confirmRevoke = true }
                        .disabled(client.running && client.active.id == profile.id).help("请先停止该配置的内核")
                }
                if client.running && client.active.revision == profile.revision {
                    Button("复核当前出口") {
                        dismiss()
                        client.recheck()
                    }
                }
                Spacer()
                Button("稍后处理") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(client.running ? "立即应用并验证" : "启动并验证") {
                    client.apply(
                        profile, consent: consent ? audit?.listener : nil, mode: mode,
                        globalNode: mode == .global && !node.isEmpty ? node : nil)
                }.buttonStyle(.borderedProminent).disabled(!ready)
            }.controlSize(.large)
        }.padding(22).frame(width: 640, height: 610).task { await load() }
            .alert("撤销这份配置的 DNS 授权？", isPresented: $confirmRevoke) {
                Button("撤销", role: .destructive) { client.revoke(profile) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("保留所有原文。再次启用前需要重新授权和验证。")
            }
    }

    private func rows(_ entries: [ConfigFinding]) -> some View {
        LazyVStack(alignment: .leading, spacing: 9) {
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                if index > 0 { Divider() }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(entry.key).font(.system(.callout, design: .monospaced)).frame(
                        width: 180, alignment: .leading)
                    Text(entry.detail).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(entry.kind.rawValue).font(.caption.bold())
                        .foregroundStyle(
                            entry.kind == .conflict || entry.kind == .review
                                ? Color.orange : entry.kind == .original ? Color.secondary : Ink.blue)
                }
            }
        }
    }

    @ViewBuilder private var evidence: some View {
        if let id = profile.revision, let record = client.library.evidence[id] {
            Text("上次通过 · " + record.when.formatted()).font(.headline)
            if record.network != client.network.adapter.identity {
                Text("网络已变化，历史结果不代表当前状态。").foregroundStyle(.orange)
            }
            ForEach(record.checks, id: \.self) { Text($0).textSelection(.enabled) }
        } else {
            ContentUnavailableView("尚未完成验证", systemImage: "network", description: Text("内核校验、端口就绪或单次测速不足以确认实际出口。"))
        }
    }
}

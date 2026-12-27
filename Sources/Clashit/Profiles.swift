import ClashCore
import Network
import SwiftUI

struct Profiles: View {
    let client: Client
    @LocalState private var toDelete: Profile?
    @LocalState private var toRename: Profile?
    @LocalState private var renameInput = ""
    @LocalState private var toEditURL: Profile?
    @LocalState private var urlInput = ""
    @LocalState private var revealURL = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("配置库", systemImage: "lock.shield.fill").font(.title3.weight(.semibold))
                    Spacer()
                    Button("导入文件", systemImage: "folder", action: client.chooseFile)
                    Button("添加订阅", systemImage: "link") { client.showSubscription = true }.buttonStyle(
                        .borderedProminent)
                    Button {
                        client.composer = Profile(name: "新配置", yaml: Profile.example)
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }.help("新建 YAML 配置").accessibilityLabel("新建 YAML 配置")
                }.controlSize(.large).disabled(client.busy || !client.canSave)
                PendingVersions(client: client)
                if client.profiles.isEmpty && client.library.pending.isEmpty {
                    Panel(padding: 30) {
                        VStack(spacing: 14) {
                            Symbol("doc.badge.plus", 48)
                            Text("拖放 YAML 文件到窗口").font(.title2.weight(.semibold))
                            Text("也可以粘贴订阅地址，或用内置示例创建一份可编辑的配置。")
                                .foregroundStyle(.secondary)
                            Button("从示例新建") {
                                client.composer = Profile(name: "新配置", yaml: Profile.example)
                            }.controlSize(.large)
                        }.frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                }
                ForEach(client.profiles) { profile in
                    let active = client.active.id == profile.id
                    Panel {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 12) {
                                Symbol(
                                    profile.subscription == nil ? "doc.text.fill" : "link",
                                    38)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(profile.name).font(.headline).lineLimit(1)
                                    Text(
                                        (profile.subscription == nil ? "本地" : "订阅") + "  ·  "
                                            + profile.updated.formatted() + "  ·  " + bytes(profile.yaml.utf8.count)
                                    )
                                    .foregroundStyle(.secondary).font(.callout)
                                }
                                Spacer()
                                if active {
                                    Label("当前", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.green)
                                    Button("审查") { client.activate(profile) }
                                } else {
                                    Button("使用") { client.activate(profile) }
                                }
                                if let url = profile.subscription {
                                    Button {
                                        client.subscribe(url, replacing: profile)
                                    } label: {
                                        Image(systemName: "arrow.clockwise")
                                    }.help("更新订阅").accessibilityLabel("更新订阅")
                                }
                                Menu {
                                    let older = client.library.history.filter { $0.id == profile.id }
                                    if !older.isEmpty {
                                        Menu("已验证历史版本") {
                                            ForEach(older, id: \.revision) { item in
                                                Button(item.updated.formatted()) { client.activate(item) }
                                            }
                                        }
                                    }
                                    Button("重命名…", systemImage: "character.cursor.ibeam") {
                                        renameInput = profile.name
                                        toRename = profile
                                    }
                                    if let url = profile.subscription {
                                        Button("修改订阅地址…", systemImage: "link") {
                                            urlInput = url.absoluteString
                                            revealURL = false
                                            toEditURL = profile
                                        }
                                    }
                                    Button("查看与编辑…", systemImage: "pencil") { client.composer = profile }
                                    Button("复制为本地配置", systemImage: "doc.on.doc") {
                                        var copy = Profile(name: profile.name + " 副本", yaml: profile.yaml)
                                        copy.overrides = profile.overrides
                                        client.install(copy)
                                    }
                                    Divider()
                                    Button("删除…", systemImage: "trash", role: .destructive) { toDelete = profile }
                                        .disabled(active && client.running)
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .accessibilityLabel("更多操作")
                            }
                            if client.library.full(profile.id) {
                                Text("待处理版本已满，清理后继续下载。").foregroundStyle(.orange)
                            }
                            if profile.subscription != nil {
                                if let attempted = client.library.attempts[profile.id] {
                                    let success = client.library.downloaded[profile.id] ?? profile.updated
                                    Text(
                                        (attempted > success ? "上次下载未完成 · " : "") + "最近下载成功 " + success.formatted()
                                    ).font(.callout).foregroundStyle(.secondary)
                                }
                                PairRow("自动更新") {
                                    Picker(
                                        "自动更新",
                                        selection: Binding(
                                            get: { profile.refreshHours ?? 0 },
                                            set: { client.schedule(profile, hours: $0) })
                                    ) {
                                        Text("手动").tag(0)
                                        ForEach([1, 6, 12, 24], id: \.self) { Text("每 \($0) 小时").tag($0) }
                                    }.labelsHidden().frame(width: 125).help("原文变化将暂存，确认前不中断连接")
                                }
                            }
                            if let quota = profile.quota {
                                Divider()
                                HStack {
                                    Text(
                                        "已用 " + bytes(quota.used)
                                            + (quota.total > 0 ? " / " + bytes(quota.total) : ""))
                                    Spacer()
                                    if let expiry = quota.expiry {
                                        Text(expiry.formatted(date: .abbreviated, time: .omitted) + " 到期")
                                    }
                                }.foregroundStyle(.secondary)
                                if quota.total > 0 {
                                    ProgressView(value: min(1, Double(quota.used) / Double(quota.total)))
                                }
                            }
                        }.disabled(client.busy)
                    }
                }
                Label("配置和订阅地址加密保存在本机。运行中切换配置会重启内核，现有连接将断开。", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(20)
        }
        .alert(
            "删除「\(toDelete?.name ?? "")」？",
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), presenting: toDelete
        ) { item in
            Button("删除", role: .destructive) { client.delete(item) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("将一并删除此配置的待处理版本、历史恢复点和缓存。保留导入来源。")
        }
        .sheet(item: $toRename) { item in
            VStack(alignment: .leading, spacing: 16) {
                Text("重命名配置").font(.title2.bold())
                TextField("配置名称", text: $renameInput).textFieldStyle(.roundedBorder)
                Text("仅修改显示名称，不改变配置原文、修订历史或 DNS 授权。").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { toRename = nil }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        client.rename(item, to: renameInput)
                        toRename = nil
                    }.keyboardShortcut(.defaultAction)
                        .disabled(renameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(22).frame(width: 400)
        }
        .sheet(item: $toEditURL) { item in
            let parsed = URL(string: urlInput.trimmingCharacters(in: .whitespacesAndNewlines))
            VStack(alignment: .leading, spacing: 16) {
                Text("修改订阅地址").font(.title2.bold())
                HStack(spacing: 8) {
                    if revealURL {
                        TextField("https://…", text: $urlInput).textFieldStyle(.roundedBorder)
                    } else {
                        SecureField("https://…", text: $urlInput).textFieldStyle(.roundedBorder)
                    }
                    Button {
                        revealURL.toggle()
                    } label: {
                        Image(systemName: revealURL ? "eye.slash" : "eye")
                    }.buttonStyle(.borderless).help(revealURL ? "隐藏地址" : "显示地址")
                }
                Text("将从新 HTTPS 地址拉取原文并进入审查，不会自动中断当前连接。").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { toEditURL = nil }.keyboardShortcut(.cancelAction)
                    Button("更新并审查") {
                        if let parsed {
                            toEditURL = nil
                            client.updateSubscriptionURL(item, to: parsed)
                        }
                    }.keyboardShortcut(.defaultAction)
                        .disabled(parsed?.scheme?.lowercased() != "https" || parsed?.host == nil)
                }
            }.padding(22).frame(width: 440)
        }
    }
}

struct Editor: View {
    let client: Client
    @LocalState private var draft: Profile
    @Environment(\.dismiss) var dismiss
    init(client: Client, profile: Profile) {
        self.client = client
        _draft = LocalState(initialValue: profile)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("编辑配置").font(.title2.weight(.semibold))
                Spacer()
                Text("YAML   ·   " + bytes(draft.yaml.utf8.count)).foregroundStyle(.secondary)
            }
            TextField("名称", text: $draft.name).textFieldStyle(.roundedBorder).controlSize(.large)
            YAMLSource(source: $draft.yaml)
                .autocorrectionDisabled().padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            if draft.subscription != nil {
                Text("修改另存为本地副本。原订阅和授权保持不变，副本需独立审查。").foregroundStyle(.orange)
            }
            if let message = client.message {
                Text(message).foregroundStyle(.red).lineLimit(3)
            }
            HStack {
                if client.busy { ProgressView().controlSize(.small) }
                Text("先加密暂存，审查通过后再启用").foregroundStyle(.secondary)
                Spacer()
                Button("取消") {
                    client.message = nil
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button(draft.subscription == nil ? "保存并审查" : "另存并审查") {
                    client.message = nil
                    draft.updated = Date()
                    if draft.subscription != nil {
                        var local = Profile(name: draft.name + " 副本", yaml: draft.yaml)
                        local.overrides = draft.overrides
                        client.install(local)
                    } else {
                        client.install(draft)
                    }
                }.keyboardShortcut(.defaultAction).disabled(
                    draft.yaml.isEmpty || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.disabled(client.busy).padding(20).frame(width: 660, height: 560).interactiveDismissDisabled(client.busy)
    }
}

struct RuleEditor: View {
    let client: Client
    @LocalState private var type = "DOMAIN"
    @LocalState private var input = ""
    @LocalState private var policy = "DIRECT"
    @LocalState private var noResolve = true
    @Environment(\.dismiss) var dismiss
    init(client: Client, initial: String) {
        self.client = client
        _input = LocalState(initialValue: initial)
        if IPv4Address(initial) != nil {
            _type = LocalState(initialValue: "IP-CIDR")
            _input = LocalState(initialValue: initial + "/32")
        }
        if IPv6Address(initial) != nil {
            _type = LocalState(initialValue: "IP-CIDR6")
            _input = LocalState(initialValue: initial + "/128")
        }
    }
    private var isCIDR: Bool { type == "IP-CIDR" || type == "IP-CIDR6" }
    private func validPayload(_ payload: String) -> Bool {
        guard !payload.isEmpty, !payload.contains(","), !payload.contains(where: \.isNewline) else { return false }
        switch type {
        case "DST-PORT":
            guard let port = Int(payload), (1...65535).contains(port) else { return false }
            return true
        case "IP-CIDR":
            let parts = payload.split(separator: "/", omittingEmptySubsequences: false)
            return parts.count == 2 && IPv4Address(String(parts[0])) != nil
                && Int(parts[1]).map { (0...32).contains($0) } == true
        case "IP-CIDR6":
            let parts = payload.split(separator: "/", omittingEmptySubsequences: false)
            return parts.count == 2 && IPv6Address(String(parts[0])) != nil
                && Int(parts[1]).map { (0...128).contains($0) } == true
        default:
            return true
        }
    }
    var body: some View {
        let payload = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [type, payload, policy] + (isCIDR && noResolve ? ["no-resolve"] : [])
        let rule = parts.joined(separator: ",")
        VStack(alignment: .leading, spacing: 17) {
            Text("新建优先规则").font(.title2.bold())
            Picker("类型", selection: $type) {
                ForEach(
                    [
                        "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD", "IP-CIDR", "IP-CIDR6", "PROCESS-NAME",
                        "DST-PORT",
                    ], id: \.self
                ) { Text($0).tag($0) }
            }
            TextField("匹配内容", text: $input).textFieldStyle(.roundedBorder)
            if isCIDR {
                Toggle("不解析域名（no-resolve）", isOn: $noResolve)
                    .help("避免对域名连接额外触发本机 DNS 解析来匹配 IP 规则")
            }
            Picker("策略", selection: $policy) {
                ForEach(
                    ["DIRECT", "REJECT"] + client.groups.map(\.name).filter { $0 != "GLOBAL" && !$0.contains(",") },
                    id: \.self
                ) {
                    Text($0).tag($0)
                }
            }
            Text(rule).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Text("规则置于当前配置最前，订阅更新后仍会保留。仅在规则模式下匹配。").foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
            if let message = client.message { Text(message).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") {
                    client.message = nil
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button("保存并审查") {
                    client.message = nil
                    client.editRules([rule] + (client.active.overrides ?? []).filter { $0 != rule })
                }.keyboardShortcut(.defaultAction)
                    .disabled(!validPayload(payload))
            }
        }.controlSize(.large).padding(20).frame(width: 460).disabled(client.busy).interactiveDismissDisabled(
            client.busy)
    }
}

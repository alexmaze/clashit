import ClashCore
import ClashL10n
import Network
import SwiftUI

struct Profiles: View {
    let client: Client
    @LocalState private var templates = false
    @LocalState private var configuring: Profile?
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
                    Label(L10n.t("profiles.libraryTitle"), systemImage: "lock.shield.fill").font(
                        InterfaceFont.sectionTitle)
                    Spacer()
                    Button(L10n.t("template.library"), systemImage: "square.stack.3d.up") { templates = true }
                    Button(L10n.t("profiles.importFile"), systemImage: "folder", action: client.chooseFile)
                    Button(L10n.t("command.addSubscription"), systemImage: "link") {
                        client.showSubscription = true
                    }

                    Button {
                        client.composer = Profile(name: L10n.t("profile.newDefaultName"), yaml: Profile.example)
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }.help(L10n.t("profiles.newYAMLHelp")).accessibilityLabel(L10n.t("profiles.newYAMLHelp"))
                }.buttonStyle(LightButtonStyle()).disabled(client.busy || !client.canSave)
                PendingVersions(client: client)
                if client.profiles.isEmpty && client.library.pending.isEmpty {
                    EmptyState(
                        .feature("doc.badge.plus"), L10n.t("profiles.empty.title"),
                        note: L10n.t("profiles.empty.note")
                    ) {
                        Button(L10n.t("profiles.empty.createFromExample")) {
                            client.composer = Profile(name: L10n.t("profile.newDefaultName"), yaml: Profile.example)
                        }.disabled(client.busy || !client.canSave)
                    }.padding(.vertical, 40)
                }
                ForEach(client.profiles) { profile in
                    let active = client.active.id == profile.id
                    Panel {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 12) {
                                Symbol(
                                    profile.subscription == nil ? "doc.text.fill" : "link",
                                    30)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(profile.displayName).font(InterfaceFont.groupTitle).lineLimit(1)
                                    Text(
                                        (profile.subscription == nil
                                            ? L10n.t("profiles.kind.local") : L10n.t("profiles.kind.subscription"))
                                            + "  ·  " + L10n.date(profile.updated)
                                            + "  ·  " + bytes(profile.yaml.utf8.count)
                                    )
                                    .foregroundStyle(.secondary).font(.callout)
                                }
                                Spacer()
                                if active {
                                    Label(L10n.t("profiles.badge.active"), systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(Ink.green)
                                    Button(L10n.t("profiles.action.review")) { client.activate(profile) }
                                } else {
                                    Button(L10n.t("profiles.action.use")) { client.activate(profile) }
                                }
                                if let url = profile.subscription {
                                    Button {
                                        client.subscribe(url, replacing: profile)
                                    } label: {
                                        if client.updatingProfile == profile.id {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Image(systemName: "arrow.clockwise")
                                        }
                                    }.buttonStyle(LightButtonStyle()).help(
                                        L10n.t("profiles.action.refreshSubscription")
                                    )
                                    .accessibilityLabel(L10n.t("profiles.action.refreshSubscription"))
                                }
                                Menu {
                                    Button(L10n.t("page.geo")) { client.showGeo(profile.revision) }
                                    let older = client.library.history.filter { $0.id == profile.id }
                                    if !older.isEmpty {
                                        Menu(L10n.t("profiles.menu.history")) {
                                            ForEach(older, id: \.revision) { item in
                                                Button(
                                                    (item.template?.title ?? L10n.t("template.full")) + " · "
                                                        + L10n.date(item.updated)
                                                ) { client.activate(item) }
                                            }
                                        }
                                    }
                                    Button(L10n.t("profiles.menu.rename"), systemImage: "character.cursor.ibeam") {
                                        renameInput = profile.name
                                        toRename = profile
                                    }
                                    if let url = profile.subscription {
                                        Button(L10n.t("profiles.menu.editURL"), systemImage: "link") {
                                            urlInput = url.absoluteString
                                            revealURL = false
                                            toEditURL = profile
                                        }
                                    }
                                    Button(L10n.t("profiles.menu.edit"), systemImage: "pencil") {
                                        client.composer = profile
                                    }
                                    Button(L10n.t("profiles.menu.duplicateLocal"), systemImage: "doc.on.doc") {
                                        var copy = Profile(
                                            name: L10n.t("common.copySuffix", profile.name), yaml: profile.yaml)
                                        copy.overrides = profile.overrides
                                        client.install(copy)
                                    }
                                    Divider()
                                    Button(L10n.t("profiles.menu.delete"), systemImage: "trash", role: .destructive)
                                    {
                                        toDelete = profile
                                    }
                                    .disabled(active && client.running)
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .accessibilityLabel(L10n.t("profiles.menu.more"))
                            }
                            if client.library.full(profile.id) {
                                Text(L10n.t("profiles.pendingFullWarning")).foregroundStyle(.orange)
                            }
                            HStack {
                                Button(L10n.t("template.mode")) { configuring = profile }
                                Text(profile.template?.title ?? L10n.t("template.full")).lineLimit(1)
                                if profile.inheritHosts == true {
                                    Image(systemName: "checkmark.shield").help(L10n.t("template.inherit"))
                                }
                                Spacer()
                                if let version = client.library.latestVersion(profile),
                                    version != profile.template?.version
                                {
                                    Button(
                                        L10n.t(
                                            client.library.isSkipped(profile)
                                                ? "template.skip" : "template.pending", version)
                                    ) {
                                        client.activate(profile, retry: true)
                                    }
                                }
                            }
                            if profile.subscription != nil {
                                if let attempted = client.library.attempts[profile.id] {
                                    let success = client.library.downloaded[profile.id] ?? profile.updated
                                    Text(
                                        (attempted > success ? L10n.t("profiles.lastDownloadFailedPrefix") : "")
                                            + L10n.t("profiles.lastDownloadSuccess", L10n.date(success))
                                    ).font(.callout).foregroundStyle(.secondary)
                                }
                                PairRow(L10n.t("profiles.autoUpdate")) {
                                    Picker(
                                        L10n.t("profiles.autoUpdate"),
                                        selection: Binding(
                                            get: { profile.refreshHours ?? 0 },
                                            set: { client.schedule(profile, hours: $0) })
                                    ) {
                                        Text(L10n.t("common.manual")).tag(0)
                                        ForEach([1, 6, 12, 24], id: \.self) {
                                            Text(L10n.t("count.everyHours", $0)).tag($0)
                                        }
                                    }.labelsHidden().frame(width: 150).help(L10n.t("profiles.autoUpdateHelp"))
                                }
                            }
                            if let quota = profile.quota {
                                Hairline()
                                HStack {
                                    Text(
                                        L10n.t("profiles.quota.used", bytes(quota.used))
                                            + (quota.total > 0 ? " / " + bytes(quota.total) : ""))
                                    Spacer()
                                    if let expiry = quota.expiry {
                                        Text(
                                            L10n.t(
                                                "profiles.quota.expires",
                                                L10n.date(expiry, date: .abbreviated, time: .omitted)))
                                    }
                                }.foregroundStyle(.secondary)
                                if quota.total > 0 {
                                    ProgressView(value: min(1, Double(quota.used) / Double(quota.total)))
                                }
                            }
                        }.disabled(client.busy)
                    }
                }
                Label(L10n.t("profiles.footerNote"), systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(20)
        }
        .alert(
            L10n.t("profiles.deleteAlert.title", toDelete?.displayName ?? ""),
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), presenting: toDelete
        ) { item in
            Button(L10n.t("common.delete"), role: .destructive) { client.delete(item) }
            Button(L10n.t("common.cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.t("profiles.deleteAlert.message"))
        }
        .sheet(isPresented: $templates) { TemplateLibraryView(client: client).themedSheet() }
        .sheet(item: $configuring) { source in
            ProfileModeSheet(client: client, source: source) { client.review = $0 }.themedSheet()
        }
        .sheet(item: $toRename) { item in
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.t("profiles.renameSheet.title")).font(InterfaceFont.sheetTitle)
                TextField(L10n.t("profiles.renameSheet.field"), text: $renameInput).modifier(FieldSurface())
                Text(L10n.t("profiles.renameSheet.note")).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L10n.t("common.cancel")) { toRename = nil }.keyboardShortcut(.cancelAction)
                    Button(L10n.t("common.save")) {
                        client.rename(item, to: renameInput)
                        toRename = nil
                    }.keyboardShortcut(.defaultAction)
                        .disabled(renameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(22).frame(width: 400).themedSheet()
        }
        .sheet(item: $toEditURL) { item in
            let parsed = URL(string: urlInput.trimmingCharacters(in: .whitespacesAndNewlines))
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.t("profiles.editURLSheet.title")).font(InterfaceFont.sheetTitle)
                HStack(spacing: 8) {
                    if revealURL {
                        TextField("https://…", text: $urlInput).modifier(FieldSurface())
                    } else {
                        SecureField("https://…", text: $urlInput).modifier(FieldSurface())
                    }
                    Button {
                        revealURL.toggle()
                    } label: {
                        Image(systemName: revealURL ? "eye.slash" : "eye")
                    }.buttonStyle(.borderless)
                        .help(
                            revealURL
                                ? L10n.t("profiles.editURLSheet.hideURL") : L10n.t("profiles.editURLSheet.showURL"))
                }
                Text(L10n.t("profiles.editURLSheet.note")).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L10n.t("common.cancel")) { toEditURL = nil }.keyboardShortcut(.cancelAction)
                    Button(L10n.t("profiles.editURLSheet.submit")) {
                        if let parsed {
                            toEditURL = nil
                            client.updateSubscriptionURL(item, to: parsed)
                        }
                    }.keyboardShortcut(.defaultAction)
                        .disabled(parsed?.scheme?.lowercased() != "https" || parsed?.host == nil)
                }
            }.padding(22).frame(width: 440).themedSheet()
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
                Text(L10n.t("editor.title")).font(InterfaceFont.sheetTitle)
                Spacer()
                Text("YAML   ·   " + bytes(draft.yaml.utf8.count)).foregroundStyle(.secondary)
            }
            TextField(L10n.t("editor.nameField"), text: $draft.name).modifier(FieldSurface()).controlSize(
                .large)
            YAMLSource(source: $draft.yaml)
                .autocorrectionDisabled().padding(8)
                .background(Ink.tone, in: RoundedRectangle(cornerRadius: 10))
            if draft.subscription != nil {
                Text(L10n.t("editor.subscriptionCopyNote")).foregroundStyle(.orange)
            }
            if let message = client.message {
                Text(message).foregroundStyle(.red).lineLimit(3)
            }
            HStack {
                if client.busy { ProgressView().controlSize(.small) }
                Text(L10n.t("editor.stageHint")).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.t("common.cancel")) {
                    client.message = nil
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button(
                    draft.subscription == nil ? L10n.t("editor.saveAndReview") : L10n.t("editor.saveCopyAndReview")
                ) {
                    client.message = nil
                    draft.updated = Date()
                    if draft.subscription != nil {
                        var local = Profile(name: L10n.t("common.copySuffix", draft.name), yaml: draft.yaml)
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
    @LocalState private var shared = true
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
            Text(L10n.t("ruleEditor.title")).font(InterfaceFont.sheetTitle)
            Picker(L10n.t("ruleEditor.type"), selection: $type) {
                ForEach(
                    [
                        "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD", "IP-CIDR", "IP-CIDR6", "PROCESS-NAME",
                        "DST-PORT",
                    ], id: \.self
                ) { Text($0).tag($0) }
            }
            TextField(L10n.t("ruleEditor.payload"), text: $input).modifier(FieldSurface())
            if isCIDR {
                Toggle(L10n.t("ruleEditor.noResolve"), isOn: $noResolve)
                    .help(L10n.t("ruleEditor.noResolveHelp"))
            }
            Picker(L10n.t("ruleEditor.policy"), selection: $policy) {
                ForEach(
                    ["DIRECT", "REJECT"] + client.groups.map(\.name).filter { $0 != "GLOBAL" && !$0.contains(",") },
                    id: \.self
                ) {
                    Text($0).tag($0)
                }
            }
            Text(rule).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            if let template = client.active.template {
                Picker(L10n.t("template.source"), selection: $shared) {
                    Text(client.library.suggested(for: client.active).title).tag(true)
                    Text(L10n.t("template.only", client.active.displayName)).tag(false)
                }
                if shared {
                    Text(
                        L10n.t("template.linked") + " · "
                            + L10n.listJoin(client.library.linked(template.id).map(\.displayName))
                    ).lineLimit(3)
                }
            }
            Text(L10n.t("ruleEditor.note")).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
            if let message = client.message { Text(message).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.t("common.cancel")) {
                    client.message = nil
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button(L10n.t("editor.saveAndReview")) {
                    client.message = nil
                    if shared && client.active.template != nil {
                        client.addSharedRule(rule)
                        return
                    }
                    client.editRules([rule] + (client.active.overrides ?? []).filter { $0 != rule })
                }.keyboardShortcut(.defaultAction)
                    .disabled(!validPayload(payload))
            }
        }.controlSize(.large).padding(20).frame(width: 460).disabled(client.busy).interactiveDismissDisabled(
            client.busy)
    }
}

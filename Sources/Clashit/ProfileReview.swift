import ClashCore
import ClashL10n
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
                        L10n.t(
                            "pending.recoveryStatus",
                            client.proxy.hasBackup
                                ? L10n.t("pending.proxyBackup.present") : L10n.t("pending.proxyBackup.none"),
                            client.tunnel.active
                                ? L10n.t("pending.tun.active") : L10n.t("pending.tun.inactive"))
                    )
                    if client.running {
                        Button(L10n.t("pending.recheckExit")) { client.recheck() }
                    } else if let current = client.library.current {
                        Button(L10n.t("pending.recheck")) { client.activate(current) }
                    }
                }
            }
        }
        if !client.library.pending.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(L10n.t("pending.header", client.library.pending.count), systemImage: "tray.full")
                        .font(InterfaceFont.groupTitle)
                    Spacer()
                    Text(
                        client.library.current == nil
                            ? L10n.t("pending.notActivated") : L10n.t("pending.doesNotAffectActive")
                    ).foregroundStyle(.secondary)
                }
                ForEach(client.library.pending) { item in
                    let p = item.profile
                    Panel(padding: 14) {
                        HStack(spacing: 12) {
                            Symbol(item.needsSource ? "arrow.down.doc" : "doc.text.magnifyingglass", 34)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.displayName).font(InterfaceFont.groupTitle).lineLimit(1)
                                Text(p.template?.title ?? L10n.t("template.full")).font(.callout).lineLimit(1)
                                Text(item.reason ?? L10n.t("pending.awaitingReview", L10n.date(item.received)))
                                    .font(.callout)
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if item.needsSource {
                                if let url = p.subscription {
                                    Button(L10n.t("pending.refetch")) { client.subscribe(url, replacing: p) }
                                } else {
                                    Button(L10n.t("pending.importSource")) { client.chooseFile() }
                                }
                            } else {
                                Button(L10n.t("profiles.action.review")) { client.activate(p) }
                                    .buttonStyle(.borderedProminent)
                            }
                            Menu {
                                if !item.needsSource {
                                    Button(L10n.t("page.geo")) { client.showGeo(item.id) }
                                    Button(L10n.t("pending.menu.viewAndEdit")) { client.composer = p }
                                    if let url = p.subscription {
                                        Button(L10n.t("pending.refetch")) { client.subscribe(url, replacing: p) }
                                            .disabled(client.library.full(p.id))
                                    }
                                }
                                Button(L10n.t("pending.menu.discard"), role: .destructive) { discard = item }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                    }
                }
            }.disabled(client.busy)
                .alert(
                    L10n.t("pending.discardAlert.title"),
                    isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }),
                    presenting: discard
                ) { item in
                    Button(L10n.t("pending.discardAlert.action"), role: .destructive) { client.discard(item) }
                    Button(L10n.t("common.cancel"), role: .cancel) {}
                } message: { _ in
                    Text(L10n.t("pending.discardAlert.message"))
                }
        }
    }
}

struct ProfileReview: View {
    let client: Client
    @LocalState private var profile: Profile
    @LocalState private var configuring = false
    init(client: Client, profile: Profile) {
        self.client = client
        _profile = LocalState(initialValue: profile)
    }
    @Environment(\.dismiss) private var dismiss
    @LocalState private var tab = 1
    @LocalState private var audit: ConfigurationAudit?
    @LocalState private var issue: String?
    @LocalState private var changes = [String]()
    @LocalState private var consent = false
    @LocalState private var mode: Mode = .rule
    @LocalState private var nodes = [String]()
    @LocalState private var node = ""
    @LocalState private var missing = [String: [String]]()
    @LocalState private var replacements = [String: String]()
    @LocalState private var reset = false
    @LocalState private var remote = false
    @LocalState private var confirmRevoke = false
    private var old: Profile? { client.profiles.first { $0.id == profile.id } }
    private var ready: Bool {
        guard let audit, !audit.blocked, !client.busy else { return false }
        guard reset || missing.keys.allSatisfy({ replacements[$0]?.isEmpty == false }) else { return false }
        return (!audit.needsConsent || consent) && !(mode == .global && !nodes.isEmpty && node.isEmpty)
    }
    private func load() async {
        let priorMode = profile.revision.flatMap { client.library.mode(for: $0) }
        mode = (client.running ? client.mode == .global : priorMode == "global") ? .global : .rule
        let previous = old
        let port = client.port
        let tun = client.tunnel.active
        let alwaysFindProcess = client.alwaysFindProcess
        let p = profile
        do {
            let (plan, diff, snapshot) = try await Task.detached(priority: .userInitiated) {
                let result = try Configuration.audit(
                    p, port: port, tunnel: tun, alwaysFindProcess: alwaysFindProcess)
                let diff = try Configuration.changes(p, comparedTo: previous)
                return (result, diff, try OfflineProfile(p))
            }.value
            guard !Task.isCancelled, profile == p else { return }
            let names = snapshot.servers.keys.sorted()
            let saved =
                client.library.history.contains(where: { $0.revision == p.revision })
                ? p.revision.flatMap { client.library.selections(for: $0) } ?? [:] : client.library.remembered(p)
            missing = [:]
            replacements = [:]
            reset = false
            remote = !snapshot.providerNames.isEmpty && !saved.isEmpty
            for group in snapshot.groups where group.type == "select" && group.providers.isEmpty {
                if let choice = saved[group.name], !group.members.contains(choice) {
                    missing[group.name] = group.members
                }
            }
            changes = diff
            nodes = names
            if p.selectionKey == client.active.selectionKey, names.contains(client.outlet.destination) {
                node = client.outlet.destination
            } else if let saved = saved["GLOBAL"], names.contains(saved) {
                node = saved
            }
            audit = plan
        } catch {
            if Task.isCancelled { return }
            issue = (error as? Problem)?.message ?? L10n.t("review.parseFailed")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                Symbol("doc.text.magnifyingglass", 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.displayName).font(InterfaceFont.sheetTitle).lineLimit(1)
                    Text(
                        (profile.subscription == nil
                            ? L10n.t("profiles.kind.localFull") : L10n.t("profiles.kind.subscription"))
                            + " · " + L10n.date(profile.updated) + " · " + bytes(profile.yaml.utf8.count)
                    )
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if let audit {
                    Label(
                        audit.blocked
                            ? L10n.t("review.badge.conflict")
                            : audit.needsConsent ? L10n.t("review.badge.consent") : L10n.t("review.badge.ready"),
                        systemImage: audit.blocked ? "exclamationmark.triangle" : "shield"
                    )
                    .foregroundStyle(audit.blocked || audit.needsConsent ? Color.orange : Ink.blue)
                }
            }
            HStack {
                Button(L10n.t("template.mode")) { configuring = true }
                Text(profile.template?.title ?? L10n.t("template.full")).lineLimit(1)
                if profile.inheritHosts == true { Text(L10n.t("template.inherit")).foregroundStyle(.orange) }
            }
            Picker(L10n.t("review.stage.label"), selection: $tab) {
                Text(L10n.t("review.stage.source")).tag(0)
                Text(L10n.t("review.stage.effective")).tag(1)
                Text(L10n.t("review.stage.evidence")).tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !missing.isEmpty || remote {
                        if !missing.isEmpty { Text(L10n.t("template.missing")).foregroundStyle(.orange) }
                        Toggle(L10n.t("template.reset"), isOn: $reset)
                        if !reset {
                            ForEach(missing.keys.sorted(), id: \.self) { group in
                                Picker(
                                    group,
                                    selection: Binding(
                                        get: { replacements[group] ?? "" }, set: { replacements[group] = $0 })
                                ) {
                                    Text(L10n.t("review.exit.chooseNode")).tag("")
                                    ForEach(missing[group] ?? [], id: \.self) { Text($0).tag($0) }
                                }
                            }
                        }
                    }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if let audit {
                        if tab == 2 {
                            evidence
                        } else {
                            if !changes.isEmpty {
                                Text(L10n.t("review.changesPrefix", L10n.listJoin(changes)))
                                    .foregroundStyle(.secondary)
                            }
                            if tab == 1 {
                                Text(L10n.t("review.effectiveNote")).foregroundStyle(.secondary)
                                if profile.template == nil, let prior = old?.dnsAuthorization,
                                    prior != audit.listener
                                {
                                    Text(L10n.t("review.staleDNSNote", prior.address)).foregroundStyle(.orange)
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
                }.lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.background(Ink.tone.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            if let audit, audit.needsConsent, !audit.blocked, let dns = audit.listener {
                Toggle(isOn: $consent) {
                    Text(L10n.t("review.consent.title", profile.displayName, dns.address)).fontWeight(.medium)
                    Text(L10n.t("review.consent.note"))
                        .font(.callout).foregroundStyle(.secondary)
                }.toggleStyle(.checkbox)
            }
            if audit?.blocked == false {
                HStack {
                    Picker(L10n.t("review.mode.label"), selection: $mode) {
                        Text(Mode.rule.title).tag(Mode.rule)
                        Text(Mode.global.title).tag(Mode.global)
                    }.pickerStyle(.segmented).frame(width: 225)
                    if mode == .global && !nodes.isEmpty {
                        Picker(L10n.t("review.exit.label"), selection: $node) {
                            Text(L10n.t("review.exit.chooseNode")).tag("")
                            ForEach(nodes, id: \.self) { Text($0).tag($0) }
                        }.frame(maxWidth: 285)
                    }
                }
                if mode == .global && !nodes.isEmpty && node.isEmpty {
                    Text(L10n.t("review.exit.selectGlobalPrompt")).font(.callout).foregroundStyle(.orange)
                }
            }
            Text(client.running ? L10n.t("review.applyNote.running") : L10n.t("review.applyNote.stopped"))
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                if old?.dnsAuthorization != nil {
                    Button(L10n.t("review.revokeDNS")) { confirmRevoke = true }
                        .disabled(client.running && client.active.id == profile.id)
                        .help(L10n.t("review.revokeDNSHelp"))
                }
                if client.running && client.active.revision == profile.revision {
                    Button(L10n.t("pending.recheckExit")) {
                        dismiss()
                        client.recheck()
                    }
                }
                Spacer()
                Button(L10n.t("common.later")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(client.running ? L10n.t("review.applyNow") : L10n.t("review.startAndApply")) {
                    client.apply(
                        profile, consent: consent ? audit?.listener : nil, mode: mode,
                        globalNode: mode == .global && !node.isEmpty ? node : nil, replacements: replacements,
                        reset: reset)
                }.buttonStyle(.borderedProminent).disabled(!ready)
            }.controlSize(.large)
        }.padding(22).frame(width: 660, height: 620).task(id: profile.revision) { await load() }
            .sheet(isPresented: $configuring) {
                ProfileModeSheet(client: client, source: profile) { candidate in
                    if candidate.revision != profile.revision {
                        issue = nil
                        audit = nil
                        consent = false
                        node = ""
                        changes = []
                        profile = candidate
                        client.review = candidate
                    }
                }.themedSheet()
            }
            .alert(L10n.t("review.revokeAlert.title"), isPresented: $confirmRevoke) {
                Button(L10n.t("review.revokeAlert.action"), role: .destructive) { client.revoke(profile) }
                Button(L10n.t("common.cancel"), role: .cancel) {}
            } message: {
                Text(L10n.t("review.revokeAlert.message"))
            }
    }

    private func rows(_ entries: [ConfigFinding]) -> some View {
        LazyVStack(alignment: .leading, spacing: 9) {
            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                if index > 0 { Hairline() }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(entry.key).font(.system(.callout, design: .monospaced)).frame(
                        width: 180, alignment: .leading)
                    Text(entry.detail).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(entry.kind.title).font(.caption.weight(.medium))
                        .foregroundStyle(
                            entry.kind == .conflict || entry.kind == .review
                                ? Color.orange : entry.kind == .original ? Color.secondary : Ink.blue)
                }
            }
        }
    }

    @ViewBuilder private var evidence: some View {
        let current = profile.revision == client.active.revision
        if current, client.exitCheck != nil {
            ProgressView(L10n.t("activation.job.verifyingExit"))
        } else if current, let reason = client.exitIssue {
            Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
        if let id = profile.revision, let record = client.library.evidence[id] {
            Text(L10n.t("review.evidence.lastPassed", L10n.date(record.when))).font(InterfaceFont.groupTitle)
            if record.network != client.network.adapter.identity {
                Text(L10n.t("review.evidence.networkChanged")).foregroundStyle(.orange)
            }
            ForEach(record.checks, id: \.self) { Text($0).textSelection(.enabled) }
        } else if !current || (client.exitCheck == nil && client.exitIssue == nil) {
            EmptyState(
                .feature("network"), L10n.t("review.evidence.noneTitle"),
                note: L10n.t("review.evidence.noneDescription"), compact: true)
        }
    }
}

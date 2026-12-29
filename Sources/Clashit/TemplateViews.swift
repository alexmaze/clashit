import ClashCore
import ClashL10n
import SwiftUI

struct TemplatePreview: View {
    let client: Client
    let profile: Profile
    let previous: Profile?
    @LocalState private var tunnel = false
    @LocalState private var yaml = ""
    @LocalState private var diff = ""
    @LocalState private var issue: String?
    private struct Input: Equatable {
        let profile: Profile
        let tunnel: Bool
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("template.preview")).font(.headline)
                Spacer()
                Toggle("TUN", isOn: $tunnel)
                Button {
                    client.copy(yaml)
                } label: {
                    Image(systemName: "doc.on.doc")
                }.disabled(yaml.isEmpty)
            }
            Text(L10n.t("template.customNote")).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
            if !diff.isEmpty { Text(diff).lineLimit(3) }
            if let issue {
                Text(issue).foregroundStyle(.orange)
            } else if yaml.isEmpty {
                ProgressView()
            } else {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: yaml).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .padding(12)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Ink.tone.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            }
        }.task(id: Input(profile: profile, tunnel: tunnel)) {
            let p = profile
            let tun = tunnel
            let old = previous
            issue = nil
            yaml = ""
            diff = ""
            do {
                try await Task.sleep(for: .milliseconds(160))
                let (text, changes) = try await Task.detached {
                    let text = try Configuration.preview(p, tunnel: tun)
                    return (text, (try? Configuration.changes(p, comparedTo: old)) ?? [])
                }.value
                guard !Task.isCancelled else { return }
                yaml = text
                if !changes.isEmpty { diff = L10n.t("template.diff", L10n.listJoin(changes)) }
            } catch {
                if !Task.isCancelled { issue = (error as? Problem)?.message ?? L10n.t("review.parseFailed") }
            }
        }
    }
}

struct ProfileModeSheet: View {
    let client: Client
    let source: Profile
    let onReview: (Profile) -> Void
    @Environment(\.dismiss) private var dismiss
    @LocalState private var custom: Bool
    @LocalState private var draft: RuleTemplate
    @LocalState private var inherit: Bool
    @LocalState private var confirm = false
    @LocalState private var issue: String?

    init(client: Client, source: Profile, onReview: @escaping (Profile) -> Void) {
        self.client = client
        self.source = source
        self.onReview = onReview
        _custom = LocalState(initialValue: source.template != nil)
        _draft = LocalState(initialValue: client.library.suggested(for: source))
        _inherit = LocalState(
            initialValue: source.template == nil ? client.library.trusts(source) : source.inheritHosts == true)
    }
    private func submit() {
        do {
            let next = try client.reviewMode(source, template: custom ? draft : nil, inheritHosts: inherit)
            dismiss()
            onReview(next)
        } catch { issue = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(source.displayName).font(InterfaceFont.sheetTitle).lineLimit(1)
            Picker(L10n.t("template.mode"), selection: $custom) {
                Text(L10n.t("template.full")).tag(false)
                Text(L10n.t("template.custom")).tag(true)
            }.pickerStyle(.segmented)
            if custom {
                let templates = client.library.templates
                Picker(
                    L10n.t("template.shared"),
                    selection: Binding(
                        get: { draft.id },
                        set: { id in
                            if let t = templates.first(where: { $0.id == id }) { draft = t }
                        })
                ) {
                    ForEach(templates) { Text($0.title).tag($0.id) }
                    if !templates.contains(where: { $0.id == draft.id }) { Text(draft.title).tag(draft.id) }
                }
                if !templates.contains(where: { $0.id == draft.id }) {
                    Text(L10n.t("template.firstUse")).foregroundStyle(.secondary)
                }
                Toggle(L10n.t("template.inherit"), isOn: $inherit)
                if inherit {
                    Text(L10n.t("template.risk")).foregroundStyle(.orange).fixedSize(
                        horizontal: false, vertical: true)
                }
                TemplatePreview(
                    client: client,
                    profile: client.library.configured(source, template: draft, inheritHosts: inherit),
                    previous: source)
            } else {
                Text(L10n.t("template.fullNote")).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let issue { Text(issue).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.t("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.t("template.review")) {
                    if custom && inherit && !client.library.trusts(source) && source.inheritHosts != true {
                        confirm = true
                    } else {
                        submit()
                    }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 660, height: custom ? 630 : 230)
            .alert(L10n.t("template.trust"), isPresented: $confirm) {
                Button(L10n.t("template.confirm"), action: submit)
                Button(L10n.t("common.cancel"), role: .cancel) {}
            } message: {
                Text(L10n.t("template.risk"))
            }
    }
}

struct TemplateLibraryView: View {
    let client: Client
    @Environment(\.dismiss) private var dismiss
    @LocalState private var draft: RuleTemplate?
    @LocalState private var deleting: RuleTemplate?
    @LocalState private var issue: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L10n.t("template.library")).font(InterfaceFont.sheetTitle)
                Spacer()
                Button(L10n.t("template.new"), systemImage: "plus") { draft = RuleTemplate.balanced.copy() }
            }
            ScrollView {
                VStack(spacing: 12) {
                    row(.balanced)
                    ForEach(client.library.templates) { row($0) }
                }
            }
            if let issue { Text(issue).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L10n.t("template.close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.frame(width: 680, height: 480).padding(22)
            .onAppear { client.editingTemplates = true }
            .onDisappear { client.editingTemplates = false }
            .alert(
                L10n.t("template.delete"),
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                presenting: deleting
            ) { template in
                Button(L10n.t("common.delete"), role: .destructive) {
                    do {
                        var db = client.library
                        try db.removeTemplate(template.id)
                        try client.persist(db)
                        issue = nil
                    } catch { issue = error.localizedDescription }
                }
                Button(L10n.t("common.cancel"), role: .cancel) {}
            } message: {
                Text($0.title)
            }
            .sheet(item: $draft) { item in TemplateEditor(client: client, initial: item) { dismiss() }.themedSheet()
            }
    }
    private func row(_ item: RuleTemplate) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(item.title).font(.headline).lineLimit(1).help(item.title)
                    Spacer()
                    Button(item.readOnly ? L10n.t("template.readonly") : L10n.t("template.edit")) { draft = item }
                    Button(L10n.t("template.copy")) { draft = item.copy() }
                    if !item.readOnly {
                        Button(L10n.t("common.delete"), role: .destructive) { deleting = item }
                    }
                }
                if !item.summary.isEmpty { Text(item.summary).lineLimit(2) }
                if !item.readOnly {
                    let names = client.library.linked(item.id).map(\.displayName)
                    Text(L10n.t("template.linked") + " · " + (names.isEmpty ? "—" : L10n.listJoin(names)))
                        .lineLimit(2)
                    Text(L10n.t("template.base", item.baseVersion, RuleTemplate.balanced.version)).foregroundStyle(
                        .secondary)
                    HStack {
                        Button(L10n.t("template.refresh")) { client.refreshPacks(item) }
                            .disabled(
                                client.refreshingTemplate != nil
                                    || item.feeds.allSatisfy { item.disabled.contains($0) })
                        if client.refreshingTemplate == item.id { ProgressView().controlSize(.small) }
                        if let date = client.library.feedChecks?[item.id] {
                            Text(L10n.t("template.check", L10n.date(date))).foregroundStyle(.secondary)
                        }
                    }
                    if let errors = client.library.feedFailures?[item.id], !errors.isEmpty {
                        Text(L10n.t("template.unchanged") + " · " + errors.joined(separator: ", ")).foregroundStyle(
                            .orange)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

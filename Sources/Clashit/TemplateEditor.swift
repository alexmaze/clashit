import ClashCore
import ClashL10n
import SwiftUI

struct TemplateEditor: View {
    let client: Client
    let closeLibrary: () -> Void
    @Environment(\.dismiss) private var dismiss
    @LocalState private var draft: RuleTemplate
    @LocalState private var section = 0
    @LocalState private var apply = false
    @LocalState private var previewID: UUID?
    @LocalState private var issue: String?
    private var linked: [Profile] { client.library.linked(draft.id) }
    private var choices: [Profile] {
        var items = client.profiles
        for c in client.library.pending where !c.needsSource && !items.contains(where: { $0.id == c.profile.id }) {
            items.append(c.profile)
        }
        return items
    }
    init(client: Client, initial: RuleTemplate, closeLibrary: @escaping () -> Void) {
        self.client = client
        self.closeLibrary = closeLibrary
        _draft = LocalState(initialValue: initial)
        _previewID = LocalState(initialValue: client.library.linked(initial.id).first?.id)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.title).font(InterfaceFont.sheetTitle).lineLimit(1)
            Picker("", selection: $section) {
                Text(L10n.t("template.details")).tag(0)
                Text(L10n.t("template.groups")).tag(1)
                Text(L10n.t("template.rules")).tag(2)
                Text(L10n.t("template.packs")).tag(3)
                Text(L10n.t("template.advanced")).tag(4)
                Text(L10n.t("template.preview")).tag(5)
            }.pickerStyle(.segmented).labelsHidden()
            if section == 5 {
                preview
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch section {
                        case 1: groups
                        case 2: rules
                        case 3: feeds
                        case 4: dns
                        default: details
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(4).disabled(draft.readOnly)
                }
            }
            if let issue { Text(issue).foregroundStyle(.red) }
            HStack {
                if draft.readOnly {
                    Text(L10n.t("template.readonly")).foregroundStyle(.secondary)
                } else if draft.id == client.active.template?.id {
                    Toggle(L10n.t("template.activeNow"), isOn: $apply)
                }
                Spacer()
                Button(L10n.t("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                if !draft.readOnly {
                    Button(L10n.t("common.save")) {
                        do {
                            draft.upstreams.removeAll { $0.isEmpty }
                            draft.exceptions.removeAll { $0.isEmpty }
                            try client.publish(draft, apply: apply)
                            dismiss()
                            if apply { closeLibrary() }
                        } catch { issue = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction).disabled(
                        client.busy || client.refreshingTemplate == draft.id)
                }
            }
        }.padding(22).frame(width: 775, height: 590)
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("template.name")).font(.headline)
            TextField(L10n.t("template.name"), text: $draft.name).modifier(FieldSurface())
            Text(L10n.t("template.summary")).font(.headline)
            TextField(L10n.t("template.summary"), text: $draft.summary, axis: .vertical).lineLimit(2...5).modifier(
                FieldSurface())
            Text(L10n.t("template.linked")).font(.headline)
            Text(linked.isEmpty ? "—" : L10n.listJoin(linked.map(\.displayName)))
            Text(L10n.t("template.order")).foregroundStyle(.secondary)
            if !draft.readOnly {
                DisclosureGroup(L10n.t("template.builtInDiff")) {
                    let latest = RuleTemplate.balanced
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow {
                            Text(draft.title)
                            Text(latest.title)
                        }
                        GridRow {
                            Text(draft.groups.map(\.name).joined(separator: ", "))
                            Text(latest.groups.map(\.name).joined(separator: ", "))
                        }
                        GridRow {
                            Text(draft.upstreams.joined(separator: ", "))
                            Text(latest.upstreams.joined(separator: ", "))
                        }
                        GridRow {
                            Text("Fake-IP · " + String(draft.fakeIP))
                            Text("Fake-IP · " + String(latest.fakeIP))
                        }
                    }
                    Button(L10n.t("template.adopt")) { draft.adoptDefaults() }
                }
            }
        }
    }
    private var preview: some View {
        let source = choices.first { $0.id == previewID }
        let sample = Profile(
            name: "Example", yaml: "proxies: [{name: Example, type: socks5, server: 192.0.2.1, port: 1080}]")
        let profile = client.library.configured(
            source ?? sample, template: draft, inheritHosts: source.map { client.library.trusts($0) } ?? false)
        return VStack(alignment: .leading) {
            Picker(L10n.t("template.linked"), selection: $previewID) {
                Text(L10n.t("template.sample")).tag(nil as UUID?)
                ForEach(choices) { Text($0.displayName).tag(Optional($0.id)) }
            }
            TemplatePreview(client: client, profile: profile, previous: source)
            Spacer(minLength: 0)
        }
    }

    private func moveButtons<T>(_ array: Binding<[T]>, at i: Int, removable: Bool) -> some View {
        HStack(spacing: 7) {
            Button {
                array.wrappedValue.swapAt(i, i - 1)
            } label: {
                Image(systemName: "arrow.up")
            }
            .disabled(i == 0).help(L10n.t("template.up"))
            Button {
                array.wrappedValue.swapAt(i, i + 1)
            } label: {
                Image(systemName: "arrow.down")
            }
            .disabled(i + 1 >= array.wrappedValue.count).help(L10n.t("template.down"))
            Button {
                array.wrappedValue.remove(at: i)
            } label: {
                Image(systemName: "minus.circle")
            }
            .disabled(!removable).help(L10n.t("common.delete"))
        }.buttonStyle(.borderless)
    }

    private func targetOptions(_ group: RouteGroup) -> [String] {
        if group.kind == .main {
            return ["DIRECT", "REJECT"] + draft.groups.filter { $0.kind == .auto }.map(\.name)
        }
        return Array(Set(draft.targets.filter { $0 != group.name && !$0.isEmpty })).sorted()
    }
    @ViewBuilder private var groups: some View {
        ForEach($draft.groups) { $group in
            HStack {
                TextField(L10n.t("template.groupName"), text: $group.name)
                if group.kind != .auto {
                    Picker(L10n.t("ruleEditor.policy"), selection: $group.target) {
                        Text(L10n.t("template.first")).tag("")
                        ForEach(targetOptions(group), id: \.self) { Text($0).tag($0) }
                    }.frame(width: 280)
                } else {
                    Text("url-test").frame(width: 280)
                }
                if let i = draft.groups.firstIndex(where: { $0.id == group.id }) {
                    moveButtons($draft.groups, at: i, removable: ![.auto, .main, .final].contains(group.kind))
                }
            }
        }
        Button(L10n.t("template.addGroup"), systemImage: "plus") {
            draft.groups.append(
                RouteGroup(name: L10n.t("template.unnamed") + " \(draft.groups.count+1)", target: "DIRECT"))
        }
    }

    @ViewBuilder private var rules: some View {
        Text(L10n.t("template.order")).foregroundStyle(.secondary)
        ForEach($draft.rules) { $rule in
            HStack {
                Toggle("", isOn: $rule.enabled).labelsHidden()
                Picker(
                    L10n.t("template.ruleType"),
                    selection: Binding(
                        get: { rule.expression.components(separatedBy: ",").first ?? "DOMAIN" },
                        set: {
                            rule.expression =
                                $0 + "," + String(rule.expression.drop(while: { $0 != "," }).dropFirst())
                        }
                    )
                ) {
                    ForEach(
                        [
                            "DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD", "IP-CIDR", "IP-CIDR6", "PROCESS-NAME",
                            "DST-PORT",
                        ], id: \.self
                    ) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 145)
                TextField(
                    "example.com",
                    text: Binding(
                        get: { String(rule.expression.drop(while: { $0 != "," }).dropFirst()) },
                        set: {
                            rule.expression =
                                (rule.expression.components(separatedBy: ",").first ?? "DOMAIN") + "," + $0
                        }))
                Toggle("no-resolve", isOn: $rule.noResolve)
                Picker(L10n.t("ruleEditor.policy"), selection: $rule.target) {
                    ForEach(Array(Set(draft.targets)).sorted(), id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 145)
                if let i = draft.rules.firstIndex(where: { $0.id == rule.id }) {
                    moveButtons($draft.rules, at: i, removable: true)
                }
            }
        }
        Button(L10n.t("template.addRule"), systemImage: "plus") {
            draft.rules.append(SharedRule(expression: "DOMAIN-SUFFIX,example.com", target: "DIRECT"))
        }
        DisclosureGroup(L10n.t("template.seeds")) {
            Text(draft.routing.dropFirst(draft.rules.filter(\.enabled).count).joined(separator: "\n"))
                .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
        }
    }

    @ViewBuilder private var feeds: some View {
        Text(L10n.t("template.feedNote")).foregroundStyle(.secondary)
        Picker(L10n.t("profiles.autoUpdate"), selection: $draft.updateHours) {
            Text(L10n.t("common.manual")).tag(0)
            ForEach([6, 12, 24, 48, 168], id: \.self) { Text(L10n.t("count.everyHours", $0)).tag($0) }
        }.frame(width: 290)
        ForEach(draft.feeds, id: \.self) { key in
            HStack {
                Toggle(
                    key,
                    isOn: Binding(
                        get: { !draft.disabled.contains(key) },
                        set: { value in
                            if value { draft.disabled.remove(key) } else { draft.disabled.insert(key) }
                        }))
                if let url = try? RulePack.source(key) {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                }
                Spacer()
                if client.library.feedFailures?[draft.id]?.contains(key) == true {
                    Text(L10n.t("template.unchanged")).foregroundStyle(.orange)
                }
                Text(draft.packs[key].map { L10n.t("count.items", $0.count) } ?? L10n.t("template.seeds"))
            }
        }
    }
    private func lines(_ values: Binding<[String]>) -> Binding<String> {
        Binding(
            get: { values.wrappedValue.joined(separator: "\n") },
            set: { values.wrappedValue = $0.components(separatedBy: "\n") })
    }
    @ViewBuilder private var dns: some View {
        Text(L10n.t("template.upstreams"))
        TextEditor(text: lines($draft.upstreams)).font(.system(.body, design: .monospaced)).frame(height: 90)
        HStack(spacing: 25) {
            Toggle("Fake-IP", isOn: $draft.fakeIP)
            Toggle("IPv6", isOn: $draft.ipv6)
            Toggle(L10n.t("template.sniff"), isOn: $draft.sniff)
        }
        Text(L10n.t("template.exceptions"))
        TextEditor(text: lines($draft.exceptions)).font(.system(.body, design: .monospaced)).frame(height: 140)
    }
}

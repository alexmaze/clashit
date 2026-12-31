import ClashCore
import ClashL10n
import SwiftUI

struct RuleResourcesView: View {
    let client: Client
    let revision: UUID
    let refreshID: Int
    @Environment(\.liveUpdates) private var visible
    @LocalState private var inventory: RuleResourceStore.Inventory?
    @LocalState private var issue: String?
    @LocalState private var templates = false

    private enum Request {
        case remote([String], Process)
        case packs(RuleTemplate)
    }
    private struct ReadKey: Equatable {
        let visible: Bool
        let refresh: Int
        let running: Bool
    }

    private var state: RuleResources { client.ruleResources }
    private var profile: Profile? { try? client.library.proposed(revision) }
    private var running: Bool {
        client.running && client.launch?.revision == revision && client.active.revision == revision
    }
    private var live: RuleSnapshot? {
        running && state.live?.revision == revision ? state.live : nil
    }
    private var remote: Set<String> {
        guard live != nil, let launch = client.launch, client.active.template == nil else { return [] }
        return launch.audit.remoteRules
    }
    private var locked: Bool {
        client.busy || state.isUpdating || client.refreshingTemplate != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let issue {
                Text(issue).foregroundStyle(.orange)
            } else if let inventory {
                summary(inventory)
                if let template = profile?.template { templateBar(template) }
                if inventory.sources.isEmpty {
                    Text(L10n.t("resources.empty")).foregroundStyle(Ink.sub).padding(.vertical)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(inventory.sources) { source in
                            row(source, inventory)
                            Hairline()
                        }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: ReadKey(visible: visible, refresh: refreshID, running: running)) {
            guard visible else { return }
            if running { state.refresh(client) }
        }
        .task(id: InventoryKey(visible: visible, refresh: refreshID, generation: state.generation)) {
            if visible { await read() }
        }
        .sheet(isPresented: $templates) { TemplateLibraryView(client: client).themedSheet() }
    }

    private func confirm(_ item: Request) {
        let target: ResourceRequest.Target
        let message: String
        switch item {
        case .remote(let names, _):
            target = .rules(names)
            message =
                L10n.t("resources.confirm", profile?.displayName ?? "", names.count) + "\n"
                + L10n.t("providers.updateConfirmMessage")
        case .packs(let draft):
            target = .template(draft)
            let linked = client.library.linked(draft.id).map(\.displayName)
            message = L10n.t("resources.confirmTemplate", draft.title, L10n.listJoin(linked))
        }
        client.resourceUpdates.prompt = ResourceRequest(
            revision: revision, target: target,
            title: L10n.t("resources.confirmTitle"), message: message, standard: { perform(item) })
    }

    private struct InventoryKey: Equatable {
        let visible: Bool
        let refresh: Int
        let generation: Int
    }

    private func read() async {
        guard let profile else {
            issue = L10n.t("geo.changed")
            return
        }
        do {
            let result = try await state.store.inventory(profile, revision: revision, previous: inventory)
            guard !Task.isCancelled else { return }
            inventory = result
            issue = nil
        } catch {
            guard !Task.isCancelled else { return }
            issue = LogEntry(error.localizedDescription).text
        }
    }

    private func perform(_ item: Request) {
        guard !locked, client.managesGeo(revision) else { return }
        switch item {
        case .remote(let names, let process):
            if state.update(client, revision: revision, names: names, process: process) == nil {
                client.toast(L10n.t("geo.changed"))
            }
        case .packs(let draft):
            guard profile?.template == draft, client.library.templates.contains(draft),
                !draft.readOnly, client.profiles.contains(where: { $0.revision == revision })
            else {
                client.toast(L10n.t("geo.changed"))
                return
            }
            client.refreshPacks(draft)
        }
    }

    private func summary(_ data: RuleResourceStore.Inventory) -> some View {
        let available = remote
        let names = data.sources.compactMap { source in
            source.type == "http" && available.contains(source.id) && live?.records[source.id] != nil
                ? source.id : nil
        }
        return Panel(padding: 14) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    if live != nil {
                        HStack {
                            Label(L10n.t("resources.live"), systemImage: "checkmark.circle.fill").foregroundStyle(
                                Ink.green)
                            Text(L10n.t("resources.count", data.sources.count)).foregroundStyle(Ink.sub)
                        }
                    } else if let snapshot = data.snapshot {
                        Text(
                            L10n.t(
                                running ? "resources.history" : "resources.offline", L10n.date(snapshot.captured)))
                    } else {
                        Text(L10n.t(running ? "resources.noLive" : "resources.noSnapshot"))
                    }
                    if state.interrupted == revision {
                        Text(L10n.t("resources.interrupted")).foregroundStyle(.orange)
                    }
                    if running {
                        if let message = state.loadIssue ?? state.batchIssue {
                            Text(message).foregroundStyle(.orange)
                        }
                        if let name = state.updating, state.submitted.count + state.failedCount < state.total {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(
                                    L10n.t(
                                        "resources.progress", state.submitted.count + state.failedCount,
                                        state.total, name)
                                ).lineLimit(2)
                            }
                        } else if state.total > 0 {
                            Text(L10n.t("resources.result", state.submitted.count, state.failedCount))
                                .foregroundStyle(Ink.sub)
                        }
                    }
                }
                Spacer(minLength: 4)
                if !names.isEmpty, let item = client.launch {
                    Button(L10n.t("resources.all"), systemImage: "arrow.triangle.2.circlepath") {
                        confirm(.remote(names, item.process))
                    }.buttonStyle(.borderedProminent).disabled(locked)
                }
            }
        }
    }

    private func templateBar(_ template: RuleTemplate) -> some View {
        let latest = client.library.templates.first { $0.id == template.id }
        let canUpdate =
            !template.readOnly && latest == template && client.profiles.contains { $0.revision == revision }
        let missing = template.feeds.filter { !template.disabled.contains($0) && template.packs[$0] == nil }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(template.title).font(InterfaceFont.sectionTitle).lineLimit(2)
                Spacer()
                Button(L10n.t("template.library")) { templates = true }.disabled(client.busy || !client.canSave)
                if canUpdate {
                    Button(L10n.t("resources.packs")) { confirm(.packs(template)) }
                        .disabled(locked || template.feeds.allSatisfy { template.disabled.contains($0) })
                }
            }.buttonStyle(LightButtonStyle())
            if let latest, latest.version > template.version {
                HStack {
                    Text(L10n.t("resources.pending", latest.title)).foregroundStyle(Ink.active)
                    if let saved = client.profiles.first(where: { $0.revision == revision }) {
                        Button(L10n.t("template.review")) { client.activate(saved, retry: true) }
                            .buttonStyle(LightButtonStyle()).disabled(locked || !client.canSave)
                    }
                }
            }
            if !missing.isEmpty {
                Text(L10n.t("resources.missing", L10n.listJoin(missing))).foregroundStyle(.orange)
            }
            if client.refreshingTemplate == template.id {
                ProgressView().controlSize(.small)
            } else if let checked = client.library.feedChecks?[template.id] {
                Text(L10n.t("resources.checked", L10n.date(checked))).foregroundStyle(Ink.sub)
                if let failed = client.library.feedFailures?[template.id], !failed.isEmpty {
                    Text(L10n.t("resources.failed", L10n.listJoin(failed))).foregroundStyle(.orange)
                }
            }
        }
    }

    private func cacheText(_ cache: RuleCache) -> String {
        switch cache {
        case .file(let info): L10n.t("resources.file", bytes(info.size), L10n.date(info.modified))
        case .missing: L10n.t("resources.fileMissing")
        case .unknown: L10n.t("resources.unknown")
        case .none: ""
        }
    }

    private func row(_ source: OfflineProfile.RuleSource, _ data: RuleResourceStore.Inventory) -> some View {
        let record = (live ?? data.snapshot)?.records[source.id]
        let inline = source.type == "inline"
        let kind =
            source.packCount != nil
            ? L10n.t("resources.template") : inline ? L10n.t("resources.inline") : source.type.uppercased()
        let detail = [kind, source.format?.uppercased(), source.behavior].compactMap { $0 }.joined(separator: " · ")
        let failure = running ? state.failures[source.id] : nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.id).font(InterfaceFont.sectionTitle).lineLimit(1).truncationMode(.middle).help(
                        source.id)
                    Text(detail).foregroundStyle(Ink.sub).font(.caption)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    if let count = record?.count {
                        Text(L10n.t("count.items", count))
                    } else if let count = source.packCount {
                        Text(L10n.t("resources.archive", count))
                    } else {
                        Text("—")
                    }
                    Text(
                        source.type == "http"
                            ? L10n.t("resources.updated", record?.updated.map { L10n.date($0) } ?? "—")
                            : L10n.t("resources.pinned")
                    )
                    .font(.caption).foregroundStyle(Ink.sub)
                }.monospacedDigit()
                if source.type == "http", remote.contains(source.id), record != nil, let item = client.launch {
                    Button(L10n.t(failure == nil ? "geo.update" : "common.retry")) {
                        confirm(.remote([source.id], item.process))
                    }.buttonStyle(LightButtonStyle()).disabled(locked)
                }
            }
            Group {
                if !inline {
                    Text(cacheText(data.caches[source.id] ?? .unknown)).foregroundStyle(Ink.sub)
                }
                if live != nil && record == nil {
                    Text(L10n.t("resources.unloaded")).foregroundStyle(.orange)
                } else if let failure {
                    Text(failure).foregroundStyle(.orange).lineLimit(2).help(failure)
                } else if running && state.submitted.contains(source.id) {
                    Text(L10n.t("resources.submitted")).foregroundStyle(Ink.sub)
                }
            }.font(.caption)
        }.padding(.vertical, 10)
    }
}

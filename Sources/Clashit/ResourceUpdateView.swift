import ClashCore
import ClashL10n
import SwiftUI

struct ResourceUpdateSheet: View {
    let client: Client
    let request: ResourceRequest
    @Environment(\.dismiss) private var dismiss
    @LocalState private var pinned = false
    @LocalState private var groups = [NodeGroup]()
    @LocalState private var loading = true
    @LocalState private var issue: String?
    @LocalState private var search = ""
    @LocalState private var selected: ResourceNode?
    @LocalState private var expanded = Set<UUID>()

    private struct NodeGroup: Identifiable, Sendable {
        let id: UUID
        let title: String
        let nodes: [ResourceNode]
    }

    private var specific: Bool { pinned || request.standard == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.title).font(.title3.bold())
            Text(request.message).fixedSize(horizontal: false, vertical: true)
            if let profile = try? client.library.proposed(request.revision) {
                Text(L10n.t("updateProxy.target", profile.displayName)).foregroundStyle(Ink.sub)
            }
            if request.standard != nil {
                Picker(L10n.t("updateProxy.route"), selection: $pinned) {
                    Text(L10n.t("updateProxy.default")).tag(false)
                    Text(L10n.t("updateProxy.pin")).tag(true)
                }.pickerStyle(.segmented)
            }
            if specific {
                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if loading {
                    ProgressView().controlSize(.small)
                } else {
                    TextField(L10n.t("updateProxy.search"), text: $search)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(groups) { group in
                                let matches = group.nodes.filter {
                                    search.isEmpty || $0.id.name.localizedCaseInsensitiveContains(search)
                                        || group.title.localizedCaseInsensitiveContains(search)
                                        || $0.id.provider?.localizedCaseInsensitiveContains(search) == true
                                }
                                if search.isEmpty || !matches.isEmpty {
                                    DisclosureGroup(
                                        isExpanded: Binding(
                                            get: { !search.isEmpty || expanded.contains(group.id) },
                                            set: { open in
                                                if open {
                                                    expanded.insert(group.id)
                                                } else {
                                                    expanded.remove(group.id)
                                                }
                                            })
                                    ) {
                                        if matches.isEmpty {
                                            Text(L10n.t("updateProxy.empty")).foregroundStyle(Ink.sub)
                                        }
                                        ForEach(matches) { node in
                                            Button {
                                                selected = node
                                            } label: {
                                                HStack {
                                                    Image(
                                                        systemName: selected?.id == node.id
                                                            ? "checkmark.circle.fill" : "circle")
                                                    Text(
                                                        node.id.name.isEmpty ? node.id.provider ?? "" : node.id.name
                                                    ).lineLimit(1)
                                                    Spacer()
                                                    Text(
                                                        node.issue
                                                            ?? [
                                                                node.id.provider,
                                                                L10n.t(
                                                                    node.cached
                                                                        ? "updateProxy.cached"
                                                                        : "updateProxy.independent"),
                                                            ].compactMap { $0 }.joined(separator: " · ")
                                                    )
                                                    .font(.caption).foregroundStyle(Ink.sub)
                                                }.padding(.vertical, 4).contentShape(Rectangle())
                                            }.buttonStyle(.plain).disabled(node.issue != nil)
                                        }
                                    } label: {
                                        Text(group.title).font(.headline)
                                    }
                                }
                            }
                        }.padding(6)
                    }.frame(height: 200)
                    if let selected, let group = groups.first(where: { $0.id == selected.id.revision }) {
                        Text(L10n.t("updateProxy.outlet", group.title, selected.id.name)).foregroundStyle(
                            Ink.active)
                    }
                }
                Text(L10n.t("updateProxy.note")).font(.callout).foregroundStyle(Ink.sub).fixedSize(
                    horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L10n.t("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.t(request.standard == nil ? "common.retry" : "providers.updateConfirmAction")) {
                    dismiss()
                    if specific {
                        if let selected { client.resourceUpdates.start(client, request, node: selected) }
                    } else {
                        request.standard?()
                    }
                }.keyboardShortcut(.defaultAction).disabled(
                    client.busy || (specific && (selected == nil || issue != nil || loading)))
            }
        }.padding(22).frame(width: 490)
            .task(id: specific) {
                guard specific else { return }
                loading = true
                issue = nil
                selected = nil
                guard !client.tunnel.active else {
                    issue = L10n.t("updateProxy.network")
                    return
                }
                guard let profile = try? client.library.proposed(request.revision) else {
                    issue = L10n.t("geo.changed")
                    return
                }
                let current = client.library.current?.revision
                let profiles = client.profiles.sorted { $0.revision == current && $1.revision != current }
                let folder = client.directory
                let port = client.port
                let request = self.request
                do {
                    let list = try await Task.detached {
                        try request.validate(profile)
                        return profiles.compactMap { source -> NodeGroup? in
                            guard let id = source.revision else { return nil }
                            let nodes = (try? ResourceNode.list(source, directory: folder, port: port)) ?? []
                            return NodeGroup(id: id, title: source.displayName, nodes: nodes)
                        }
                    }.value
                    guard !Task.isCancelled else { return }
                    groups = list
                    if let current { expanded.insert(current) }
                    if list.isEmpty { issue = L10n.t("updateProxy.empty") }
                } catch { issue = L10n.t("updateProxy.unsupported") }
                loading = false
            }
    }
}

struct ResourceUpdateStatus: View {
    let client: Client
    let revision: UUID
    var state: ResourceUpdates { client.resourceUpdates }
    var body: some View {
        if let text = state.status {
            HStack {
                if state.task != nil { ProgressView().controlSize(.small) }
                Text(text).font(.callout)
                Spacer()
                if let task = state.task {
                    Button(L10n.t("common.cancel")) { task.cancel() }
                } else {
                    if let retry = state.retry {
                        Button(L10n.t("updateProxy.retry")) { state.prompt = retry }.disabled(client.busy)
                    }
                    Button {
                        state.clear()
                    } label: {
                        Image(systemName: "xmark")
                    }.accessibilityLabel(L10n.t("updateProxy.close"))
                }
            }
        }
        if let count = state.pending[revision] {
            HStack {
                Label(L10n.t("updateProxy.pending", count), systemImage: "clock")
                Spacer()
                if client.running && client.active.revision == revision {
                    Button(L10n.t("updateProxy.now")) { state.restart = revision }
                }
                Button(L10n.t("updateProxy.discard")) {
                    do {
                        try ResourceStaging(directory: client.directory, revision: revision).discard()
                        state.pending[revision] = nil
                        if state.retry?.revision == revision { state.clear() }
                    } catch { client.report(error) }
                }
            }.disabled(client.busy)
        }
    }
}

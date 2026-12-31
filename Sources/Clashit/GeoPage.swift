import ClashCore
import ClashL10n
import SwiftUI

extension Client {
    func showGeo(_ revision: UUID?) {
        resourceTab = .geo
        geoRevision = revision
        page = .geo
    }

    func managesGeo(_ revision: UUID) -> Bool {
        profiles.contains { $0.revision == revision }
            || library.pending.contains { $0.id == revision && !$0.needsSource }
    }
}

struct GeoPage: View {
    let client: Client
    private struct Target: Identifiable {
        let id: UUID
        let title: String
    }
    private enum Action {
        case updateRunning, download, check
        case load(URL)
        case trash
    }
    private struct Request {
        let target: Target
        let database: GeoDatabase
        let info: GeoStore.Info?
        let action: Action
        var title: String {
            switch action {
            case .updateRunning: L10n.t("geo.liveUpdate")
            case .download: L10n.t(info == nil ? "geo.download" : "geo.update")
            case .check: L10n.t("geo.verify")
            case .load: L10n.t("geo.import")
            case .trash: L10n.t("geo.trash")
            }
        }
    }

    @LocalState private var files: [GeoDatabase: GeoStore.Info] = [:]
    @LocalState private var unavailable: Set<GeoDatabase> = []
    @LocalState private var request: Request?
    @LocalState private var working: Request?
    @LocalState private var referenced: Set<GeoDatabase> = []
    @LocalState private var validation: Task<Data, Error>?
    @LocalState private var refreshID = 0
    @LocalState private var checked: Set<GeoDatabase> = []

    private var targets: [Target] {
        var result = client.profiles.compactMap { profile -> Target? in
            guard let id = profile.revision else { return nil }
            let suffix = id == client.library.current?.revision ? " · " + L10n.t("profiles.badge.active") : ""
            return Target(id: id, title: profile.displayName + suffix)
        }
        for pending in client.library.pending where !pending.needsSource {
            let title =
                pending.profile.displayName + " · " + L10n.t("geo.pending") + " · " + L10n.date(pending.received)
            result.append(Target(id: pending.id, title: title))
        }
        return result
    }

    private var target: Target? {
        let options = targets
        return options.first { $0.id == client.geoRevision }
            ?? options.first { $0.id == client.library.current?.revision } ?? options.first
    }

    private func isLive(_ id: UUID) -> Bool {
        client.launch != nil && client.active.revision == id
    }

    var body: some View {
        Group {
            if let target {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        toolbar(target).disabled(client.busy)
                        ResourceUpdateStatus(client: client, revision: target.id)
                        if client.resourceTab == .rules {
                            RuleResourcesView(client: client, revision: target.id, refreshID: refreshID)
                                .id(target.id)
                        } else {
                            Panel(padding: 16) {
                                HStack(spacing: 18) {
                                    metric("geo.files", "\(files.count) / \(GeoDatabase.allCases.count)")
                                    Divider()
                                    metric("geo.storage", bytes(files.values.reduce(0) { $0 + $1.size }))
                                    Divider()
                                    metric(
                                        "geo.lastModified",
                                        files.values.map(\.modified).max().map { L10n.date($0) } ?? "—")
                                }.fixedSize(horizontal: false, vertical: true)
                            }
                            VStack(spacing: 0) {
                                ForEach(GeoDatabase.allCases) { database in
                                    row(database, target).disabled(client.busy)
                                    if database != GeoDatabase.allCases.last { Hairline() }
                                }
                            }
                            if let working {
                                HStack {
                                    ProgressView().controlSize(.small)
                                    Text(working.title)
                                    if let validation {
                                        Text(working.database.title)
                                        Spacer()
                                        Button(L10n.t("common.cancel")) { validation.cancel() }
                                    }
                                }.foregroundStyle(Ink.sub)
                            }
                            Label(
                                L10n.t(isLive(target.id) ? "geo.liveNote" : "geo.note"), systemImage: "info.circle"
                            )
                            .font(.callout).foregroundStyle(Ink.sub).fixedSize(horizontal: false, vertical: true)
                        }
                    }.padding(20)
                }
                .task(id: client.resourceTab == .geo ? target.id : nil) {
                    guard client.resourceTab == .geo else { return }
                    reload()
                    referenced = []
                    guard let profile = try? client.library.proposed(target.id) else { return }
                    let refs = await Task.detached {
                        (try? OfflineProfile(profile)).map(GeoDatabase.referenced) ?? []
                    }.value
                    if !Task.isCancelled { referenced = refs }
                }
                .onChange(of: client.busy) {
                    if !client.busy && client.resourceTab == .geo { reload(keepChecks: true) }
                }
            } else {
                EmptyState(.feature("globe.asia.australia"), L10n.t("geo.empty"), note: L10n.t("geo.emptyNote")) {
                    Button(L10n.t("page.profiles")) { client.page = .profiles }
                }
            }
        }
        .sheet(item: Binding(get: { client.resourceUpdates.prompt }, set: { client.resourceUpdates.prompt = $0 })) {
            item in
            ResourceUpdateSheet(client: client, request: item).themedSheet()
        }
        .alert(
            L10n.t("updateProxy.ready"),
            isPresented: Binding(
                get: { client.resourceUpdates.restart != nil },
                set: { if !$0 { client.resourceUpdates.restart = nil } }),
            presenting: client.resourceUpdates.restart
        ) { revision in
            Button(L10n.t("updateProxy.now")) {
                client.job(L10n.t("updateProxy.restarting")) { try await client.applyResources(revision) }
            }
            Button(L10n.t("updateProxy.later"), role: .cancel) {}
        } message: { _ in
            Text(L10n.t("updateProxy.restartNote"))
        }
        .alert(
            request?.title ?? "", isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
            presenting: request
        ) { item in
            Button(item.title, role: isTrash(item.action) ? .destructive : nil) { perform(item) }
            Button(L10n.t("common.cancel"), role: .cancel) {}
        } message: { item in
            switch item.action {
            case .updateRunning: Text(L10n.t("diagnostics.updateGeoConfirm"))
            case .trash: Text(L10n.t("geo.trashNote", item.target.title, item.database.rawValue))
            default: Text(L10n.t("geo.replaceNote", item.target.title, item.database.rawValue))
            }
        }
    }

    private func confirm(_ item: Request) {
        let live: Bool
        if case .updateRunning = item.action { live = true } else { live = false }
        let dbs =
            live ? GeoDatabase.allCases.filter { files[$0] != nil || referenced.contains($0) } : [item.database]
        let message =
            live
            ? L10n.t("diagnostics.updateGeoConfirm") + "\n" + L10n.listJoin(dbs.map(\.title))
            : L10n.t("geo.replaceNote", item.target.title, item.database.rawValue)
        client.resourceUpdates.prompt = ResourceRequest(
            revision: item.target.id, target: .geo(dbs, live: live),
            title: item.title, message: message, standard: { perform(item) })
    }

    private func isTrash(_ action: Action) -> Bool {
        if case .trash = action { return true }
        return false
    }

    private func toolbar(_ target: Target) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TextSegments(
                label: L10n.t("resources.title"),
                selection: Binding(get: { client.resourceTab }, set: { client.resourceTab = $0 }),
                options: [.geo, .rules]
            ) { L10n.t($0 == .geo ? "page.geo" : "template.packs") }
            HStack(spacing: 9) {
                Label(L10n.t("geo.version"), systemImage: "doc.text").foregroundStyle(Ink.sub)
                Picker(
                    L10n.t("page.profiles"),
                    selection: Binding(get: { target.id }, set: { client.geoRevision = $0 })
                ) {
                    ForEach(targets) { profile in Text(profile.title).tag(profile.id) }
                }.labelsHidden().frame(maxWidth: 270, alignment: .leading)
                Spacer()
                Button {
                    if client.resourceTab == .geo { reload() } else { refreshID += 1 }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(LightButtonStyle()).help(L10n.t("resources.refresh")).accessibilityLabel(
                    L10n.t("resources.refresh"))
                if client.resourceTab == .geo, isLive(target.id) {
                    Button(L10n.t("geo.liveUpdate"), systemImage: "arrow.triangle.2.circlepath") {
                        confirm(Request(target: target, database: .country, info: nil, action: .updateRunning))
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func metric(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t(key)).font(.callout).foregroundStyle(Ink.sub)
            Text(value).font(.system(size: 16, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(
                0.78)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ db: GeoDatabase, _ target: Target) -> some View {
        let info = files[db]
        let locked = isLive(target.id) && info != nil
        let blocked = unavailable.contains(db)
        func action(_ kind: Action) -> Request { Request(target: target, database: db, info: info, action: kind) }
        return HStack(spacing: 12) {
            Image(systemName: db.icon).font(.system(size: 19)).foregroundStyle(Ink.active)
                .frame(width: 38, height: 38).background(Ink.selected, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(db.title).font(InterfaceFont.sectionTitle)
                    Text(db.rawValue).font(.system(.caption, design: .monospaced)).foregroundStyle(Ink.sub)
                    if referenced.contains(db) {
                        Text(L10n.t("geo.referenced")).font(.caption).foregroundStyle(Ink.active)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Ink.selected, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(db.description).font(.callout).foregroundStyle(Ink.sub)
            }
            Spacer(minLength: 4)
            if blocked {
                Text(L10n.t("geo.blocked")).foregroundStyle(.orange)
            } else if let info {
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 4) {
                        if checked.contains(db) {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(Ink.green)
                                .help(L10n.t("geo.verified"))
                        }
                        Text(bytes(info.size)).monospacedDigit()
                    }
                    Text(L10n.date(info.modified)).font(.caption).foregroundStyle(Ink.sub)
                }.fixedSize()
            } else {
                Text(L10n.t("geo.missing")).font(.callout).foregroundStyle(Ink.quiet)
            }
            Button(L10n.t(info == nil ? "geo.download" : "geo.verify")) {
                if info == nil { confirm(action(.download)) } else { perform(action(.check)) }
            }.frame(minWidth: 62).disabled(blocked)
            Menu {
                if !locked {
                    if info != nil { Button(L10n.t("geo.update")) { confirm(action(.download)) } }
                    Button(L10n.t("geo.import")) {
                        let picker = NSOpenPanel()
                        picker.message = L10n.t("geo.choose", db.rawValue)
                        guard picker.runModal() == .OK, let file = picker.url else { return }
                        if info == nil { perform(action(.load(file))) } else { request = action(.load(file)) }
                    }
                }
                if info != nil {
                    Button(L10n.t("geo.reveal")) {
                        if let file = try? GeoStore(directory: client.directory, revision: target.id).file(db) {
                            NSWorkspace.shared.activateFileViewerSelecting([file])
                        }
                    }
                    if !locked {
                        Divider()
                        Button(L10n.t("geo.trash"), role: .destructive) { request = action(.trash) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(blocked)
            .accessibilityLabel(L10n.t("geo.actions", db.title))
        }.padding(.vertical, 15)
    }

    private func reload(keepChecks: Bool = false) {
        guard let target else { return }
        let store = GeoStore(directory: client.directory, revision: target.id)
        if !keepChecks { checked = [] }
        unavailable = []
        for db in GeoDatabase.allCases {
            let old = files[db]
            do { files[db] = try store.info(db) } catch {
                files[db] = nil
                unavailable.insert(db)
            }
            if old != files[db] { checked.remove(db) }
        }
    }

    private func perform(_ item: Request) {
        let id = item.target.id
        let db = item.database
        let store = GeoStore(directory: client.directory, revision: id)
        guard !client.busy, client.managesGeo(id), target?.id == id else { return }
        working = item
        client.job(item.title) {
            defer { working = nil }
            if case .updateRunning = item.action {
                guard let launch = client.launch, isLive(id) else { throw Problem(L10n.t("geo.changed")) }
                try await launch.api.updateGeo()
                checked = []
                client.toast(L10n.t("diagnostics.toast.updatedGeo"))
                return
            }
            guard try store.info(db) == item.info else { throw Problem(L10n.t("geo.changed")) }
            if case .trash = item.action {
                guard !isLive(id), let info = item.info else { throw Problem(L10n.t("geo.changed")) }
                try store.trash(db, expected: info)
                client.toast(L10n.t("geo.removed", db.title))
                return
            }
            let source: URL?
            switch item.action {
            case .load(let file): source = file
            case .check: source = try store.file(db)
            default: source = nil
            }
            checked.remove(db)
            let path = try await client.kernel.verifiedPath()
            let task = Task { try await store.validated(db, source: source, core: path) }
            validation = task
            defer { validation = nil }
            let data: Data
            do { data = try await task.value } catch is CancellationError { return }
            guard !task.isCancelled else { return }
            guard client.managesGeo(id), try store.info(db) == item.info else {
                throw Problem(L10n.t("geo.changed"))
            }
            if case .check = item.action {
                checked.insert(db)
                client.toast(L10n.t("geo.verifiedName", db.title))
            } else {
                guard !isLive(id) || item.info == nil else { throw Problem(L10n.t("geo.changed")) }
                try store.install(data, database: db, replacing: item.info)
                reload(keepChecks: true)
                checked.insert(db)
                client.toast(L10n.t("geo.saved", db.title))
            }
        }
    }
}

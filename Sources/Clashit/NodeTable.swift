import ClashCore
import ClashL10n
import SwiftUI

/// Contains only fields that affect the order or number of rows.
struct NodeGroup: Equatable {
    let name: String
    let type: String
    let names: [String]

    static func sections(
        _ groups: [Proxy], groupFilter: String, query: String, delays: [String: Int]?
    ) -> [Self] {
        groups.compactMap { group in
            guard groupFilter.isEmpty || group.name == groupFilter else { return nil }
            guard var names = group.all else { return nil }
            if !query.isEmpty { names = names.filter { $0.localizedCaseInsensitiveContains(query) } }
            guard !names.isEmpty else { return nil }
            if let delays {
                func rank(_ name: String) -> Int {
                    guard let value = delays[name], value > 0 else { return .max }
                    return value
                }
                names.sort { rank($0) < rank($1) }
            }
            return Self(name: group.name, type: group.type, names: names)
        }
    }
}

struct NodeItem: Equatable {
    let group: String
    let name: String
    let layout: NodeLayout
    let selected: Bool
    let selectable: Bool
    let type: String
    let udp: Bool
    let isGroup: Bool
    let testing: Bool
    let delay: Int?
    let failure: ProbeFailure?

    @MainActor init(client: Client, group: NodeGroup, name: String, layout: NodeLayout) {
        self.group = group.name
        self.name = name
        self.layout = layout
        selected = client.proxies[group.name]?.now == name
        selectable = group.type == "Selector" && !client.busy && !client.switchingGroups.contains(group.name)
        let proxy = client.proxies[name]
        type = proxy?.type ?? "—"
        udp = proxy?.udp == true
        isGroup = proxy?.all != nil
        testing = client.testing.contains(name)
        delay = client.delays[name]
        failure = client.failures[name]
    }
}

struct NodeTable: View {
    let client: Client
    let groups: [NodeGroup]
    let layout: NodeLayout
    @Binding var collapsed: Set<String>

    var body: some View {
        GeometryReader { bounds in
            let columns = layout == .list ? 1 : max(1, Int((bounds.size.width - 40 + 10) / 223))
            NodeScrollView(client: client, groups: groups, layout: layout, columns: columns, collapsed: $collapsed)
        }
    }
}

/// Flatten groups into fixed-height table rows. Only visible rows need hosting views.
private struct NodeScrollView: NSViewRepresentable {
    let client: Client
    let groups: [NodeGroup]
    let layout: NodeLayout
    let columns: Int
    @Binding var collapsed: Set<String>

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let table = NSTableView()
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("nodes"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.update(self, table: table)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private var source: NodeScrollView?
        private var folded = Set<String>()
        private var rows: [(section: Int, offset: Int?)] = []

        func update(_ next: NodeScrollView, table: NSTableView) {
            let changed =
                source?.groups != next.groups || source?.columns != next.columns
                || source?.layout != next.layout || folded != next.collapsed || source?.client !== next.client
            source = next
            guard changed else { return }
            folded = next.collapsed
            rows.removeAll(keepingCapacity: true)
            for (i, group) in next.groups.enumerated() {
                rows.append((i, nil))
                if folded.contains(group.name) { continue }
                for offset in stride(from: 0, to: group.names.count, by: next.columns) {
                    rows.append((i, offset))
                }
            }
            table.reloadData()
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            rows[row].offset == nil ? 54 : source?.layout == .list ? 38 : 74
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let source else { return nil }
            let (section, offset) = rows[row]
            let content = Strip(source: source, group: source.groups[section], offset: offset)
            let id = NSUserInterfaceItemIdentifier(offset == nil ? "group" : "members")
            if let host = tableView.makeView(withIdentifier: id, owner: nil) as? NSHostingView<Strip> {
                host.rootView = content
                return host
            }
            let host = NSHostingView(rootView: content)
            host.sizingOptions = []
            host.identifier = id
            return host
        }
    }

    private struct Strip: View {
        let source: NodeScrollView
        let group: NodeGroup
        let offset: Int?
        var body: some View {
            Group {
                if let offset {
                    HStack(spacing: 10) {
                        ForEach(0..<source.columns, id: \.self) { column in
                            if offset + column < group.names.count {
                                let item = NodeItem(
                                    client: source.client, group: group,
                                    name: group.names[offset + column], layout: source.layout)
                                NodeRow(client: source.client, item: item).equatable()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                } else {
                    NodeGroupHeader(client: source.client, group: group, collapsed: source.$collapsed)
                }
            }.padding(.horizontal, 20)
                .foregroundStyle(Ink.label).tint(Ink.active)
        }
    }
}

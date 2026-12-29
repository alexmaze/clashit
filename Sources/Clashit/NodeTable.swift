import ClashCore
import ClashL10n
import SwiftUI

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
    let group: NodeGroup
    let layout: NodeLayout

    var body: some View {
        GeometryReader { bounds in
            let columns = layout == .list ? 1 : max(1, Int((bounds.size.width - 40 + 10) / 223))
            NodeScrollView(client: client, group: group, layout: layout, columns: columns)
        }
    }
}

/// Only visible rows of the current group need hosting views.
private struct NodeScrollView: NSViewRepresentable {
    let client: Client
    let group: NodeGroup
    let layout: NodeLayout
    let columns: Int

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
        func update(_ next: NodeScrollView, table: NSTableView) {
            let switched = source?.group.name != next.group.name
            let changed =
                switched || source?.group != next.group || source?.columns != next.columns
                || source?.layout != next.layout || source?.client !== next.client
            source = next
            guard changed else { return }
            table.reloadData()
            if switched && !next.group.names.isEmpty { table.scrollRowToVisible(0) }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            guard let source else { return 0 }
            return (source.group.names.count + source.columns - 1) / source.columns
        }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            source?.layout == .list ? 38 : 74
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let source else { return nil }
            let content = Strip(source: source, offset: row * source.columns)
            let id = NSUserInterfaceItemIdentifier("members")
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
        let offset: Int
        var body: some View {
            HStack(spacing: 10) {
                ForEach(0..<source.columns, id: \.self) { column in
                    if offset + column < source.group.names.count {
                        let item = NodeItem(
                            client: source.client, group: source.group,
                            name: source.group.names[offset + column], layout: source.layout)
                        NodeRow(client: source.client, item: item).equatable()
                            .frame(maxWidth: .infinity)
                    } else {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }.padding(.horizontal, 20)
                .font(InterfaceFont.body).foregroundStyle(Ink.label).tint(Ink.active)
        }
    }
}

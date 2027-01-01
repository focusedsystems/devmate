import AppKit
import DevMateCore
import SwiftUI

/// Where the lists change from columns to two-line rows.
enum WorkListLayout {
    static let gridWidth: CGFloat = 760
    static func isCompact(_ width: CGFloat) -> Bool { width < gridWidth }
}

/// Where an item sits: its parent, how far its children are, and what it
/// waits for. Shown under its title in a list and on its board card.
struct WorkHierarchyHints: Equatable {
    var parent: WorkItem?
    var children: String?
    var blockers: [WorkItem] = []
    var dependents: [WorkItem] = []

    init(_ id: WorkItem.ID, graph: WorkGraph, showsParent: Bool = true) {
        parent = showsParent ? graph.parent(of: id) : nil
        children = graph.childSummary(of: id)
        blockers = graph.blockers(of: id)
        dependents = graph.dependents(of: id)
    }

    var isEmpty: Bool { parent == nil && children == nil && blockers.isEmpty && dependents.isEmpty }
}

/// An item's parent as a small label, cut short only when it is wider than
/// the whole line.
struct WorkParentLabel: View {
    let parent: WorkItem

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.turn.left.up")
            Text(verbatim: parent.title).lineLimit(1).truncationMode(.tail)
        }
        .help(Text(verbatim: "Parent: #\(parent.number) \(parent.title)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Parent \(parent.number), \(parent.title)"))
    }
}

/// The other hints as small labels, for the flow that holds an item's metadata.
struct WorkHierarchyLabels: View {
    let hints: WorkHierarchyHints

    var body: some View {
        if let children = hints.children {
            label(children, "list.bullet.indent", "Children: \(children)")
        }
        if !hints.blockers.isEmpty {
            label("Blocked by \(numbers(hints.blockers))", "hand.raised.fill", titles(hints.blockers)).foregroundStyle(.red)
        }
        if !hints.dependents.isEmpty {
            label("Blocks \(numbers(hints.dependents))", "arrow.right.to.line", titles(hints.dependents))
        }
    }

    private func label(_ text: String, _ symbol: String, _ help: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).lineLimit(1)
        }
        .help(help)
    }

    private func numbers(_ items: [WorkItem]) -> String {
        items.count > 2 ? "\(items.count)" : items.map { "#\($0.number)" }.joined(separator: ", ")
    }

    private func titles(_ items: [WorkItem]) -> String { items.map { "#\($0.number) \($0.title)" }.joined(separator: "\n") }
}

/// An item's number, last and quiet: it is for looking something up, not for
/// reading down a list.
struct WorkNumberLabel: View {
    let item: WorkItem

    var body: some View {
        Text(verbatim: "#\(item.number)").monospacedDigit().foregroundStyle(.tertiary).lineLimit(1).fixedSize()
    }
}

/// An item as a two-line row: its title, then everything the columns would
/// show, wrapping onto another line rather than cutting any of it off.
struct WorkItemRow: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    var depth = 0
    /// False inside a tree, where the row above already says it.
    var showsParent = true

    var body: some View {
        let hints = WorkHierarchyHints(item.id, graph: model.graph, showsParent: showsParent)
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            WorkItemIcon(item: item).devFont(.body).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(item.title).devFont(.body, weight: .medium).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if item.isLocked { Image(systemName: "lock.fill").devFont(.caption).accessibilityLabel("Locked") }
                }
                WidgetFlowLayout(spacing: 9, lineSpacing: 3) {
                    WorkStateLabel(item: item)
                    if let kind = item.kind { Text(kind).lineLimit(1) }
                    HStack(spacing: 3) {
                        Image(systemName: "person.fill").accessibilityHidden(true)
                        Text(item.people.isEmpty ? "Unassigned" : item.people.map(\.display).joined(separator: ", ")).lineLimit(1)
                    }
                    Text(WorkTime.relative(item.updatedAt)).help(item.updatedAt?.formatted(date: .complete, time: .shortened) ?? "")
                        .accessibilityLabel("Changed \(WorkTime.relative(item.updatedAt))")
                    WorkHierarchyLabels(hints: hints)
                    ForEach(item.tags) { TagChip(tag: $0) }
                    if let parent = hints.parent { WorkParentLabel(parent: parent) }
                }
                .devFont(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(depth) * 16)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .help(Text(verbatim: "#\(item.number) \(item.title)"))
        .accessibilityElement(children: .combine)
    }
}

/// The items as native two-line rows, for a list too narrow for columns.
struct WorkItemList<Empty: View>: View {
    @ObservedObject var model: ProjectsModel
    @ViewBuilder let empty: () -> Empty

    var body: some View {
        let rows = model.listRows, isTree = model.showsHierarchy
        VStack(spacing: 0) {
            // Shorter labels where the list is narrow, so that the header is
            // never wider than the rows under it.
            ViewThatFits(in: .horizontal) {
                ForEach([34, 26, 20, 16, 13, 11, 9], id: \.self) { limit in
                    HStack(spacing: limit > 16 ? 14 : 8) {
                        WorkItemSortMenu(model: model)
                        ListFilterPickers(model: model, limit: limit)
                        Spacer(minLength: 0)
                        ListStyleToggle(model: model)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            Divider()
            List(selection: Binding(get: { model.selectedItemID }, set: model.selectRow)) {
                ForEach(rows) { row in
                    let item = row.item
                    Group {
                        if isTree {
                            // No gaps between rows, so the lines meet.
                            WorkOutlineRow(model: model, row: row)
                                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 8))
                                .listRowSeparator(.hidden)
                        } else {
                            WorkItemRow(model: model, item: item)
                        }
                    }
                        .tag(item.id)
                        .draggable(WorkCardDrag(boardKey: "table", cardID: item.id, columnKey: nil, title: item.title,
                                                url: item.url, agentText: model.agentContext(item).text))
                }
            }
            .listStyle(.inset)
            .outlineKeys(model)
            .contextMenu(forSelectionType: WorkItem.ID.self) { ids in
                if let item = rows.first(where: { ids.contains($0.id) })?.item { WorkItemMenuItems(model: model, item: item) }
            } primaryAction: { ids in
                if let item = rows.first(where: { ids.contains($0.id) }) { model.presentLightbox(item.id) }
            }
            .onCopyCommand {
                guard let item = model.selectedItem else { return [] }
                return [NSItemProvider(object: "\(model.provider.reference(for: item)) \(item.title)\n\(item.url)" as NSString)]
            }
            .overlay { if rows.isEmpty { empty() } }
        }
    }
}

/// What clicking a column header does, for a list that has none.
struct WorkItemSortMenu: View {
    @ObservedObject var model: ProjectsModel

    private var words: ProjectsVocabulary { model.vocabulary }

    private func title(_ column: WorkItemSort.Column) -> String {
        switch column {
        case .number: "ID"
        case .title: "Title"
        case .container: words.container
        case .plan: words.plan
        case .updated: "Changed"
        case .state: words.state
        case .tags: words.tag + "s"
        case .people: words.person
        case .priority: "Priority"
        case .area: "Area"
        case .due: "Due"
        }
    }

    private var columns: [WorkItemSort.Column] {
        [.updated, .number, .title, .state, .people, .tags] + (model.features.contains(.fields) ? [.priority, .area, .due] : [])
            + [.container, .plan]
    }

    var body: some View {
        Menu {
            Picker("Sort By", selection: $model.sort.column) {
                ForEach(columns, id: \.self) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Order", selection: $model.sort.ascending) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
            .pickerStyle(.inline)
        } label: {
            Label("\(title(model.sort.column))", systemImage: model.sort.ascending ? "arrow.up" : "arrow.down")
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.borderlessButton).fixedSize().devFont(.caption)
        .help("Sort the list")
        .accessibilityLabel("Sort by \(title(model.sort.column)), \(model.sort.ascending ? "ascending" : "descending")")
    }
}

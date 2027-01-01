import DevMateCore
import Foundation

/// What is open in the hierarchy while something narrows the list.
struct NarrowedExpansion: Equatable {
    var narrowing = ""
    var open: [WorkItem.ID: Bool] = [:]
}

// The list as a hierarchy.
extension ProjectsModel {
    /// How a list shows its items.
    public enum ListStyle: String, CaseIterable, Sendable {
        case list = "As List"
        case hierarchy = "As Hierarchy"
    }

    /// Whether the open view is a list whose items have parents.
    public var offersHierarchy: Bool { (mode == .mine || mode == .recent) && !graph.parentOf.isEmpty }

    /// The style chosen for the open view. Until one is, Mine is a hierarchy,
    /// and so is Recent while it is narrowed to a project or a top item.
    public var listStyle: ListStyle {
        get {
            if let chosen = listStyles[mode.rawValue].flatMap(ListStyle.init) { return chosen }
            return mode == .mine || query.rollup != nil || chosenProject != nil ? .hierarchy : .list
        }
        set { listStyles[mode.rawValue] = newValue.rawValue }
    }

    public var showsHierarchy: Bool { offersHierarchy && listStyle == .hierarchy }

    /// The open view's rows: a tree, or one level in the chosen order.
    var listRows: [WorkOutline.Row] {
        let sort = sort.comparator
        guard showsHierarchy else {
            return visible.sorted(using: sort).map {
                WorkOutline.Row(item: $0)
            }
        }
        return WorkOutline.rows(visible, graph: graph, sort: { $0.sorted(using: sort) }, isExpanded: isOutlineExpanded)
    }

    var openBelow: [WorkItem.ID: Int] {
        if let cachedOpenBelow { return cachedOpenBelow }
        let found = graph.openDescendantCounts()
        cachedOpenBelow = found
        return found
    }

    // MARK: Opening and closing

    /// A search or a tile, which finds items at any level.
    private var narrowing: String {
        let search = query.search.trimmingCharacters(in: .whitespaces)
        return search.isEmpty && (tile == nil || tile == .assignedToMe) ? "" : "\(tile?.rawValue ?? "")|\(search)"
    }

    /// Levels open before the person opens or closes any: two under a chosen
    /// top item, otherwise one, and all of them while the list is narrowed.
    private func isOutlineExpanded(_ id: WorkItem.ID, depth: Int) -> Bool {
        let narrowing = narrowing
        if !narrowing.isEmpty {
            return (narrowedExpansion.narrowing == narrowing ? narrowedExpansion.open[id] : nil) ?? true
        }
        return outlineExpansion[mode.rawValue]?[id] ?? (depth < (query.rollup == nil ? 1 : 2))
    }

    private func setOutline(_ ids: [WorkItem.ID], open: Bool) {
        let narrowing = narrowing
        if narrowing.isEmpty {
            var all = outlineExpansion[mode.rawValue] ?? [:]
            for id in ids { all[id] = open }
            outlineExpansion[mode.rawValue] = all
        } else {
            var kept = narrowedExpansion.narrowing == narrowing ? narrowedExpansion : NarrowedExpansion(narrowing: narrowing)
            for id in ids { kept.open[id] = open }
            narrowedExpansion = kept
        }
    }

    /// Opens or closes a row, and with `deep` everything under it. Closing
    /// over the selected item selects the row that was closed.
    func setExpanded(_ id: WorkItem.ID, _ open: Bool, deep: Bool = false) {
        let graph = graph
        if !open, let selected = selectedItemID, selected != id, graph.ancestors(of: selected).contains(id) { selectRow(id) }
        setOutline(deep ? [id] + graph.descendants(of: id).filter(graph.hasChildren) : [id], open: open)
    }

    /// Opens or closes every row.
    public func expandHierarchy(_ open: Bool) {
        let graph = graph
        if !open, let selected = selectedItemID, let top = graph.ancestors(of: selected).last { selectRow(top) }
        setOutline(graph.items.keys.filter(graph.hasChildren), open: open)
    }

    /// Opens what is over an item, so that selecting it from elsewhere shows it.
    func revealInHierarchy(_ id: WorkItem.ID) {
        guard showsHierarchy else { return }
        let above = graph.ancestors(of: id)
        guard !above.isEmpty, !listRows.contains(where: { $0.id == id }) else { return }
        setOutline(above, open: true)
    }

    /// Selects a row. A parent that no list holds joins the loaded items, so
    /// the detail has something to read.
    func selectRow(_ id: WorkItem.ID?) {
        guard let id else { selectedItemID = nil; return }
        selectMapItem(id)
    }

    /// The left and right arrows, as in any outline: left closes a row or
    /// goes to its parent, right opens it or goes to its first child.
    @discardableResult
    func moveInHierarchy(right: Bool) -> Bool {
        guard let move = hierarchyMove(right: right) else { return false }
        move()
        return true
    }

    /// What an arrow would do, or nil when it means nothing here.
    func hierarchyMove(right: Bool) -> (@MainActor () -> Void)? {
        guard showsHierarchy, let selected = selectedItemID else { return nil }
        let rows = listRows
        guard let index = rows.firstIndex(where: { $0.id == selected }) else { return nil }
        let row = rows[index]
        if right {
            guard row.hasChildren else { return nil }
            guard row.isExpanded else { return { self.setExpanded(row.id, true) } }
            let child = rows[index + 1].id
            return { self.selectRow(child) }
        }
        if row.isExpanded { return { self.setExpanded(row.id, false) } }
        guard let parent = rows[..<index].last(where: { $0.depth == row.depth - 1 }) else { return nil }
        return { self.selectRow(parent.id) }
    }

    // MARK: Parents no list holds

    private static let parentLevels = 8

    /// Reads the parents that loaded items name but no list brought, level by
    /// level, such as a closed item over open work.
    func readMissingParents() {
        guard !readingParents, !isLoading else { return }
        readingParents = true
        let provider = provider
        Task {
            defer { readingParents = false }
            for _ in 0..<Self.parentLevels {
                var found: [WorkItem] = []
                for (container, numbers) in graph.missingParents() {
                    let asked = numbers.filter { askedParents.insert("\(container)#\($0)").inserted }.sorted()
                    guard !asked.isEmpty else { continue }
                    found += (try? await provider.items(numbered: asked, in: container)) ?? []
                }
                guard !found.isEmpty else { return }
                for item in found { graphFacts.parents[item.id] = item.summary }
            }
        }
    }
}

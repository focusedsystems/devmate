import Foundation

/// A list of items as a tree: each under its parent, with the parents that
/// the list leaves out added so that every item keeps its place.
public enum WorkOutline {
    public struct Row: Identifiable, Equatable, Sendable {
        public var item: WorkItem
        public var depth: Int
        public var hasChildren: Bool
        public var isExpanded: Bool
        /// Not in the list itself; here because something under it is.
        public var isContext: Bool
        /// For each level from the first to this row's own, whether another
        /// row at that level follows further down, so its line carries on.
        public var continues: [Bool]
        public var id: WorkItem.ID { item.id }

        public init(item: WorkItem, depth: Int = 0, hasChildren: Bool = false, isExpanded: Bool = false,
                    isContext: Bool = false, continues: [Bool] = []) {
            self.item = item
            self.depth = depth
            self.hasChildren = hasChildren
            self.isExpanded = isExpanded
            self.isContext = isContext
            self.continues = continues
        }
    }

    /// The rows to show, top to bottom. `sort` orders the items under each
    /// parent. At the top, items that hold others come before loose ones.
    public static func rows(_ items: [WorkItem], graph: WorkGraph, sort: ([WorkItem]) -> [WorkItem],
                            isExpanded: (WorkItem.ID, Int) -> Bool) -> [Row] {
        var nodes = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listed = Set(nodes.keys)
        for item in items {
            for id in graph.ancestors(of: item.id) where nodes[id] == nil { nodes[id] = graph.items[id] }
        }
        var children: [WorkItem.ID: [WorkItem]] = [:], tops: [WorkItem] = []
        for node in nodes.values {
            if let parent = graph.parentOf[node.id], nodes[parent] != nil {
                children[parent, default: []].append(node)
            } else {
                tops.append(node)
            }
        }
        // Items whose parents form a loop hang from no top; one of each loop
        // becomes a top, so none of them is lost.
        var reached = Set<WorkItem.ID>()
        func reach(_ start: WorkItem.ID) {
            var waiting = [start]
            while let id = waiting.popLast() {
                if reached.insert(id).inserted { waiting += (children[id] ?? []).map(\.id) }
            }
        }
        for top in tops { reach(top.id) }
        for id in nodes.keys.sorted() where !reached.contains(id) {
            if let node = nodes[id] { tops.append(node) }
            reach(id)
        }

        var rows: [Row] = [], shown = Set<WorkItem.ID>()
        func add(_ siblings: [WorkItem], depth: Int, lines: [Bool]) {
            for (index, item) in siblings.enumerated() where shown.insert(item.id).inserted {
                let below = children[item.id] ?? []
                let open = !below.isEmpty && isExpanded(item.id, depth)
                let continues = depth == 0 ? [] : lines + [index < siblings.count - 1]
                rows.append(Row(item: item, depth: depth, hasChildren: !below.isEmpty, isExpanded: open,
                                isContext: !listed.contains(item.id), continues: continues))
                if open { add(sort(below), depth: depth + 1, lines: continues) }
            }
        }
        let sorted = sort(tops)
        add(sorted.filter { children[$0.id] != nil } + sorted.filter { children[$0.id] == nil }, depth: 0, lines: [])
        return rows
    }
}

extension WorkGraph {
    /// How many unfinished items are under each item, at any level.
    public func openDescendantCounts() -> [WorkItem.ID: Int] {
        var counts: [WorkItem.ID: Int] = [:]
        for item in items.values where item.isOpen {
            for id in ancestors(of: item.id) { counts[id, default: 0] += 1 }
        }
        return counts
    }

    /// The parents that items name but nothing has read, by container.
    public func missingParents() -> [String: Set<Int>] {
        var missing: [String: Set<Int>] = [:]
        for item in items.values where parentOf[item.id] == nil {
            if let number = item.parentNumber { missing[item.container, default: []].insert(number) }
        }
        return missing
    }
}

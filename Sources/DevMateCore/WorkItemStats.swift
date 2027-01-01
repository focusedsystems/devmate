import Foundation

/// One of Mine's tiles, as a filter: the set of the signed-in person's items
/// the tile counts. The tile's figure and the filtered list use the same
/// test, so they always agree.
public enum WorkItemTile: String, CaseIterable, Sendable, Identifiable, Codable {
    case assignedToMe, inProgress, newThisWeek, updatedThisWeek, blocked, overdue, stale, issues

    public var id: String { rawValue }

    public static let staleDays = 30

    public var title: String {
        switch self {
        case .assignedToMe: "Assigned to Me"
        case .inProgress: "In Progress"
        case .newThisWeek: "New This Week"
        case .updatedThisWeek: "Updated This Week"
        case .blocked: "Blocked"
        case .overdue: "Overdue"
        case .stale: "No Change in \(Self.staleDays) Days"
        case .issues: "Issues"
        }
    }

    /// States an item starts in, which are not in progress.
    static let startingStates: Set<String> = ["new", "to do", "todo", "proposed", "open", "backlog"]

    /// Whether the item is in this tile's set. Closed items are in none,
    /// and `issues` matches the items of a provider with no types.
    public func matches(_ item: WorkItem, now: Date = Date()) -> Bool {
        guard item.isOpen else { return false }
        let week = now.addingTimeInterval(-7 * 86_400)
        switch self {
        case .assignedToMe:
            return true
        case .inProgress:
            let state = item.stateName.lowercased()
            return !state.isEmpty && !Self.startingStates.contains(state)
        case .newThisWeek:
            return item.createdAt.map { $0 >= week } ?? false
        case .updatedThisWeek:
            return item.updatedAt.map { $0 >= week } ?? false
        case .stale:
            return item.updatedAt.map { $0 < now.addingTimeInterval(-Double(Self.staleDays) * 86_400) } ?? false
        case .blocked:
            return WorkItemStats.isBlocked(item)
        case .overdue:
            return item.dueDate.map { $0 < now } ?? false
        case .issues:
            return item.kind == nil
        }
    }
}

/// The figures behind Mine's tiles and the widget strip, from items already
/// loaded. No query of its own.
public struct WorkItemStats: Equatable, Sendable {
    public struct Count: Equatable, Sendable, Identifiable {
        public var label: String
        public var count: Int
        public var id: String { label }

        public init(label: String, count: Int) {
            self.label = label
            self.count = count
        }
    }

    public var open = 0
    public private(set) var counts: [WorkItemTile: Int] = [:]

    public func count(_ tile: WorkItemTile) -> Int { counts[tile] ?? 0 }

    /// Counts assigned items a list still being read has not reached.
    public mutating func raiseAssigned(to total: Int) {
        counts[.assignedToMe] = max(counts[.assignedToMe] ?? 0, total)
    }

    public init(_ items: [WorkItem], now: Date = Date()) {
        for item in items where item.isOpen {
            open += 1
            for tile in WorkItemTile.allCases where tile != .assignedToMe && tile.matches(item, now: now) {
                counts[tile, default: 0] += 1
            }
        }
        counts[.assignedToMe] = open
    }

    /// Tagged, on a column, or in a state named blocked.
    public static func isBlocked(_ item: WorkItem) -> Bool {
        item.tags.contains { $0.name.lowercased() == "blocked" }
            || item.stateName.lowercased().contains("blocked")
            || (item.boardColumn ?? "").lowercased().contains("blocked")
    }

    /// Counts by a value, most first then by name; items without one are
    /// left out.
    public static func ranked(_ items: [WorkItem], by key: (WorkItem) -> String?) -> [Count] {
        var totals: [String: Int] = [:]
        for item in items { if let value = key(item), !value.isEmpty { totals[value, default: 0] += 1 } }
        return totals.map { Count(label: $0.key, count: $0.value) }.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
    }

    public static func byState(_ items: [WorkItem]) -> [Count] { ranked(items) { $0.stateName } }
    public static func byContainer(_ items: [WorkItem]) -> [Count] { ranked(items) { $0.container } }
    public static func byKind(_ items: [WorkItem]) -> [Count] { ranked(items) { $0.kind } }

    /// Counts under the nearest ancestor of `rollupType`, walking each item's
    /// parent through `index`. An item with no such ancestor counts under
    /// "Unassigned", and one whose chain breaks under "Unavailable".
    public static func rolledUp(_ items: [WorkItem], rollupType: String, ancestors: [WorkItem] = []) -> [Count] {
        let index = Dictionary(grouping: ancestors + items, by: \.container).mapValues { rows in
            Dictionary(rows.map { ($0.number, $0) }, uniquingKeysWith: { _, last in last })
        }
        return ranked(items) { item in
            var current = item
            var seen: Set<String> = []
            while seen.insert(current.id).inserted {
                if current.kind?.caseInsensitiveCompare(rollupType) == .orderedSame {
                    let title = current.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    return title.isEmpty ? "\(rollupType) \(current.number)" : title
                }
                guard let parent = current.parentNumber else { return "Unassigned" }
                guard seen.count < 16, let next = index[current.container]?[parent] else { return "Unavailable" }
                current = next
            }
            return "Unavailable"
        }
    }

    /// The first `limit` items, newest change first, for a top list.
    public static func top(_ items: [WorkItem], limit: Int = 5) -> [WorkItem] {
        Array(items.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }.prefix(limit))
    }
}

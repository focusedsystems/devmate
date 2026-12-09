import Foundation

// Saved queries as the Projects view shows them: every query's results at
// once, grouped by container, ordered as a whole, and narrowed in place by the
// search and the filters.

/// How a saved query lists its items.
public enum WorkQueryKind: String, Codable, Hashable, Sendable, CaseIterable {
    /// A plain list.
    case flat
    /// Items under their parents, as deep as the links go.
    case tree
    /// Items and the items they link to, one level down.
    case oneHop
}

/// One item in a query's results, with its place in a tree query.
public struct WorkQueryRow: Hashable, Sendable, Identifiable {
    public var item: WorkItem
    /// Zero for a top-level row, one for its children, and so on.
    public var depth: Int
    public var hasChildren: Bool

    public var id: WorkItem.ID { item.id }

    public init(item: WorkItem, depth: Int = 0, hasChildren: Bool = false) {
        self.item = item
        self.depth = depth
        self.hasChildren = hasChildren
    }
}

/// What running a saved query returned.
public struct WorkQueryResult: Hashable, Sendable {
    public var rows: [WorkQueryRow]
    /// True when the query matched more than was read.
    public var truncated: Bool

    public init(rows: [WorkQueryRow], truncated: Bool = false) {
        self.rows = rows
        self.truncated = truncated
    }

    /// A flat list.
    public init(items: [WorkItem], truncated: Bool = false) {
        self.init(rows: items.map { WorkQueryRow(item: $0) }, truncated: truncated)
    }

    /// A tree from a query's links, in the order the links came. A link with
    /// no source is a top-level row. An item reached twice keeps its first
    /// place, and a link to an item that was not read is left out.
    public static func tree(links: [(source: Int?, target: Int)], items: [Int: WorkItem],
                            truncated: Bool = false) -> WorkQueryResult {
        var depth: [Int: Int] = [:]
        var order: [Int] = []
        var parents = Set<Int>()
        for link in links where depth[link.target] == nil && items[link.target] != nil {
            let parent = link.source.flatMap { depth[$0] != nil ? $0 : nil }
            depth[link.target] = parent.flatMap { depth[$0] }.map { $0 + 1 } ?? 0
            if let parent { parents.insert(parent) }
            order.append(link.target)
        }
        let rows = order.compactMap { number -> WorkQueryRow? in
            guard let item = items[number] else { return nil }
            return WorkQueryRow(item: item, depth: depth[number] ?? 0, hasChildren: parents.contains(number))
        }
        return WorkQueryResult(rows: rows, truncated: truncated)
    }

    public var items: [WorkItem] { rows.map(\.item) }

    /// When anything in the results last changed.
    public var lastChanged: Date { rows.compactMap(\.item.updatedAt).max() ?? .distantPast }

    /// The rows that match, each with the rows above it in the tree, so a
    /// matching child keeps its context.
    public func rows(keeping matches: (WorkItem) -> Bool) -> [WorkQueryRow] {
        var include = Set<Int>()
        var ancestors: [Int] = []
        for (index, row) in rows.enumerated() {
            while ancestors.count > row.depth { ancestors.removeLast() }
            ancestors.append(index)
            if matches(row.item) { include.formUnion(ancestors) }
        }
        return rows.enumerated().filter { include.contains($0.offset) }.map(\.element)
    }
}

// MARK: Ordering the queries

/// How the queries list orders its queries and the groups that hold them.
/// It orders the queries themselves, so it works while every query is
/// collapsed; the column headers order the rows inside an expanded query.
public enum WorkQueryOrder: String, CaseIterable, Codable, Sendable {
    /// Most recently changed work first.
    case lastChanged
    case name
    case resultCount
    /// The order the provider keeps the queries in.
    case queryOrder

    public static let `default`: WorkQueryOrder = .lastChanged

    public var title: String {
        switch self {
        case .lastChanged: return "Last Changed"
        case .name: return "Name"
        case .resultCount: return "Result Count"
        case .queryOrder: return "Query Order"
        }
    }

    /// The direction a fresh pick starts in: names A to Z, the newest and the
    /// biggest queries first, and the provider's order as stored.
    public var defaultAscending: Bool {
        switch self {
        case .name, .queryOrder: return true
        case .lastChanged, .resultCount: return false
        }
    }

    /// Words for the two directions, so the menu reads "Newest First" rather
    /// than a bare "Ascending" that means nothing for dates.
    public func directionTitle(ascending: Bool) -> String {
        switch self {
        case .lastChanged: return ascending ? "Oldest First" : "Newest First"
        case .name: return ascending ? "A to Z" : "Z to A"
        case .resultCount: return ascending ? "Fewest First" : "Most First"
        case .queryOrder: return ascending ? "As Stored" : "Reversed"
        }
    }

    /// Sorts by this order. Ties fall back to name, then stored position, so
    /// the result is stable whichever order is chosen.
    public func sorted<T>(_ values: [T], ascending: Bool, key: (T) -> WorkQueryOrderKey) -> [T] {
        values.map { (value: $0, key: key($0)) }
            .sorted { a, b in
                if let primary = compare(a.key, b.key) { return ascending ? primary : !primary }
                let byName = a.key.name.localizedCaseInsensitiveCompare(b.key.name)
                if byName != .orderedSame { return byName == .orderedAscending }
                return a.key.position < b.key.position
            }
            .map(\.value)
    }

    /// True when `a` comes first ascending, nil on a tie.
    private func compare(_ a: WorkQueryOrderKey, _ b: WorkQueryOrderKey) -> Bool? {
        switch self {
        case .lastChanged: return a.lastChanged == b.lastChanged ? nil : a.lastChanged < b.lastChanged
        case .name:
            let result = a.name.localizedCaseInsensitiveCompare(b.name)
            return result == .orderedSame ? nil : result == .orderedAscending
        case .resultCount: return a.resultCount == b.resultCount ? nil : a.resultCount < b.resultCount
        case .queryOrder: return a.position == b.position ? nil : a.position < b.position
        }
    }
}

/// What the order needs to know about one query, or one group of them.
public struct WorkQueryOrderKey: Equatable, Sendable {
    public var name: String
    public var resultCount: Int
    public var lastChanged: Date
    /// Place in the provider's list.
    public var position: Int

    public init(name: String, resultCount: Int, lastChanged: Date, position: Int) {
        self.name = name
        self.resultCount = resultCount
        self.lastChanged = lastChanged
        self.position = position
    }
}

// MARK: Sorting rows

/// The queries grid's columns.
public enum WorkQueryColumn: String, CaseIterable, Codable, Sendable {
    case id, title, state, tags, people, changed
}

/// A sort on the rows inside each query. With none, rows keep the query's own
/// order, the only order that keeps a tree's indentation.
public struct WorkQueryRowSort: Equatable, Codable, Sendable {
    public var column: WorkQueryColumn
    public var ascending: Bool

    public init(column: WorkQueryColumn, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }

    /// A header click: ascending, then descending, then back to the query's
    /// own order.
    public static func cycled(_ current: WorkQueryRowSort?, by column: WorkQueryColumn) -> WorkQueryRowSort? {
        guard let current, current.column == column else { return WorkQueryRowSort(column: column, ascending: true) }
        return current.ascending ? WorkQueryRowSort(column: column, ascending: false) : nil
    }

    public func apply(_ rows: [WorkQueryRow]) -> [WorkQueryRow] {
        rows.sorted { a, b in
            let ordered: Bool
            switch column {
            case .id:
                ordered = a.item.number == b.item.number ? a.item.container < b.item.container
                    : a.item.number < b.item.number
            case .title: ordered = Self.before(a.item.title, b.item.title)
            case .state: ordered = Self.before(a.item.stateName, b.item.stateName)
            case .tags: ordered = Self.before(a.item.tags.first?.name ?? "", b.item.tags.first?.name ?? "")
            case .people: ordered = Self.before(a.item.people.first?.display ?? "", b.item.people.first?.display ?? "")
            case .changed: ordered = (a.item.updatedAt ?? .distantPast) < (b.item.updatedAt ?? .distantPast)
            }
            return ascending ? ordered : !ordered
        }
    }

    private static func before(_ a: String, _ b: String) -> Bool {
        a.localizedCaseInsensitiveCompare(b) == .orderedAscending
    }
}

// MARK: Sections

/// One query as the list shows it: the rows the search and filters leave.
public struct WorkQueryEntry: Identifiable, Sendable {
    public var query: WorkQuerySummary
    public var rows: [WorkQueryRow]
    /// False while the query has not run yet.
    public var isLoaded: Bool
    public var truncated: Bool
    /// How many rows it returned before narrowing.
    public var totalCount: Int

    public var id: String { query.id }
}

/// The queries of one container, under a header with their count.
public struct WorkQuerySection: Identifiable, Sendable {
    public var title: String
    public var entries: [WorkQueryEntry]

    public var id: String { title }
}

public enum WorkQuerySections {
    /// The group for a query that names no container and returned nothing.
    public static let generalTitle = "General"

    /// The container a query belongs to: the one it names, or else the one
    /// most of its rows come from.
    public static func group(of query: WorkQuerySummary, result: WorkQueryResult?,
                             groupKey: ((WorkQuerySummary) -> String?)? = nil) -> String {
        if let key = groupKey?(query), !key.isEmpty { return key }
        if let container = query.container, !container.isEmpty { return container }
        var counts: [String: Int] = [:]
        for row in result?.rows ?? [] { counts[row.item.container, default: 0] += 1 }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? generalTitle
    }

    /// Every query grouped by container, narrowed by `filter` and ordered by
    /// `order`. A query whose own name matches the search shows all its rows;
    /// otherwise its rows must match, keeping their parents. While anything
    /// narrows the list, a query with nothing left drops out.
    public static func build(queries: [WorkQuerySummary], results: [String: WorkQueryResult], filter: IssueQuery,
                             order: WorkQueryOrder = .default, ascending: Bool? = nil,
                             groupKey: ((WorkQuerySummary) -> String?)? = nil) -> [WorkQuerySection] {
        let ascending = ascending ?? order.defaultAscending
        let search = filter.search.trimmingCharacters(in: .whitespaces)
        let narrowing = filter.isFiltered || filter.state != .all
        var positions: [String: Int] = [:]
        for (index, query) in queries.enumerated() where positions[query.id] == nil { positions[query.id] = index }

        var titles: [String] = []
        var grouped: [String: [WorkQueryEntry]] = [:]
        for query in queries {
            let result = results[query.id]
            let nameMatches = !search.isEmpty && query.title.localizedCaseInsensitiveContains(search)
            var rowFilter = filter
            if nameMatches { rowFilter.search = "" }
            let rowsNarrow = rowFilter.isFiltered || rowFilter.state != .all
            let rows = result.map { rowsNarrow ? $0.rows(keeping: rowFilter.matches) : $0.rows } ?? []
            guard !narrowing || !rows.isEmpty || nameMatches else { continue }
            let title = group(of: query, result: result, groupKey: groupKey)
            if grouped[title] == nil { titles.append(title) }
            grouped[title, default: []].append(WorkQueryEntry(query: query, rows: rows, isLoaded: result != nil,
                                                               truncated: result?.truncated ?? false,
                                                               totalCount: result?.rows.count ?? 0))
        }

        func key(_ entry: WorkQueryEntry) -> WorkQueryOrderKey {
            WorkQueryOrderKey(name: entry.query.title, resultCount: entry.rows.count,
                              lastChanged: results[entry.id]?.lastChanged ?? .distantPast,
                              position: positions[entry.id] ?? .max)
        }
        let sections = titles.map { title in
            WorkQuerySection(title: title, entries: order.sorted(grouped[title] ?? [], ascending: ascending, key: key))
        }
        let ordered = order.sorted(sections, ascending: ascending) { section in
            let keys = section.entries.map(key)
            return WorkQueryOrderKey(name: section.title, resultCount: keys.reduce(0) { $0 + $1.resultCount },
                                     lastChanged: keys.map(\.lastChanged).max() ?? .distantPast,
                                     position: keys.map(\.position).min() ?? .max)
        }
        // By name, the catch-all group reads best last.
        guard order == .name else { return ordered }
        return ordered.filter { $0.title != generalTitle } + ordered.filter { $0.title == generalTitle }
    }
}

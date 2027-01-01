import DevMateCore
import SwiftUI

// What the tiles draw. Only what the items say: each has the dates it was
// made and last changed, and its state now, but not the states it was in
// before, so nothing here is drawn as a trend of state.
extension ProjectsModel {
    private static let blockedShown = 2

    func tileGraphs(_ stats: WorkItemStats, now: Date = Date()) -> [WorkItemTile: DevTileGraph] {
        let items = widgetItems
        func rows(_ tile: WorkItemTile) -> [WorkItem] { items.filter { tile.matches($0, now: now) } }
        var graphs: [WorkItemTile: DevTileGraph] = [:]
        let states = stateSegments
        if !states.isEmpty {
            graphs[.assignedToMe] = .segments(states, chosen: chosenState) { [weak self] in self?.chooseState($0) }
        }
        if !items.isEmpty {
            graphs[.inProgress] = .share(Double(rows(.inProgress).count) / Double(items.count), of: "assigned")
        }
        graphs[.newThisWeek] = days(rows(.newThisWeek), now: now, \.createdAt)
        graphs[.updatedThisWeek] = days(rows(.updatedThisWeek), now: now, \.updatedAt)
        graphs[.overdue] = ages(rows(.overdue), now: now, limits: [7, 28], \.dueDate,
                                bands: [("<1w", "Less than a week late"), ("1-4w", "One to four weeks late"), (">4w", "More than four weeks late")])
        graphs[.stale] = ages(rows(.stale), now: now, limits: [60, 90], \.updatedAt,
                              bands: [("30d", "30 to 60 days"), ("60d", "60 to 90 days"), ("90d+", "More than 90 days")])
        let blocked = rows(.blocked).sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        if !blocked.isEmpty {
            graphs[.blocked] = .links(blocked.prefix(Self.blockedShown).map { item in
                DevTileGraph.Link("#\(item.number)", help: "#\(item.number) \(item.title)") { [weak self] in self?.openLightbox(item.id) }
            }, more: max(0, blocked.count - Self.blockedShown))
        }
        return graphs
    }

    private func days(_ items: [WorkItem], now: Date, _ date: KeyPath<WorkItem, Date?>) -> DevTileGraph {
        guard !items.isEmpty else { return .none }
        let days = WorkItemStats.perDay(items, now: now) { $0[keyPath: date] }
        return .bars(days.enumerated().map { index, day in
            DevTileGraph.Bar(day.start.formatted(.dateTime.weekday(.narrow)), name: day.start.formatted(.dateTime.weekday(.wide).month().day()),
                             count: day.count, isCurrent: index == days.count - 1)
        })
    }

    private func ages(_ items: [WorkItem], now: Date, limits: [Int], _ date: KeyPath<WorkItem, Date?>,
                      bands: [(label: String, name: String)]) -> DevTileGraph {
        guard !items.isEmpty else { return .none }
        let counts = WorkItemStats.byAge(items, limits: limits, now: now) { $0[keyPath: date] }
        return .bars(zip(bands, counts).map { DevTileGraph.Bar($0.label, name: $0.name, count: $1) })
    }

    // MARK: States

    static let otherStates = "Other"
    private static let statesShown = 4

    /// The assigned items by state in the colours the rows use, in the order
    /// work moves through them. Past a few, the smallest are one part.
    var stateSegments: [DevTileGraph.Segment] {
        let counts = stateCounts
        let shown = counts.count > Self.statesShown ? Array(counts.prefix(Self.statesShown - 1)) : counts
        var spare: [Color] = [.purple, .teal, .brown], used: [Color] = []
        var segments = shown.sorted { Self.stage($0.label) < Self.stage($1.label) }.map { count in
            var color = WorkStateColor.color(named: count.label)
            if used.contains(color), !spare.isEmpty { color = spare.removeFirst() }
            used.append(color)
            return DevTileGraph.Segment(count.label, count: count.count, color: color)
        }
        let rest = counts.dropFirst(shown.count).map(\.count).reduce(0, +)
        if rest > 0 { segments.append(.init(Self.otherStates, count: rest, color: .secondary)) }
        return segments
    }

    private static func stage(_ state: String) -> Int {
        switch WorkStateColor.color(named: state) {
        case .gray: 0
        case .orange: 2
        case .green: 3
        default: 1
        }
    }

    private var smallStates: Set<String> {
        let shown = Set(stateSegments.map(\.label))
        return Set(stateCounts.map(\.label)).subtracting(shown)
    }

    var chosenState: String? {
        guard !query.stateNames.isEmpty else { return nil }
        return query.stateNames.count == 1 ? query.stateNames.first : query.stateNames == smallStates ? Self.otherStates : nil
    }

    /// Narrows every list to one state, or shows all again when it is chosen.
    func chooseState(_ label: String) {
        if chosenState == label {
            query.stateNames = []
        } else {
            query.stateNames = label == Self.otherStates ? smallStates : [label]
        }
    }
}

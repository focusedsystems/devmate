import DevMateCore
import Foundation

/// One way the Projects board can lay its cards out: by the provider board's
/// own columns, or by a field of the items on the cards. An app lists the ones
/// it offers in `ProjectsConfiguration.boardGroupings`.
public struct BoardGrouping: Identifiable, Hashable, Sendable {
    /// Where a card's group value comes from.
    public enum Source: Hashable, Sendable {
        /// The provider board's columns, moved with `provider.move`.
        case columns
        /// An item field by key, such as `WorkFieldKey.state`.
        case field(String)
        /// The people assigned. A card with several shows in each lane.
        case people
    }

    /// Saved per board, so keep it stable.
    public var id: String
    public var title: String
    public var source: Source

    public init(id: String, title: String, source: Source) {
        self.id = id
        self.title = title
        self.source = source
    }

    public static let columns = BoardGrouping(id: "columns", title: "Columns", source: .columns)
    public static let state = BoardGrouping(id: "state", title: "State", source: .field(WorkFieldKey.state))
    public static let area = BoardGrouping(id: "area", title: "Area", source: .field(WorkFieldKey.area))
    public static let iteration = BoardGrouping(id: "iteration", title: "Iteration",
                                                source: .field(WorkFieldKey.iteration))
    public static let kind = BoardGrouping(id: "kind", title: "Type", source: .field(WorkFieldKey.kind))
    public static let priority = BoardGrouping(id: "priority", title: "Priority",
                                               source: .field(WorkFieldKey.priority))
    public static let assigned = BoardGrouping(id: "assigned", title: "Assigned", source: .people)

    /// Columns, then every field grouping the board knows.
    public static let builtIn: [BoardGrouping] = [.columns, .state, .area, .iteration, .kind, .priority, .assigned]

    /// A lane's value, and the name it shows under.
    struct Value: Equatable {
        var key: String
        var name: String
    }

    var groupsByColumns: Bool { source == .columns }

    /// The values an item has for this grouping: none when it is empty, and
    /// several for people.
    func values(of item: WorkItem) -> [Value] {
        switch source {
        case .columns:
            return []
        case .people:
            return item.people.map { Value(key: $0.id, name: $0.name ?? $0.id) }
        case .field(let key):
            switch key {
            case WorkFieldKey.state:
                return item.stateName.isEmpty ? [] : [Value(key: item.stateName, name: item.stateName)]
            case WorkFieldKey.area:
                return item.area.flatMap { $0.isEmpty ? nil : Value(key: $0, name: $0) }.map { [$0] } ?? []
            case WorkFieldKey.kind:
                return item.kind.flatMap { $0.isEmpty ? nil : Value(key: $0, name: $0) }.map { [$0] } ?? []
            case WorkFieldKey.priority:
                return item.priority.map { [Value(key: String($0), name: "Priority \($0)")] } ?? []
            case WorkFieldKey.iteration:
                return item.plan.map { [Value(key: $0.id, name: $0.title)] } ?? []
            default:
                return item.fields?[key].flatMap { $0.isEmpty ? nil : Value(key: $0, name: $0) }.map { [$0] } ?? []
            }
        }
    }

    /// The lanes for some cards: the distinct values found, in a sensible
    /// order, then "None" for cards with no value. A card with no item has no
    /// value. `stateOrder` is the order states take; `item` finds a card's item.
    func lanes(for cards: [WorkBoardCard], item: (WorkBoardCard) -> WorkItem?,
               stateOrder: [String] = []) -> [BoardLane] {
        var found: [String: BoardLane] = [:]
        var dueDates: [String: Date] = [:]
        var none: [WorkBoardCard] = []
        for card in cards {
            let own = item(card)
            let values = own.map(values(of:)) ?? []
            if values.isEmpty { none.append(card) }
            for value in values {
                var lane = found[value.key] ?? BoardLane(key: value.key, name: value.name, cards: [])
                lane.cards.append(card)
                found[value.key] = lane
            }
            if let plan = own?.plan, let due = plan.dueOn { dueDates[plan.id] = due }
        }
        let order = stateOrder.map { $0.lowercased() }
        let lanes = found.values.sorted { lhs, rhs in
            let (leftKey, rightKey) = (lhs.key ?? "", rhs.key ?? "")
            switch source {
            case .field(WorkFieldKey.priority):
                let (left, right) = (Int(leftKey) ?? .max, Int(rightKey) ?? .max)
                if left != right { return left < right }
            case .field(WorkFieldKey.state):
                switch (order.firstIndex(of: leftKey.lowercased()), order.firstIndex(of: rightKey.lowercased())) {
                case let (left?, right?) where left != right: return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            case .field(WorkFieldKey.iteration):
                switch (dueDates[leftKey], dueDates[rightKey]) {
                case let (left?, right?) where left != right: return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            default:
                break
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return none.isEmpty ? lanes : lanes + [BoardLane(key: nil, name: Self.noneTitle, cards: none)]
    }

    static let noneTitle = "None"

    /// The change a drop makes: sets the field, or swaps one person, from the
    /// lane `from` to the lane `to` (nil for None). Nil when the drop means
    /// nothing, such as onto the lane the item is in.
    func change(moving item: WorkItem, from: String?, to: String?) -> WorkItemChange? {
        guard from != to else { return nil }
        switch source {
        case .columns:
            return nil
        case .people:
            let has = item.people.contains { $0.id == to }
            let add = to.flatMap { has ? nil : [$0] } ?? []
            let remove = from.flatMap { id in item.people.contains { $0.id == id } ? [id] : nil } ?? []
            return add.isEmpty && remove.isEmpty ? nil : WorkItemChange(addPeople: add, removePeople: remove)
        case .field(let key):
            if key == WorkFieldKey.state, to == nil { return nil }
            guard values(of: item).map(\.key) != (to.map { [$0] } ?? []) else { return nil }
            return WorkItemChange(setFields: [key: to ?? ""])
        }
    }

    /// Whether a provider can make this grouping's drops.
    func canMove(features: ProjectFeatures) -> Bool {
        switch source {
        case .columns: return features.contains(.boards)
        case .people: return features.contains(.people)
        case .field: return features.contains(.edit) && features.contains(.fields)
        }
    }
}

/// A lane of a board grouped by a field.
struct BoardLane: Identifiable, Equatable {
    /// The value, or nil for None.
    var key: String?
    var name: String
    var cards: [WorkBoardCard]

    var id: String { key.map { "value:" + $0 } ?? "none" }
}

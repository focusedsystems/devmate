import Foundation

/// The Projects view's filters, applied to the loaded work items. The stored
/// keys stay `repo`, `label`, `assignee` and `milestone`, so a filter an app
/// has already saved keeps working.
public struct IssueQuery: Equatable, Sendable, Codable {
    public enum StateFilter: String, CaseIterable, Sendable, Codable {
        case open = "Open"
        case closed = "Closed"
        case all = "All"
    }

    public var container: String?
    /// A name from `WorkProjects`, or `IssueQuery.noProject`.
    public var project: String?
    /// How items divide into projects, filled in by whoever filters and never
    /// saved. Without it `project` filters nothing.
    public var projects: WorkProjects?
    public var tag: String?
    /// A person's id, or `IssueQuery.unassigned`.
    public var person: String?
    /// A plan's title, or `IssueQuery.noPlan`.
    public var plan: String?
    public var state: StateFilter = .open
    public var search: String = ""
    /// Further filters that take several values at once. An item matches when
    /// its value is any of the set's; an empty set filters nothing.
    public var areas: Set<String> = []
    public var iterations: Set<String> = []
    public var kinds: Set<String> = []
    /// The host's own state names, such as New or Active.
    public var stateNames: Set<String> = []
    public var priorities: Set<Int> = []
    /// People's ids, which may include `IssueQuery.unassigned`.
    public var people: Set<String> = []
    /// The title of the top-level item the work rolls up to. What rolls up to
    /// it depends on how items connect, so whoever filters fills in
    /// `rollupMembers`, which is never saved.
    public var rollup: String?
    public var rollupMembers: Set<WorkItem.ID>?

    public static let unassigned = "\u{0}unassigned"
    public static let noPlan = "\u{0}none"
    public static let noProject = "\u{0}noproject"
    public static let noArea = "\u{0}noarea"

    /// Whether closed items show as well as open ones.
    public var includeClosed: Bool {
        get { state == .all }
        set { state = newValue ? .all : .open }
    }

    enum CodingKeys: String, CodingKey {
        case container = "repo"
        case tag = "label"
        case person = "assignee"
        case plan = "milestone"
        case state, search, areas, iterations, kinds, priorities, people, rollup, project, stateNames
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        container = try values.decodeIfPresent(String.self, forKey: .container)
        tag = try values.decodeIfPresent(String.self, forKey: .tag)
        person = try values.decodeIfPresent(String.self, forKey: .person)
        plan = try values.decodeIfPresent(String.self, forKey: .plan)
        state = try values.decodeIfPresent(StateFilter.self, forKey: .state) ?? .open
        search = try values.decodeIfPresent(String.self, forKey: .search) ?? ""
        areas = try values.decodeIfPresent(Set<String>.self, forKey: .areas) ?? []
        iterations = try values.decodeIfPresent(Set<String>.self, forKey: .iterations) ?? []
        kinds = try values.decodeIfPresent(Set<String>.self, forKey: .kinds) ?? []
        priorities = try values.decodeIfPresent(Set<Int>.self, forKey: .priorities) ?? []
        people = try values.decodeIfPresent(Set<String>.self, forKey: .people) ?? []
        rollup = try values.decodeIfPresent(String.self, forKey: .rollup)
        project = try values.decodeIfPresent(String.self, forKey: .project)
        stateNames = try values.decodeIfPresent(Set<String>.self, forKey: .stateNames) ?? []
    }

    public init(container: String? = nil, tag: String? = nil, person: String? = nil, plan: String? = nil,
                state: StateFilter = .open, search: String = "") {
        self.container = container
        self.tag = tag
        self.person = person
        self.plan = plan
        self.state = state
        self.search = search
    }

    public var isFiltered: Bool {
        container != nil || tag != nil || person != nil || plan != nil || !search.isEmpty || !areas.isEmpty
            || !iterations.isEmpty || !kinds.isEmpty || !priorities.isEmpty || !people.isEmpty || rollup != nil || project != nil || !stateNames.isEmpty
    }

    /// How many of the multi-value filters are on, for a badge.
    public var multiFilterCount: Int {
        [areas.isEmpty, iterations.isEmpty, kinds.isEmpty, priorities.isEmpty, people.isEmpty, stateNames.isEmpty].filter { !$0 }.count
    }

    public func matches(_ item: WorkItem) -> Bool {
        switch state {
        case .open where !item.isOpen: return false
        case .closed where item.isOpen: return false
        default: break
        }
        if let container, item.container != container { return false }
        if let project, let projects, projects.key(for: item) != project { return false }
        if rollup != nil, let rollupMembers, !rollupMembers.contains(item.id) { return false }
        if let tag, !item.tags.contains(where: { $0.name == tag }) { return false }
        if let person {
            if person == Self.unassigned {
                if !item.people.isEmpty { return false }
            } else if !item.people.contains(where: { $0.id == person }) {
                return false
            }
        }
        if let plan {
            if plan == Self.noPlan {
                if item.plan != nil { return false }
            } else if item.plan?.title != plan {
                return false
            }
        }
        if !areas.isEmpty, !areas.contains(item.area ?? Self.noArea) { return false }
        if !iterations.isEmpty, !iterations.contains(item.plan?.title ?? Self.noPlan) { return false }
        if !stateNames.isEmpty, !stateNames.contains(item.stateName) { return false }
        if !kinds.isEmpty, !kinds.contains(item.kind ?? "") { return false }
        if !priorities.isEmpty, !priorities.contains(item.priority ?? 0) { return false }
        if !people.isEmpty {
            let ids = item.people.isEmpty ? [Self.unassigned] : item.people.map(\.id)
            if people.isDisjoint(with: ids) { return false }
        }
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !needle.isEmpty {
            let haystack = [item.title, item.container, item.author?.id ?? "",
                            item.tags.map(\.name).joined(separator: " "),
                            item.people.map(\.id).joined(separator: " "),
                            item.people.compactMap(\.name).joined(separator: " "),
                            item.plan?.title ?? "", item.stateName, item.kind ?? "", item.area ?? "",
                            item.body ?? item.searchText ?? "", item.priority.map { "p\($0)" } ?? ""].joined(separator: " ").lowercased()
            if let number = Self.number(in: needle) {
                if item.number != number && !haystack.contains(needle) { return false }
            } else if !haystack.contains(needle) {
                return false
            }
        }
        return true
    }

    public func apply(_ items: [WorkItem]) -> [WorkItem] { items.filter(matches) }

    /// The number a search names: `123`, `#123`, or a provider's own prefix
    /// such as `XY#123`.
    public static func number(in search: String) -> Int? {
        let text = search.trimmingCharacters(in: .whitespaces)
        let digits = text.lastIndex(of: "#").map { String(text[text.index(after: $0)...]) } ?? text
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return nil }
        if let hash = text.lastIndex(of: "#"), !text[..<hash].allSatisfy(\.isLetter) { return nil }
        return Int(digits)
    }
}

/// One column of a grouped board. `key` is nil for the "None" column, so a tag
/// actually called "None" stays a column of its own.
public struct WorkItemColumn: Identifiable, Sendable {
    public var key: String?
    public var name: String
    public var items: [WorkItem]

    public var id: String { key.map { "key:" + $0 } ?? "none" }

    public init(key: String?, name: String, items: [WorkItem]) {
        self.key = key
        self.name = name
        self.items = items
    }
}

/// How the board groups work items when no provider board is in use.
public enum IssueGrouping: String, CaseIterable, Sendable, Codable {
    case plan = "Milestone"
    case tag = "Label"
    case person = "Assignee"
    case container = "Repository"
    case state = "State"
    /// By the provider's own state names, in `stateOrder`.
    case status = "Status"
    case area = "Area"
    case kind = "Type"
    case priority = "Priority"

    public static let noneTitle = "None"
    public static let openKey = "open"
    public static let closedKey = "closed"

    /// Columns in order: named groups alphabetically (plans by due date), then
    /// "None" last. An item with two tags shows in both tag columns.
    public func columns(for items: [WorkItem], vocabulary: ProjectsVocabulary = .generic,
                        stateOrder: [String] = [], unassignedFirst: Bool = false) -> [WorkItemColumn] {
        var groups: [String: [WorkItem]] = [:]
        var none: [WorkItem] = []
        var dueDates: [String: Date] = [:]
        for item in items {
            let found = keys(item)
            if found.isEmpty { none.append(item) }
            for key in found { groups[key, default: []].append(item) }
            if let plan = item.plan, let due = plan.dueOn { dueDates[plan.title] = due }
        }
        let names = groups.keys.sorted { lhs, rhs in
            if self == .state { return lhs == Self.openKey }
            if self == .priority { return (Int(lhs) ?? .max) < (Int(rhs) ?? .max) }
            if self == .status {
                let order = stateOrder.map { $0.lowercased() }
                switch (order.firstIndex(of: lhs.lowercased()), order.firstIndex(of: rhs.lowercased())) {
                case let (left?, right?): return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            }
            if self == .plan {
                switch (dueDates[lhs], dueDates[rhs]) {
                case let (left?, right?) where left != right: return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        var result = names.map { key in
            WorkItemColumn(key: key, name: columnName(key, vocabulary: vocabulary), items: groups[key] ?? [])
        }
        if !none.isEmpty {
            let column = WorkItemColumn(key: nil, name: self == .person && unassignedFirst ? "Unassigned" : Self.noneTitle,
                                        items: none)
            if self == .person && unassignedFirst { result.insert(column, at: 0) } else { result.append(column) }
        }
        return result
    }

    private func columnName(_ key: String, vocabulary: ProjectsVocabulary) -> String {
        if self == .priority { return "Priority \(key)" }
        guard self == .state else { return key }
        return key == Self.openKey ? vocabulary.openTitle : vocabulary.closedTitle
    }

    public func keys(_ item: WorkItem) -> [String] {
        switch self {
        case .plan: return item.plan.map { [$0.title] } ?? []
        case .tag: return item.tags.map(\.name)
        case .person: return item.people.map(\.id)
        case .container: return [item.container]
        case .state: return [item.isOpen ? Self.openKey : Self.closedKey]
        case .status: return [item.stateName]
        case .area: return item.area.map { [$0] } ?? []
        case .kind: return item.kind.map { [$0] } ?? []
        case .priority: return item.priority.map { [String($0)] } ?? []
        }
    }

    /// The change that moves `item` from one column to another, or nil when
    /// the move means nothing. Moving between tag or person columns swaps that
    /// one value and leaves the item's others alone.
    public func change(moving item: WorkItem, from: String?, to: String?,
                       closeReason: WorkCloseReason? = nil, plans: [WorkPlan] = []) -> WorkItemChange? {
        guard from != to else { return nil }
        switch self {
        case .container:
            return nil
        case .status:
            guard let to, item.stateName != to else { return nil }
            return WorkItemChange(setFields: [WorkFieldKey.state: to])
        case .kind:
            guard let to, item.kind != to else { return nil }
            return WorkItemChange(setFields: [WorkFieldKey.kind: to])
        case .area:
            guard (to ?? "") != (item.area ?? "") else { return nil }
            return WorkItemChange(setFields: [WorkFieldKey.area: to ?? ""])
        case .priority:
            guard (to ?? "") != (item.priority.map(String.init) ?? "") else { return nil }
            return WorkItemChange(setFields: [WorkFieldKey.priority: to ?? ""])
        case .state:
            if to == Self.openKey, !item.isOpen { return WorkItemChange(state: .reopen) }
            if to == Self.closedKey, item.isOpen { return WorkItemChange(state: .close(closeReason)) }
            return nil
        case .plan:
            guard let to else { return item.plan == nil ? nil : WorkItemChange(plan: .remove) }
            guard item.plan?.title != to else { return nil }
            return WorkItemChange(plan: .set(plans.first { $0.title == to }?.id ?? to))
        case .tag:
            let has = item.tags.contains { $0.name == to }
            let add = to.flatMap { has ? nil : [$0] } ?? []
            let remove = from.flatMap { name in item.tags.contains { $0.name == name } ? [name] : nil } ?? []
            return add.isEmpty && remove.isEmpty ? nil : WorkItemChange(addTags: add, removeTags: remove)
        case .person:
            let has = item.people.contains { $0.id == to }
            let add = to.flatMap { has ? nil : [$0] } ?? []
            let remove = from.flatMap { id in item.people.contains { $0.id == id } ? [id] : nil } ?? []
            return add.isEmpty && remove.isEmpty ? nil : WorkItemChange(addPeople: add, removePeople: remove)
        }
    }

    /// Whether a card can be dragged between this grouping's columns.
    public func isMovable(features: ProjectFeatures) -> Bool {
        switch self {
        case .container: return false
        case .state: return features.contains(.closeReopen)
        case .plan: return features.contains(.plans)
        case .tag: return features.contains(.tags)
        case .person: return features.contains(.people)
        case .status, .area, .kind, .priority: return features.contains(.edit) && features.contains(.fields)
        }
    }

    public func title(vocabulary: ProjectsVocabulary) -> String {
        switch self {
        case .plan: return vocabulary.plan
        case .tag: return vocabulary.tag
        case .person: return vocabulary.person
        case .container: return vocabulary.container
        case .state: return vocabulary.state
        case .status: return "Status"
        case .area: return "Area"
        case .kind: return "Type"
        case .priority: return "Priority"
        }
    }

    /// The groupings a provider's features support.
    public static func available(features: ProjectFeatures) -> [IssueGrouping] {
        allCases.filter { grouping in
            switch grouping {
            case .plan: return features.contains(.plans)
            case .tag: return features.contains(.tags)
            case .person: return features.contains(.people)
            case .container, .state: return true
            case .status, .area, .kind, .priority: return features.contains(.fields)
            }
        }
    }
}

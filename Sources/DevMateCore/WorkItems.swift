import Foundation

// The Projects view's models. They name no provider: a provider maps its own
// issues, tags, people and plans onto these and says what to call them.

public struct WorkPerson: Codable, Hashable, Sendable, Identifiable {
    /// What the provider assigns by: a login or an account name.
    public var id: String
    public var name: String?
    /// The provider's own stable id for the person, when it has one apart
    /// from `id`, such as the one a mention names.
    public var key: String?

    public init(id: String, name: String? = nil, key: String? = nil) {
        self.id = id
        self.name = name
        self.key = key
    }

    public var display: String { (name?.isEmpty == false ? name : nil) ?? id }
}

public struct WorkTag: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    /// Six hex digits, no `#`.
    public var color: String?
    public var description: String?

    public var id: String { name }

    public init(name: String, color: String? = nil, description: String? = nil) {
        self.name = name
        self.color = color
        self.description = description
    }
}

/// A milestone, an iteration or the like.
public struct WorkPlan: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var dueOn: Date?

    public init(id: String, title: String, dueOn: Date? = nil) {
        self.id = id
        self.title = title
        self.dueOn = dueOn
    }
}

public struct WorkComment: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var author: WorkPerson?
    public var body: String
    public var createdAt: Date?
    public var url: String?
    /// The comment as the provider keeps it, when that is HTML.
    public var html: String?
    /// True when the signed-in person wrote it, so it can be edited or deleted.
    public var isOwn: Bool?
    public var reactions: [WorkReaction]?

    public init(id: String, author: WorkPerson?, body: String, createdAt: Date?, url: String?, html: String? = nil,
                isOwn: Bool? = nil, reactions: [WorkReaction]? = nil) {
        self.id = id
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.url = url
        self.html = html
        self.isOwn = isOwn
        self.reactions = reactions
    }
}

/// One kind of reaction on a comment and how many people gave it.
public struct WorkReaction: Codable, Hashable, Sendable, Identifiable {
    /// The provider's name for it, such as "like" or "+1".
    public var id: String
    public var count: Int
    /// True when the signed-in person gave it.
    public var isMine: Bool

    public init(id: String, count: Int, isMine: Bool = false) {
        self.id = id
        self.count = count
        self.isMine = isMine
    }
}

/// Code linked to a work item: a pull request, a commit or a branch.
public struct WorkLink: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable { case pullRequest, commit, branch, other }

    public var kind: Kind
    public var container: String
    public var number: Int
    public var title: String
    public var url: String
    /// OPEN, CLOSED or MERGED.
    public var state: String
    /// True when merging it closes the item.
    public var closesItem: Bool

    /// The commit's hash or the branch's name, for a link that is not a
    /// pull request.
    public var name: String?

    public var id: String {
        kind == .pullRequest ? "\(container)#\(number)" : "\(kind.rawValue):\(container):\(name ?? String(number))"
    }

    public init(container: String, number: Int, title: String, url: String, state: String, closesItem: Bool,
                kind: Kind = .pullRequest, name: String? = nil) {
        self.container = container
        self.number = number
        self.title = title
        self.url = url
        self.state = state
        self.closesItem = closesItem
        self.kind = kind
        self.name = name
    }

    enum CodingKeys: String, CodingKey { case kind, container, number, title, url, state, closesItem, name }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .pullRequest
        container = try values.decode(String.self, forKey: .container)
        number = try values.decode(Int.self, forKey: .number)
        title = try values.decode(String.self, forKey: .title)
        url = try values.decode(String.self, forKey: .url)
        state = try values.decode(String.self, forKey: .state)
        closesItem = try values.decode(Bool.self, forKey: .closesItem)
        name = try values.decodeIfPresent(String.self, forKey: .name)
    }
}

public struct WorkItem: Codable, Hashable, Sendable, Identifiable {
    public enum Resolution: String, Codable, Hashable, Sendable {
        case completed, notPlanned
    }

    public var container: String
    public var number: Int
    public var title: String
    public var isOpen: Bool
    /// The provider's own name for the state.
    public var stateName: String
    /// Why a closed item closed.
    public var resolution: Resolution?
    public var author: WorkPerson?
    public var tags: [WorkTag]
    public var people: [WorkPerson]
    public var plan: WorkPlan?
    public var createdAt: Date?
    public var updatedAt: Date?
    public var closedAt: Date?
    public var url: String
    /// Only once the item has been read in full.
    public var body: String?
    public var comments: [WorkComment]?
    /// The provider's own type for the item, such as "Bug" or "Epic", when it
    /// has types.
    public var kind: String?
    /// The area or component the item sits in.
    public var area: String?
    /// One is most urgent.
    public var priority: Int?
    public var dueDate: Date?
    /// The board column the item sits in, when the provider has one.
    public var boardColumn: String?
    public var changedBy: WorkPerson?
    public var stateChangedAt: Date?
    public var resolvedAt: Date?
    public var closedBy: WorkPerson?
    /// Nil when the provider has no locking.
    public var locked: Bool?
    /// The number of the item's parent, when it has one.
    public var parentNumber: Int?
    /// Further fields by key, as the provider's field schema names them.
    public var fields: [String: String]?
    /// Set when `body` is the provider's own HTML.
    public var bodyHTML: String?
    /// The start of the body, which a list read carries so a search can match
    /// it without reading every item in full.
    public var searchText: String?
    /// The version of the item this was read from, on a full read from a
    /// provider that numbers them.
    public var revision: Int?

    public var isLocked: Bool {
        get { locked ?? false }
        set { locked = newValue }
    }

    /// The iteration or milestone, which a provider keeps as the plan.
    public var iteration: String? { plan?.title }

    public var id: String { "\(container)#\(number)" }

    public init(container: String, number: Int, title: String, isOpen: Bool = true, stateName: String? = nil,
                resolution: Resolution? = nil, author: WorkPerson? = nil, tags: [WorkTag] = [],
                people: [WorkPerson] = [], plan: WorkPlan? = nil, createdAt: Date? = nil, updatedAt: Date? = nil,
                closedAt: Date? = nil, url: String = "", body: String? = nil, comments: [WorkComment]? = nil,
                kind: String? = nil, area: String? = nil, priority: Int? = nil, dueDate: Date? = nil,
                boardColumn: String? = nil, changedBy: WorkPerson? = nil, stateChangedAt: Date? = nil,
                resolvedAt: Date? = nil, closedBy: WorkPerson? = nil, locked: Bool? = nil, parentNumber: Int? = nil,
                fields: [String: String]? = nil, bodyHTML: String? = nil, searchText: String? = nil) {
        self.searchText = searchText
        self.area = area
        self.priority = priority
        self.dueDate = dueDate
        self.boardColumn = boardColumn
        self.changedBy = changedBy
        self.stateChangedAt = stateChangedAt
        self.resolvedAt = resolvedAt
        self.closedBy = closedBy
        self.locked = locked
        self.parentNumber = parentNumber
        self.fields = fields
        self.bodyHTML = bodyHTML
        self.container = container
        self.number = number
        self.title = title
        self.isOpen = isOpen
        self.stateName = stateName ?? (isOpen ? "Open" : "Closed")
        self.resolution = resolution
        self.author = author
        self.tags = tags
        self.people = people
        self.plan = plan
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.closedAt = closedAt
        self.url = url
        self.body = body
        self.comments = comments
        self.kind = kind
    }

    /// The item without its body and comments, as lists hold it.
    public var summary: WorkItem {
        var copy = self
        copy.body = nil
        copy.bodyHTML = nil
        copy.comments = nil
        copy.revision = nil
        return copy
    }

    /// The item as untrusted text for the lane safety layer.
    public func untrustedIssue(provider: LaneItemProvider) -> UntrustedIssue {
        UntrustedIssue(provider: provider, repo: container, number: number, url: url, title: title,
                       labels: tags.map(\.name), plan: plan?.title, body: body)
    }

    /// What the item will look like once `change` lands, for an optimistic
    /// update. `metadata` supplies colours and titles for what is added.
    public func applying(_ change: WorkItemChange, metadata: WorkMetadata = .init()) -> WorkItem {
        var item = self
        if let title = change.title { item.title = title }
        if let body = change.body {
            item.body = body
            item.bodyHTML = nil
        }
        item.tags.removeAll { change.removeTags.contains($0.name) }
        for name in change.addTags where !item.tags.contains(where: { $0.name == name }) {
            item.tags.append(metadata.tags.first { $0.name == name } ?? WorkTag(name: name))
        }
        item.people.removeAll { change.removePeople.contains($0.id) }
        for id in change.addPeople where !item.people.contains(where: { $0.id == id }) {
            item.people.append(metadata.people.first { $0.id == id } ?? WorkPerson(id: id))
        }
        switch change.plan {
        case .set(let id): item.plan = metadata.plans.first { $0.id == id } ?? WorkPlan(id: id, title: id)
        case .remove: item.plan = nil
        case nil: break
        }
        switch change.state {
        case .close(let reason):
            item.isOpen = false
            item.stateName = "Closed"
            item.resolution = reason?.resolution ?? .completed
        case .reopen:
            item.isOpen = true
            item.stateName = "Open"
            item.resolution = nil
            item.closedAt = nil
        case nil: break
        }
        if let locked = change.locked { item.locked = locked }
        for (key, value) in change.setFields { item.setField(key, to: value, metadata: metadata) }
        return item
    }

    /// Sets one field by its generic key, as a change will once it lands.
    mutating func setField(_ key: String, to value: String, metadata: WorkMetadata) {
        let empty = value.isEmpty
        switch key {
        case WorkFieldKey.state:
            stateName = value
            let closed = metadata.closedStates.isEmpty ? WorkFieldKey.defaultClosedStates : metadata.closedStates
            isOpen = !closed.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        case WorkFieldKey.kind: kind = empty ? nil : value
        case WorkFieldKey.priority: priority = Int(value)
        case WorkFieldKey.area: area = empty ? nil : value
        case WorkFieldKey.iteration:
            plan = empty ? nil : (metadata.plans.first { $0.id == value } ?? WorkPlan(id: value, title: value))
        case WorkFieldKey.dueDate: dueDate = empty ? nil : WorkFieldKey.parseDate(value)
        default:
            var all = fields ?? [:]
            if empty { all[key] = nil } else { all[key] = value }
            fields = all
        }
    }
}

/// One way to close an item, as its provider offers it.
public struct WorkCloseReason: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var resolution: WorkItem.Resolution

    public init(id: String, title: String, resolution: WorkItem.Resolution) {
        self.id = id
        self.title = title
        self.resolution = resolution
    }
}

/// A change to a work item. Anything left empty stays as it is.
public struct WorkItemChange: Equatable, Sendable {
    public enum PlanChange: Equatable, Sendable { case set(String), remove }
    public enum StateChange: Equatable, Sendable { case close(WorkCloseReason?), reopen }

    public var title: String?
    public var body: String?
    public var addTags: [String]
    public var removeTags: [String]
    public var addPeople: [String]
    public var removePeople: [String]
    public var plan: PlanChange?
    public var state: StateChange?
    /// Fields to set by key; an empty value clears one. A key is one of
    /// `WorkFieldKey`'s or a field the provider's schema names.
    public var setFields: [String: String]
    public var locked: Bool?
    /// The version the change was made from. A provider that numbers versions
    /// refuses the change with `WorkItemChangedError` once that is not the
    /// current one.
    public var ifRevision: Int?

    public init(title: String? = nil, body: String? = nil, addTags: [String] = [], removeTags: [String] = [],
                addPeople: [String] = [], removePeople: [String] = [], plan: PlanChange? = nil,
                state: StateChange? = nil, setFields: [String: String] = [:], locked: Bool? = nil,
                ifRevision: Int? = nil) {
        self.ifRevision = ifRevision
        self.setFields = setFields
        self.locked = locked
        self.title = title
        self.body = body
        self.addTags = addTags
        self.removeTags = removeTags
        self.addPeople = addPeople
        self.removePeople = removePeople
        self.plan = plan
        self.state = state
    }
}

/// An item was changed by someone else since it was read.
public struct WorkItemChangedError: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "It was changed somewhere else since it was read." }
}

/// A new work item.
public struct WorkItemDraft: Equatable, Sendable {
    public var container: String
    public var title: String
    public var body: String
    public var tags: [String]
    public var people: [String]
    public var plan: String?
    /// The provider's type for it, such as "Bug".
    public var kind: String?
    public var priority: Int?
    public var area: String?
    /// The id of the board it goes on, for a provider that places new items
    /// by board.
    public var board: String?
    public var fields: [String: String]
    /// The initial state or board status, when it should not be the default.
    public var status: String?

    public init(container: String, title: String, body: String = "", tags: [String] = [], people: [String] = [],
                plan: String? = nil, kind: String? = nil, priority: Int? = nil, area: String? = nil,
                board: String? = nil, fields: [String: String] = [:], status: String? = nil) {
        self.kind = kind
        self.priority = priority
        self.area = area
        self.board = board
        self.fields = fields
        self.status = status
        self.container = container
        self.title = title
        self.body = body
        self.tags = tags
        self.people = people
        self.plan = plan
    }
}

extension WorkItemDraft {
    /// A draft prefilled from an existing item, for "Create New Alike".
    public init(from item: WorkItem) {
        self.init(container: item.container, title: item.title, body: item.body ?? "", tags: item.tags.map(\.name),
                  people: item.people.map(\.id), plan: item.plan?.id, kind: item.kind, priority: item.priority,
                  area: item.area, fields: item.fields ?? [:])
    }
}

/// The tags, plans and people an item in one container can have.
public struct WorkMetadata: Equatable, Sendable {
    public var tags: [WorkTag]
    public var plans: [WorkPlan]
    public var people: [WorkPerson]
    /// The types an item can have.
    public var kinds: [String]
    public var areas: [String]
    public var priorities: [Int]
    /// Each type's own states, in the order the provider lists them, by type.
    public var statesByKind: [String: [String]]
    /// Which states count as closed, from the provider's own categories.
    public var closedStates: Set<String>
    /// The repositories a code link or branch can name.
    public var repositories: [String]

    public init(tags: [WorkTag] = [], plans: [WorkPlan] = [], people: [WorkPerson] = [], kinds: [String] = [],
                areas: [String] = [], priorities: [Int] = [], statesByKind: [String: [String]] = [:],
                closedStates: Set<String> = [], repositories: [String] = []) {
        self.kinds = kinds
        self.areas = areas
        self.priorities = priorities
        self.statesByKind = statesByKind
        self.closedStates = closedStates
        self.repositories = repositories
        self.tags = tags
        self.plans = plans
        self.people = people
    }
}

// MARK: Boards

public struct WorkBoardSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct WorkBoardColumn: Codable, Hashable, Sendable, Identifiable {
    /// Where a column sits in the flow, for its colour.
    public enum Kind: String, Codable, Hashable, Sendable { case incoming, inProgress, outgoing }

    public var id: String
    public var name: String
    /// False for a column a card cannot be moved into, such as "No Status".
    public var acceptsDrops: Bool
    public var kind: Kind?

    public init(id: String, name: String, acceptsDrops: Bool = true, kind: Kind? = nil) {
        self.id = id
        self.name = name
        self.acceptsDrops = acceptsDrops
        self.kind = kind
    }
}

public struct WorkBoardCard: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var columnID: String
    /// The work item this card shows, when it is one in the loaded list.
    public var itemID: String?
    /// The container it belongs to, when it has one.
    public var container: String?
    public var subtitle: String
    public var url: String?
    /// The provider's name for the lane inside a column, such as a swimlane
    /// or a source board, so a column can show one section per source.
    public var section: String?
    /// The item's own details, for a card that shows more than its title.
    public var item: WorkItem?

    public init(id: String, title: String, columnID: String, itemID: String? = nil, container: String? = nil,
                subtitle: String = "", url: String? = nil, section: String? = nil, item: WorkItem? = nil) {
        self.section = section
        self.item = item
        self.id = id
        self.title = title
        self.columnID = columnID
        self.itemID = itemID
        self.container = container
        self.subtitle = subtitle
        self.url = url
    }
}

public struct WorkBoard: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var columns: [WorkBoardColumn]
    public var cards: [WorkBoardCard]
    /// What the provider needs to move a card. Opaque to everything else.
    public var context: [String: String]
    /// True when the board holds more cards than were read.
    public var truncated: Bool
    /// The most cards the read took, when it was cut short.
    public var limit: Int?
    /// The types each column's state applies to, by type then column, when
    /// the provider keeps a state behind each column.
    public var stateMappings: [String: [String: String]]

    public init(id: String, title: String, columns: [WorkBoardColumn], cards: [WorkBoardCard],
                context: [String: String] = [:], truncated: Bool = false, limit: Int? = nil,
                stateMappings: [String: [String: String]] = [:]) {
        self.truncated = truncated
        self.limit = limit
        self.stateMappings = stateMappings
        self.id = id
        self.title = title
        self.columns = columns
        self.cards = cards
        self.context = context
    }

    public func cards(in columnID: String) -> [WorkBoardCard] {
        cards.filter { $0.columnID == columnID }
    }

    /// The board with one card in another column.
    public func moving(_ cardID: String, to columnID: String) -> WorkBoard {
        var board = self
        if let index = board.cards.firstIndex(where: { $0.id == cardID }) { board.cards[index].columnID = columnID }
        return board
    }
}

/// A saved query, for a provider that has them.
public struct WorkQuerySummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// The container it belongs to, which the queries list groups by. When
    /// nil the list groups it by where most of its results come from.
    public var container: String?
    public var kind: WorkQueryKind
    /// The folder it is kept in, such as "Shared Queries/Team".
    public var folder: String?
    /// Where "Open in Browser" goes.
    public var url: String?
    /// The query's own text, such as its WIQL, for Copy Query.
    public var text: String?

    public init(id: String, title: String, container: String? = nil, kind: WorkQueryKind = .flat,
                folder: String? = nil, url: String? = nil, text: String? = nil) {
        self.text = text
        self.id = id
        self.title = title
        self.container = container
        self.kind = kind
        self.folder = folder
        self.url = url
    }

    enum CodingKeys: String, CodingKey { case id, title, container, kind, folder, url, text }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        text = try values.decodeIfPresent(String.self, forKey: .text)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        container = try values.decodeIfPresent(String.self, forKey: .container)
        kind = try values.decodeIfPresent(WorkQueryKind.self, forKey: .kind) ?? .flat
        folder = try values.decodeIfPresent(String.self, forKey: .folder)
        url = try values.decodeIfPresent(String.self, forKey: .url)
    }
}

/// Which item a link names: a container and a number.
public struct WorkItemReference: Codable, Hashable, Sendable {
    public var container: String
    public var number: Int

    public init(container: String, number: Int) {
        self.container = container
        self.number = number
    }

    /// The `WorkItem.id` it names.
    public var id: WorkItem.ID { "\(container)#\(number)" }

    /// Reads a `WorkItem.id` back.
    public init?(id: WorkItem.ID) {
        guard let hash = id.lastIndex(of: "#"), let number = Int(id[id.index(after: hash)...]) else { return nil }
        let container = String(id[..<hash])
        guard !container.isEmpty else { return nil }
        self.init(container: container, number: number)
    }
}

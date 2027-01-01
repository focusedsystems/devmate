import Foundation

/// What the Projects view may offer for a provider. Anything not declared
/// here does not appear.
public struct ProjectFeatures: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let create = ProjectFeatures(rawValue: 1 << 0)
    public static let edit = ProjectFeatures(rawValue: 1 << 1)
    public static let comment = ProjectFeatures(rawValue: 1 << 2)
    public static let tags = ProjectFeatures(rawValue: 1 << 3)
    public static let people = ProjectFeatures(rawValue: 1 << 4)
    public static let plans = ProjectFeatures(rawValue: 1 << 5)
    public static let closeReopen = ProjectFeatures(rawValue: 1 << 6)
    public static let linkedPullRequests = ProjectFeatures(rawValue: 1 << 7)
    public static let boards = ProjectFeatures(rawValue: 1 << 8)
    public static let queries = ProjectFeatures(rawValue: 1 << 9)
    /// `assignedItems()` lists everything assigned to the signed-in person.
    public static let assignedItems = ProjectFeatures(rawValue: 1 << 10)
    /// `allItems(options:)` reads every container in one request.
    public static let orgWideList = ProjectFeatures(rawValue: 1 << 11)
    /// `fieldSchema(for:)` describes the item's fields.
    public static let fields = ProjectFeatures(rawValue: 1 << 12)
    public static let relations = ProjectFeatures(rawValue: 1 << 13)
    public static let attachments = ProjectFeatures(rawValue: 1 << 14)
    /// `linkCandidates` and `addLink` link code to an item.
    public static let codeLinks = ProjectFeatures(rawValue: 1 << 15)
    public static let delete = ProjectFeatures(rawValue: 1 << 16)
    public static let lock = ProjectFeatures(rawValue: 1 << 17)
    public static let commentEditing = ProjectFeatures(rawValue: 1 << 18)
    public static let reactions = ProjectFeatures(rawValue: 1 << 19)
    public static let branches = ProjectFeatures(rawValue: 1 << 20)
    public static let createBoards = ProjectFeatures(rawValue: 1 << 21)
}

/// What a provider calls things in the filter row, the table and the detail.
public struct ProjectsVocabulary: Hashable, Sendable {
    public var container: String
    public var containerPlural: String
    public var tag: String
    public var person: String
    public var plan: String
    public var state: String
    public var openTitle: String
    public var closedTitle: String
    public var allTitle: String
    /// One item, such as "Issue".
    public var itemNoun: String
    /// Where "Open in Browser" goes, such as "the provider's site".
    public var siteName: String
    /// One line saying which images load in Markdown.
    public var imagePolicyNote: String

    public init(container: String, containerPlural: String, tag: String, person: String, plan: String,
                state: String = "State", openTitle: String = "Open", closedTitle: String = "Closed",
                allTitle: String = "All", itemNoun: String, siteName: String, imagePolicyNote: String) {
        self.container = container
        self.containerPlural = containerPlural
        self.tag = tag
        self.person = person
        self.plan = plan
        self.state = state
        self.openTitle = openTitle
        self.closedTitle = closedTitle
        self.allTitle = allTitle
        self.itemNoun = itemNoun
        self.siteName = siteName
        self.imagePolicyNote = imagePolicyNote
    }

    public static let generic = ProjectsVocabulary(container: "Container", containerPlural: "Containers", tag: "Tag",
                                                   person: "Person", plan: "Plan", itemNoun: "Item",
                                                   siteName: "the provider",
                                                   imagePolicyNote: "Images are not loaded")

    public func title(for state: IssueQuery.StateFilter) -> String {
        switch state {
        case .open: return openTitle
        case .closed: return closedTitle
        case .all: return allTitle
        }
    }
}

public struct ProjectsProviderError: LocalizedError, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The one thing the Projects view talks to. Calls run off the main thread.
public protocol ProjectsProvider: Sendable {
    var vocabulary: ProjectsVocabulary { get }
    var features: ProjectFeatures { get }
    /// The ways to close an item, first as the default.
    var closeReasons: [WorkCloseReason] { get }
    /// Set when lanes can open on this provider's items.
    var laneProvider: LaneItemProvider? { get }

    /// Whether Markdown from this provider may load an image from `url`.
    func allowsImage(_ url: URL?) -> Bool
    /// How to refer to an item in text.
    func reference(for item: WorkItem) -> String

    /// The signed-in person's id, for Mine.
    func currentPerson() async throws -> String?
    /// Every id the signed-in person goes by, for Mine. A provider over
    /// several hosts has one per host.
    func currentPeople() async throws -> Set<String>
    /// The ways to close this item, first as the default.
    func closeReasons(for item: WorkItem) -> [WorkCloseReason]
    /// Set when a lane can open on this item.
    func laneProvider(for item: WorkItem) -> LaneItemProvider?
    func items(in container: String) async throws -> [WorkItem]
    /// One item in full, with its body and comments.
    func item(container: String, number: Int) async throws -> WorkItem
    /// Several items by number, as a list shows them, closed ones included.
    /// One that cannot be read is left out.
    func items(numbered numbers: [Int], in container: String) async throws -> [WorkItem]
    /// `item` read again in full. A provider that spans hosts uses the row
    /// itself, not only its container, to find the host it came from.
    func fullItem(_ item: WorkItem) async throws -> WorkItem
    func links(for item: WorkItem) async throws -> [WorkLink]
    func metadata(for container: String) async throws -> WorkMetadata

    /// Returns the new item's number when it could be read back.
    func create(_ draft: WorkItemDraft) async throws -> Int?
    func apply(_ change: WorkItemChange, to item: WorkItem) async throws
    func comment(_ body: String, on item: WorkItem) async throws

    func boards() async throws -> [WorkBoardSummary]
    func board(id: String) async throws -> WorkBoard
    func move(_ card: WorkBoardCard, on board: WorkBoard, to column: WorkBoardColumn) async throws

    func savedQueries() async throws -> [WorkQuerySummary]
    func run(_ query: WorkQuerySummary) async throws -> [WorkItem]
    /// A query's results with their tree. Without one, `run` as a flat list.
    func results(of query: WorkQuerySummary) async throws -> WorkQueryResult

    /// The item a web address names, when it is one of this provider's, so a
    /// link to it can open in the view rather than the browser.
    func itemReference(for url: URL) -> WorkItemReference?

    // Optional capabilities. Each is gated by a `ProjectFeatures` flag, and a
    // provider without it answers as if the feature were absent.

    /// Everything assigned to the signed-in person, across containers.
    func assignedItems() async throws -> [WorkItem]
    /// A container's items, with a limit and closed ones when asked.
    func items(in container: String, options: WorkListOptions) async throws -> WorkListResult
    /// Every container's items in one read.
    func allItems(options: WorkListOptions) async throws -> WorkListResult
    /// A list in pages, the first as soon as it can be shown and then every
    /// other item, however many there are.
    func pages(of scope: WorkListScope, options: WorkListOptions) -> WorkListPages
    /// The fields the item has and how to edit them.
    func fieldSchema(for item: WorkItem) async throws -> [WorkFieldDescriptor]
    func relations(for item: WorkItem) async throws -> [WorkRelation]
    /// Everything under `item`, at every level, each naming its parent, read
    /// in one request. Nil when the provider cannot; its relations are then
    /// read one item at a time.
    func descendants(of item: WorkItem) async throws -> [WorkItem]?
    /// What blocks what among the unfinished items, across every container.
    func dependencies() async throws -> WorkDependencies
    func attachments(for item: WorkItem) async throws -> [WorkAttachment]
    /// Signs a request for an attachment or an image.
    func authorize(_ request: URLRequest) async throws -> URLRequest
    /// Code that could be linked to the item, matching `query`.
    func linkCandidates(for item: WorkItem, matching query: String) async throws -> [WorkLink]
    func addLink(_ link: WorkLink, to item: WorkItem) async throws
    func delete(_ item: WorkItem) async throws
    func editComment(_ comment: WorkComment, body: String, on item: WorkItem) async throws
    func deleteComment(_ comment: WorkComment, on item: WorkItem) async throws
    /// Adds the reaction, or takes it back when the person already gave it.
    func react(_ reaction: String, to comment: WorkComment, on item: WorkItem) async throws
    /// What a mention of `person` looks like in the comment box: plain text.
    func mention(_ person: WorkPerson) -> String
    /// Posts a comment whose text names `mentions`, each written as the
    /// text `mention(_:)` returned. A provider that links them does so
    /// itself and treats every other character of the body as text.
    func comment(_ body: String, mentions: [WorkPerson], on item: WorkItem) async throws
    /// Creates the branch and links it to the item.
    func createBranch(_ request: WorkBranchRequest, for item: WorkItem) async throws
    func createBoard(title: String, owner: String?) async throws -> WorkBoardSummary
}

extension ProjectsProvider {
    public var closeReasons: [WorkCloseReason] { [] }
    public var laneProvider: LaneItemProvider? { nil }
    public func allowsImage(_ url: URL?) -> Bool { false }
    public func reference(for item: WorkItem) -> String { item.id }
    public func currentPerson() async throws -> String? { nil }
    public func currentPeople() async throws -> Set<String> {
        guard let person = try await currentPerson() else { return [] }
        return [person]
    }
    public func closeReasons(for item: WorkItem) -> [WorkCloseReason] { closeReasons }
    public func laneProvider(for item: WorkItem) -> LaneItemProvider? { laneProvider }
    public func fullItem(_ item: WorkItem) async throws -> WorkItem {
        try await self.item(container: item.container, number: item.number)
    }
    public func items(numbered numbers: [Int], in container: String) async throws -> [WorkItem] {
        var found: [WorkItem] = []
        for number in numbers {
            try Task.checkCancellation()
            if let item = try? await item(container: container, number: number) { found.append(item.summary) }
        }
        return found
    }
    public func links(for item: WorkItem) async throws -> [WorkLink] { [] }
    public func metadata(for container: String) async throws -> WorkMetadata { WorkMetadata() }

    public func create(_ draft: WorkItemDraft) async throws -> Int? {
        throw ProjectsProviderError("This provider cannot create items.")
    }

    public func apply(_ change: WorkItemChange, to item: WorkItem) async throws {
        throw ProjectsProviderError("This provider cannot change items.")
    }

    public func comment(_ body: String, on item: WorkItem) async throws {
        throw ProjectsProviderError("This provider cannot add comments.")
    }

    public func boards() async throws -> [WorkBoardSummary] { [] }

    public func board(id: String) async throws -> WorkBoard {
        throw ProjectsProviderError("This provider has no boards.")
    }

    public func move(_ card: WorkBoardCard, on board: WorkBoard, to column: WorkBoardColumn) async throws {
        throw ProjectsProviderError("This provider cannot move cards.")
    }

    public func savedQueries() async throws -> [WorkQuerySummary] { [] }

    public func run(_ query: WorkQuerySummary) async throws -> [WorkItem] {
        throw ProjectsProviderError("This provider has no saved queries.")
    }

    public func results(of query: WorkQuerySummary) async throws -> WorkQueryResult {
        WorkQueryResult(items: try await run(query))
    }

    public func itemReference(for url: URL) -> WorkItemReference? { nil }

    public func assignedItems() async throws -> [WorkItem] { [] }

    public func items(in container: String, options: WorkListOptions) async throws -> WorkListResult {
        var found = try await items(in: container)
        if !options.includeClosed { found = found.filter(\.isOpen) }
        guard let limit = options.limit, found.count > limit else { return WorkListResult(items: found) }
        return WorkListResult(items: Array(found.prefix(limit)), truncated: true)
    }

    public func allItems(options: WorkListOptions) async throws -> WorkListResult {
        throw ProjectsProviderError("This provider cannot read every container at once.")
    }

    public func fieldSchema(for item: WorkItem) async throws -> [WorkFieldDescriptor] { [] }
    public func relations(for item: WorkItem) async throws -> [WorkRelation] { [] }
    public func descendants(of item: WorkItem) async throws -> [WorkItem]? { nil }
    public func dependencies() async throws -> WorkDependencies { WorkDependencies() }
    public func attachments(for item: WorkItem) async throws -> [WorkAttachment] { [] }
    public func authorize(_ request: URLRequest) async throws -> URLRequest { request }

    public func linkCandidates(for item: WorkItem, matching query: String) async throws -> [WorkLink] { [] }

    public func addLink(_ link: WorkLink, to item: WorkItem) async throws {
        throw ProjectsProviderError("This provider cannot link code.")
    }

    public func delete(_ item: WorkItem) async throws {
        throw ProjectsProviderError("This provider cannot delete items.")
    }

    public func editComment(_ comment: WorkComment, body: String, on item: WorkItem) async throws {
        throw ProjectsProviderError("This provider cannot edit comments.")
    }

    public func deleteComment(_ comment: WorkComment, on item: WorkItem) async throws {
        throw ProjectsProviderError("This provider cannot delete comments.")
    }

    public func react(_ reaction: String, to comment: WorkComment, on item: WorkItem) async throws {
        throw ProjectsProviderError("This provider has no reactions.")
    }

    public func mention(_ person: WorkPerson) -> String { "@" + person.id }

    public func comment(_ body: String, mentions: [WorkPerson], on item: WorkItem) async throws {
        try await comment(body, on: item)
    }

    public func createBranch(_ request: WorkBranchRequest, for item: WorkItem) async throws {
        throw ProjectsProviderError("This provider cannot create branches.")
    }

    public func createBoard(title: String, owner: String?) async throws -> WorkBoardSummary {
        throw ProjectsProviderError("This provider cannot create boards.")
    }
}

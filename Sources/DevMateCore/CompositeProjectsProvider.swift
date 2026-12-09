import Foundation

/// One host's provider and the containers it owns, for a mixed Projects view.
public struct ProjectsHostSource: Sendable {
    /// The host's name, as its filter chip shows it, such as "GitHub".
    public var name: String
    /// Which provider family the host is, for its brand mark.
    public var kind: RepoProviderKind?
    public var provider: any ProjectsProvider
    public var containers: [String]
    /// How lane prompts name this host's items. Nil keeps "Open Lane" off its
    /// items.
    public var lanePolicy: LanePromptPolicy?

    public init(name: String, kind: RepoProviderKind? = nil, provider: any ProjectsProvider, containers: [String],
                lanePolicy: LanePromptPolicy? = nil) {
        self.lanePolicy = lanePolicy
        self.name = name
        self.kind = kind
        self.provider = provider
        self.containers = containers
    }
}

/// Several hosts' Projects providers read as one, so every host's items list
/// together the way the Development lists do. A call about an item or a
/// container goes to the host that owns its container; boards and queries
/// carry their host in their id.
public struct CompositeProjectsProvider: ProjectsProvider {
    public let hosts: [ProjectsHostSource]
    private static let separator: Character = "\u{1F}"

    public init(hosts: [ProjectsHostSource]) {
        self.hosts = hosts
    }

    /// The host that owns `container`, or the first host when none lists it.
    public func hostIndex(for container: String) -> Int {
        let wanted = container.lowercased()
        return hosts.firstIndex { $0.containers.contains { $0.lowercased() == wanted } } ?? 0
    }

    public func host(for container: String) -> ProjectsHostSource? {
        hosts.isEmpty ? nil : hosts[hostIndex(for: container)]
    }

    private func provider(for container: String) throws -> any ProjectsProvider {
        guard let host = host(for: container) else { throw ProjectsProviderError("No host is configured.") }
        return host.provider
    }

    func tagged(_ id: String, host index: Int) -> String { "\(index)\(Self.separator)\(id)" }

    /// The host a board's or query's id names.
    public func hostIndex(ofTagged id: String) -> Int? { try? untagged(id).index }

    func untagged(_ id: String) throws -> (index: Int, id: String) {
        guard let cut = id.firstIndex(of: Self.separator), let index = Int(id[..<cut]), hosts.indices.contains(index)
        else { throw ProjectsProviderError("That board or query belongs to no configured host.") }
        return (index, String(id[id.index(after: cut)...]))
    }

    public var vocabulary: ProjectsVocabulary {
        guard hosts.count > 1, var mixed = hosts.first?.provider.vocabulary else {
            return hosts.first?.provider.vocabulary ?? .generic
        }
        mixed.container = "Project"
        mixed.containerPlural = "Projects"
        mixed.itemNoun = "Item"
        mixed.siteName = "the host"
        return mixed
    }

    public var features: ProjectFeatures {
        hosts.reduce(into: ProjectFeatures()) { $0.formUnion($1.provider.features) }
    }

    public var closeReasons: [WorkCloseReason] { hosts.first?.provider.closeReasons ?? [] }

    public func closeReasons(for item: WorkItem) -> [WorkCloseReason] {
        host(for: item.container)?.provider.closeReasons(for: item) ?? []
    }

    public var laneProvider: LaneItemProvider? { hosts.lazy.compactMap(\.provider.laneProvider).first }

    public func laneProvider(for item: WorkItem) -> LaneItemProvider? {
        host(for: item.container)?.provider.laneProvider(for: item)
    }

    public func allowsImage(_ url: URL?) -> Bool { hosts.contains { $0.provider.allowsImage(url) } }

    public func reference(for item: WorkItem) -> String {
        host(for: item.container)?.provider.reference(for: item) ?? item.id
    }

    public func currentPerson() async throws -> String? {
        try await currentPeople().sorted().first
    }

    public func currentPeople() async throws -> Set<String> {
        var people = Set<String>()
        for host in hosts {
            if let found = try? await host.provider.currentPeople() { people.formUnion(found) }
        }
        return people
    }

    public func items(in container: String) async throws -> [WorkItem] {
        try await provider(for: container).items(in: container)
    }

    public func item(container: String, number: Int) async throws -> WorkItem {
        try await provider(for: container).item(container: container, number: number)
    }

    public func links(for item: WorkItem) async throws -> [WorkLink] {
        try await provider(for: item.container).links(for: item)
    }

    public func metadata(for container: String) async throws -> WorkMetadata {
        try await provider(for: container).metadata(for: container)
    }

    public func create(_ draft: WorkItemDraft) async throws -> Int? {
        try await provider(for: draft.container).create(draft)
    }

    public func apply(_ change: WorkItemChange, to item: WorkItem) async throws {
        try await provider(for: item.container).apply(change, to: item)
    }

    public func comment(_ body: String, on item: WorkItem) async throws {
        try await provider(for: item.container).comment(body, on: item)
    }

    public func comment(_ body: String, mentions: [WorkPerson], on item: WorkItem) async throws {
        try await provider(for: item.container).comment(body, mentions: mentions, on: item)
    }

    public func boards() async throws -> [WorkBoardSummary] {
        var found: [WorkBoardSummary] = []
        for (index, host) in hosts.enumerated() where host.provider.features.contains(.boards) {
            let boards = try await host.provider.boards()
            found += boards.map { board in
                var board = board
                board.id = tagged(board.id, host: index)
                if hosts.count > 1 { board.title = "\(host.name): \(board.title)" }
                return board
            }
        }
        return found
    }

    public func board(id: String) async throws -> WorkBoard {
        let (index, inner) = try untagged(id)
        var board = try await hosts[index].provider.board(id: inner)
        board.id = id
        return board
    }

    public func move(_ card: WorkBoardCard, on board: WorkBoard, to column: WorkBoardColumn) async throws {
        let (index, inner) = try untagged(board.id)
        var original = board
        original.id = inner
        try await hosts[index].provider.move(card, on: original, to: column)
    }

    public func savedQueries() async throws -> [WorkQuerySummary] {
        var found: [WorkQuerySummary] = []
        var failures: [Error] = []
        for (index, host) in hosts.enumerated() where host.provider.features.contains(.queries) {
            do {
                found += try await host.provider.savedQueries().map { query in
                    var query = query
                    query.id = tagged(query.id, host: index)
                    return query
                }
            } catch {
                failures.append(error)
            }
        }
        if found.isEmpty, let first = failures.first { throw first }
        return found
    }

    public func run(_ query: WorkQuerySummary) async throws -> [WorkItem] {
        let (index, inner) = try untagged(query.id)
        var original = query
        original.id = inner
        return try await hosts[index].provider.run(original)
    }

    public func results(of query: WorkQuerySummary) async throws -> WorkQueryResult {
        let (index, inner) = try untagged(query.id)
        var original = query
        original.id = inner
        return try await hosts[index].provider.results(of: original)
    }

    public func itemReference(for url: URL) -> WorkItemReference? {
        hosts.lazy.compactMap { $0.provider.itemReference(for: url) }.first
    }

    // MARK: Optional capabilities

    private func host(of item: WorkItem) throws -> any ProjectsProvider { try provider(for: item.container) }

    public func assignedItems() async throws -> [WorkItem] {
        var found: [WorkItem] = []
        for host in hosts where host.provider.features.contains(.assignedItems) {
            found += (try? await host.provider.assignedItems()) ?? []
        }
        return found
    }

    public func items(in container: String, options: WorkListOptions) async throws -> WorkListResult {
        try await provider(for: container).items(in: container, options: options)
    }

    public func allItems(options: WorkListOptions) async throws -> WorkListResult {
        var found: [WorkItem] = []
        var truncated = false
        for host in hosts where host.provider.features.contains(.orgWideList) {
            let result = try await host.provider.allItems(options: options)
            found += result.items
            truncated = truncated || result.truncated
        }
        return WorkListResult(items: found, truncated: truncated)
    }

    public func fieldSchema(for item: WorkItem) async throws -> [WorkFieldDescriptor] {
        try await host(of: item).fieldSchema(for: item)
    }

    public func relations(for item: WorkItem) async throws -> [WorkRelation] {
        try await host(of: item).relations(for: item)
    }

    public func attachments(for item: WorkItem) async throws -> [WorkAttachment] {
        try await host(of: item).attachments(for: item)
    }

    public func authorize(_ request: URLRequest) async throws -> URLRequest {
        var signed = request
        for host in hosts { signed = try await host.provider.authorize(signed) }
        return signed
    }

    public func linkCandidates(for item: WorkItem, matching query: String) async throws -> [WorkLink] {
        try await host(of: item).linkCandidates(for: item, matching: query)
    }

    public func addLink(_ link: WorkLink, to item: WorkItem) async throws {
        try await host(of: item).addLink(link, to: item)
    }

    public func delete(_ item: WorkItem) async throws { try await host(of: item).delete(item) }

    public func editComment(_ comment: WorkComment, body: String, on item: WorkItem) async throws {
        try await host(of: item).editComment(comment, body: body, on: item)
    }

    public func deleteComment(_ comment: WorkComment, on item: WorkItem) async throws {
        try await host(of: item).deleteComment(comment, on: item)
    }

    public func react(_ reaction: String, to comment: WorkComment, on item: WorkItem) async throws {
        try await host(of: item).react(reaction, to: comment, on: item)
    }

    public func mention(_ person: WorkPerson) -> String { hosts.first?.provider.mention(person) ?? "@" + person.id }

    /// The mention for a person on one item's host.
    public func mention(_ person: WorkPerson, on item: WorkItem) -> String {
        host(for: item.container)?.provider.mention(person) ?? "@" + person.id
    }

    public func createBranch(_ request: WorkBranchRequest, for item: WorkItem) async throws {
        try await host(of: item).createBranch(request, for: item)
    }

    public func createBoard(title: String, owner: String?) async throws -> WorkBoardSummary {
        guard let host = hosts.first(where: { $0.provider.features.contains(.createBoards) }) else {
            throw ProjectsProviderError("No host can create boards.")
        }
        return try await host.provider.createBoard(title: title, owner: owner)
    }
}

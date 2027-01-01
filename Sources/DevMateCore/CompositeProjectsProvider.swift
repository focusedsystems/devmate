import Foundation
import Synchronization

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
/// together the way the Development lists do. A call about an item goes to
/// the host that returned it; a call about a container goes to the host that
/// lists it, or else the one whose items carry it; boards and queries carry
/// their host in their id. Nothing is ever sent to a host by default: a
/// container no host claims is refused rather than guessed, so an item from
/// one host never reaches another's reader.
public struct CompositeProjectsProvider: ProjectsProvider {
    public let hosts: [ProjectsHostSource]
    private let ledger = HostLedger()
    private static let separator: Character = "\u{1F}"

    public init(hosts: [ProjectsHostSource]) {
        self.hosts = hosts
    }

    /// The host that owns `container`: the one host that lists it, else the
    /// one host whose items were seen in it, else nil. With a single host,
    /// always that host.
    public func hostIndex(for container: String) -> Int? {
        guard hosts.count > 1 else { return hosts.isEmpty ? nil : 0 }
        let wanted = container.lowercased()
        let listed = hosts.indices.filter { hosts[$0].containers.contains { $0.lowercased() == wanted } }
        if listed.count == 1 { return listed[0] }
        let seen = ledger.hosts(ofContainer: wanted)
        if seen.count == 1 { return seen.first }
        if let first = listed.first { return first }
        return seen.min()
    }

    /// The host an item came from: the host that returned it, else the host
    /// whose address it carries, else the owner of its container.
    public func hostIndex(for item: WorkItem) -> Int? {
        guard hosts.count > 1 else { return hosts.isEmpty ? nil : 0 }
        if let seen = ledger.host(ofItem: item.id) { return seen }
        if let url = URL(string: item.url), !item.url.isEmpty,
           let index = hosts.indices.first(where: { hosts[$0].provider.itemReference(for: url) != nil }) {
            return index
        }
        return hostIndex(for: item.container)
    }

    private func hostIndex(container: String, number: Int) -> Int? {
        if hosts.count > 1, let seen = ledger.host(ofItem: "\(container)#\(number)") { return seen }
        return hostIndex(for: container)
    }

    public func host(for container: String) -> ProjectsHostSource? {
        hostIndex(for: container).map { hosts[$0] }
    }

    public func host(for item: WorkItem) -> ProjectsHostSource? {
        hostIndex(for: item).map { hosts[$0] }
    }

    private func provider(for container: String) throws -> any ProjectsProvider {
        guard let index = hostIndex(for: container) else { throw Self.unowned(container) }
        return hosts[index].provider
    }

    private func host(of item: WorkItem) throws -> any ProjectsProvider {
        guard let index = hostIndex(for: item) else { throw Self.unowned(item.container) }
        return hosts[index].provider
    }

    private static func unowned(_ container: String) -> ProjectsProviderError {
        ProjectsProviderError("No configured host owns \(container).")
    }

    /// Notes which host returned these rows, so later calls about them go
    /// back to it.
    private func remember(_ items: [WorkItem], host index: Int) -> [WorkItem] {
        if hosts.count > 1 { ledger.record(items, host: index) }
        return items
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
        host(for: item)?.provider.closeReasons(for: item) ?? []
    }

    public var laneProvider: LaneItemProvider? { hosts.lazy.compactMap(\.provider.laneProvider).first }

    public func laneProvider(for item: WorkItem) -> LaneItemProvider? {
        host(for: item)?.provider.laneProvider(for: item)
    }

    public func allowsImage(_ url: URL?) -> Bool { hosts.contains { $0.provider.allowsImage(url) } }

    public func reference(for item: WorkItem) -> String {
        host(for: item)?.provider.reference(for: item) ?? item.id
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
        guard let index = hostIndex(for: container) else { throw Self.unowned(container) }
        return remember(try await hosts[index].provider.items(in: container), host: index)
    }

    public func item(container: String, number: Int) async throws -> WorkItem {
        guard let index = hostIndex(container: container, number: number) else { throw Self.unowned(container) }
        let found = try await hosts[index].provider.item(container: container, number: number)
        return remember([found], host: index)[0]
    }

    public func items(numbered numbers: [Int], in container: String) async throws -> [WorkItem] {
        guard let first = numbers.first, let index = hostIndex(container: container, number: first) else { return [] }
        return remember(try await hosts[index].provider.items(numbered: numbers, in: container), host: index)
    }

    public func fullItem(_ item: WorkItem) async throws -> WorkItem {
        guard let index = hostIndex(for: item) else { throw Self.unowned(item.container) }
        let found = try await hosts[index].provider.fullItem(item)
        return remember([found], host: index)[0]
    }

    public func links(for item: WorkItem) async throws -> [WorkLink] {
        try await host(of: item).links(for: item)
    }

    public func metadata(for container: String) async throws -> WorkMetadata {
        try await provider(for: container).metadata(for: container)
    }

    public func create(_ draft: WorkItemDraft) async throws -> Int? {
        try await provider(for: draft.container).create(draft)
    }

    public func apply(_ change: WorkItemChange, to item: WorkItem) async throws {
        try await host(of: item).apply(change, to: item)
    }

    public func comment(_ body: String, on item: WorkItem) async throws {
        try await host(of: item).comment(body, on: item)
    }

    public func comment(_ body: String, mentions: [WorkPerson], on item: WorkItem) async throws {
        try await host(of: item).comment(body, mentions: mentions, on: item)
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
        _ = remember(board.cards.compactMap(\.item), host: index)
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
        return remember(try await hosts[index].provider.run(original), host: index)
    }

    public func results(of query: WorkQuerySummary) async throws -> WorkQueryResult {
        let (index, inner) = try untagged(query.id)
        var original = query
        original.id = inner
        let result = try await hosts[index].provider.results(of: original)
        _ = remember(result.rows.map(\.item), host: index)
        return result
    }

    public func itemReference(for url: URL) -> WorkItemReference? {
        for (index, host) in hosts.enumerated() {
            guard let reference = host.provider.itemReference(for: url) else { continue }
            if hosts.count > 1 { ledger.record(itemID: "\(reference.container)#\(reference.number)", host: index) }
            return reference
        }
        return nil
    }

    // MARK: Optional capabilities

    public func assignedItems() async throws -> [WorkItem] {
        var found: [WorkItem] = []
        for (index, host) in hosts.enumerated() where host.provider.features.contains(.assignedItems) {
            found += remember((try? await host.provider.assignedItems()) ?? [], host: index)
        }
        return found
    }

    public func items(in container: String, options: WorkListOptions) async throws -> WorkListResult {
        guard let index = hostIndex(for: container) else { throw Self.unowned(container) }
        var result = try await hosts[index].provider.items(in: container, options: options)
        result.items = remember(result.items, host: index)
        return result
    }

    public func allItems(options: WorkListOptions) async throws -> WorkListResult {
        var found: [WorkItem] = []
        var truncated = false
        for (index, host) in hosts.enumerated() where host.provider.features.contains(.orgWideList) {
            let result = try await host.provider.allItems(options: options)
            found += remember(result.items, host: index)
            truncated = truncated || result.truncated
        }
        return WorkListResult(items: found, truncated: truncated)
    }

    /// One host's pages for a container; for the wider lists every host's,
    /// read together. When one fails the others are still read, and the
    /// failure is thrown at the end.
    public func pages(of scope: WorkListScope, options: WorkListOptions) -> WorkListPages {
        let composite = self
        let feature: ProjectFeatures
        switch scope {
        case .container(let container):
            return .pages { continuation in
                guard let index = composite.hostIndex(for: container) else { throw Self.unowned(container) }
                for try await var page in composite.hosts[index].provider.pages(of: scope, options: options) {
                    page.items = composite.remember(page.items, host: index)
                    continuation.yield(page)
                }
            }
        case .everything: feature = .orgWideList
        case .assigned: feature = .assignedItems
        }
        let chosen = hosts.indices.filter { hosts[$0].provider.features.contains(feature) }
        let totals = PageTotals(chosen)
        return .pages { continuation in
            let failure = await withTaskGroup(of: Error?.self) { group in
                for index in chosen {
                    group.addTask {
                        await composite.forward(index, scope: scope, options: options, totals: totals, to: continuation)
                    }
                }
                var first: Error?
                for await error in group { first = first ?? error }
                return first
            }
            if let failure { throw failure }
        }
    }

    private func forward(_ index: Int, scope: WorkListScope, options: WorkListOptions, totals: PageTotals,
                         to continuation: WorkListPages.Continuation) async -> Error? {
        do {
            for try await var page in hosts[index].provider.pages(of: scope, options: options) {
                page.items = remember(page.items, host: index)
                page.total = totals.set(page.total, for: index)
                continuation.yield(page)
            }
            return nil
        } catch {
            _ = totals.set(0, for: index)
            return error
        }
    }

    /// Adds up each host's total, once every one is known.
    private final class PageTotals: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [Int: Int?]

        init(_ hosts: [Int]) { known = Dictionary(uniqueKeysWithValues: hosts.map { ($0, nil) }) }

        func set(_ total: Int?, for host: Int) -> Int? {
            lock.withLock {
                known[host] = .some(total)
                let values = known.values.compactMap { $0 }
                return values.count == known.count ? values.reduce(0, +) : nil
            }
        }
    }

    public func fieldSchema(for item: WorkItem) async throws -> [WorkFieldDescriptor] {
        try await host(of: item).fieldSchema(for: item)
    }

    public func relations(for item: WorkItem) async throws -> [WorkRelation] {
        try await host(of: item).relations(for: item)
    }

    public func descendants(of item: WorkItem) async throws -> [WorkItem]? {
        guard let index = hostIndex(for: item) else { throw Self.unowned(item.container) }
        return try await hosts[index].provider.descendants(of: item).map { remember($0, host: index) }
    }

    /// Each host's own; one that cannot be read leaves the others showing.
    public func dependencies() async throws -> WorkDependencies {
        var all = WorkDependencies()
        for (index, host) in hosts.enumerated() where host.provider.features.contains(.relations) {
            guard let found = try? await host.provider.dependencies() else { continue }
            all.links += found.links
            all.items += remember(found.items, host: index)
        }
        return all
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
        host(for: item)?.provider.mention(person) ?? "@" + person.id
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

/// Which host each item, and each container, came back from.
final class HostLedger: Sendable {
    private struct State {
        var items: [String: Int] = [:]
        var containers: [String: Set<Int>] = [:]
    }

    private let state = Mutex(State())

    func record(_ items: [WorkItem], host index: Int) {
        guard !items.isEmpty else { return }
        state.withLock { state in
            for item in items {
                state.items[item.id.lowercased()] = index
                state.containers[item.container.lowercased(), default: []].insert(index)
            }
        }
    }

    func record(itemID: String, host index: Int) {
        state.withLock { $0.items[itemID.lowercased()] = index }
    }

    func host(ofItem id: String) -> Int? { state.withLock { $0.items[id.lowercased()] } }

    func hosts(ofContainer container: String) -> Set<Int> {
        state.withLock { $0.containers[container.lowercased()] ?? [] }
    }
}

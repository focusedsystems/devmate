import DevMateCore
import Foundation
import SwiftUI

/// What an app configures about its Projects view.
public struct ProjectsConfiguration: Sendable {
    /// The repositories, projects or areas to read, in menu order.
    public var containers: [String]
    /// Where a new item goes when no filter says otherwise.
    public var defaultContainer: String?
    /// The prefix on every saved setting.
    public var defaultsPrefix: String
    /// Keeps the last list, to show at launch. Nil keeps nothing.
    public var cache: DiskCache?
    /// Nil hides "Open Lane".
    public var lanePolicy: LanePromptPolicy?
    /// The type of the items the widget strip rolls work up to, such as the
    /// provider's top-level type. Nil hides the rollup chart.
    public var rollupType: String?
    /// The board to open when none was chosen: its id or its title.
    public var preferredBoard: String?
    /// How many items a list shows first. The rest follow, however many there
    /// are. Nil leaves it to the provider.
    public var listLimit: Int?
    /// Reads every container in one request, when the provider can.
    public var orgWideList = false
    /// Names the group a saved query sits under in the Queries list. Nil, or
    /// a nil answer, groups by the query's own container.
    public var queryGroupKey: (@Sendable (WorkQuerySummary) -> String?)?
    /// Lines an app adds to a query's agent context, from the query and the
    /// number of rows it returned.
    public var queryAgentContext: (@Sendable (WorkQuerySummary, Int?) -> [(String, String)])?
    /// Loads an image a provider's rich text names, with the app's sign-in.
    public var imageLoader: (@Sendable (URL) async -> Data?)?
    /// The note recorded with a branch's link to its item.
    public var branchLinkComment: (@Sendable (WorkItem, String) -> String?)?
    /// Prefixed to a suggested branch name, such as `users/`.
    public var branchPrefix = ""
    /// Asks before closing an item.
    public var confirmsClose = false
    /// The ways a provider board can be grouped, in menu order. With one, or
    /// only Columns, the Group By choice is hidden.
    public var boardGroupings: [BoardGrouping] = [.columns]

    public init(containers: [String], defaultContainer: String? = nil, defaultsPrefix: String = "projects.",
                cache: DiskCache? = nil, lanePolicy: LanePromptPolicy? = nil, rollupType: String? = nil,
                preferredBoard: String? = nil, listLimit: Int? = nil, orgWideList: Bool = false) {
        self.containers = containers
        self.defaultContainer = defaultContainer
        self.defaultsPrefix = defaultsPrefix
        self.cache = cache
        self.lanePolicy = lanePolicy
        self.rollupType = rollupType
        self.preferredBoard = preferredBoard
        self.listLimit = listLimit
        self.orgWideList = orgWideList
    }
}

/// A card move that failed and was put back, for the banner and Try Again.
public struct BoardMoveFailure: Equatable, Identifiable, Sendable {
    public let id = UUID()
    public var cardID: String
    public var title: String
    public var destination: String
    public var message: String
    let retry: BoardMoveIntent

    public static func == (lhs: BoardMoveFailure, rhs: BoardMoveFailure) -> Bool { lhs.id == rhs.id }
}

enum BoardMoveIntent: Equatable, Sendable {
    case card(boardID: String, cardID: String, columnID: String)
    case grouped(grouping: IssueGrouping, itemID: String, from: String?, to: String?)
    case fields(itemID: String, change: WorkItemChange, destination: String)
}

/// A place a card can go, for the "Move to" menu.
public struct BoardMoveTarget: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var isCurrent: Bool
}

/// The Projects view's state. An app owns one, so switching tabs keeps what
/// was read and what was selected.
@MainActor
public final class ProjectsModel: ObservableObject {
    public enum Mode: String, CaseIterable, Hashable, Sendable {
        /// Items assigned to the signed-in person.
        case mine = "Mine"
        /// Every saved query with its results, grouped by container.
        case queries = "Queries"
        /// Everything loaded, newest change first.
        case recent = "Recent"
        case board = "Board"
        /// How items connect, drawn as a map.
        case map = "Map"
        /// The same as Recent. Kept for apps that set it; the view switch
        /// offers Recent instead.
        case all = "All"
    }

    /// How far back Recent once looked. Recent now shows everything loaded,
    /// newest change first; this stays for apps that read it.
    public static let recentWindow: TimeInterval = 14 * 24 * 3600
    /// Older than this, showing the list reads it again.
    static let freshness: TimeInterval = 5 * 60
    /// How many containers are read at once.
    nonisolated static let readLimit = 6

    public let provider: any ProjectsProvider
    public let configuration: ProjectsConfiguration
    let defaults: UserDefaults

    /// Opens a lane. The only thing it receives is a request the safety layer
    /// built, whose prompt is pasted for the person to read and send.
    public var onOpenLane: ((SafeLaneRequest) -> Void)?
    /// Pastes work items into the app's agent session, never pressing Return.
    /// Nil hides Send to Agent and Copy for Agent.
    public var onSendToAgent: DevAgentSend?
    /// Signs the person in, answering whether it worked. Retry runs it first.
    public var onAuthRequired: (() async -> Bool)?
    /// Takes a link to something that is not a work item, such as a pull
    /// request or a run, and answers whether it opened it.
    public var onOpenForeign: ((URL) -> Bool)?
    /// Shows the app's Projects view, such as by switching to its Projects
    /// tab through the app's own navigation, so Back returns to where the
    /// person was. With it set, a link or reference to an item opens there,
    /// selected in the list; without it, in the lightbox.
    public var onShowProjects: (@MainActor () -> Void)?

    /// True while the app is signing in, so an item opened before it lands
    /// loads once it does.
    @Published public var isAwaitingSignIn = false {
        didSet { if oldValue, !isAwaitingSignIn { refresh() } }
    }
    /// The filter a tile applies to Mine; nil shows every item.
    @Published public var tile: WorkItemTile? {
        didSet {
            if tile != nil, mode != .mine { mode = .mine }
        }
    }
    /// What is assigned to the signed-in person, when the provider lists it.
    @Published public internal(set) var assigned: [WorkItem] = [] { didSet { cachedGraph = nil } }
    @Published public internal(set) var assignedLoaded = false
    /// True when a list read stopped at its limit.
    /// The host would not give the whole list.
    @Published public internal(set) var listTruncated = false
    /// How far the list has been read, while it is.
    @Published public private(set) var listProgress: WorkLoadProgress?
    /// The same for the items assigned to the signed-in person.
    @Published public private(set) var assignedProgress: WorkLoadProgress?
    @Published private(set) var assignedTruncated = false
    @Published private(set) var assignedErrors: [String] = []
    @Published public internal(set) var relations: [WorkRelation] = []
    @Published public internal(set) var attachments: [WorkAttachment] = []
    /// Each item's fields, by item id, as the provider describes them.
    @Published public internal(set) var fieldSchemas: [WorkItem.ID: [WorkFieldDescriptor]] = [:]
    @Published var lightboxRelations: [WorkItem.ID: [WorkRelation]] = [:]
    /// Each lightbox item's attachments, by item id.
    @Published var lightboxAttachments: [WorkItem.ID: [WorkAttachment]] = [:]
    /// Attachments being downloaded, by attachment id.
    @Published public internal(set) var downloadingAttachments: Set<WorkAttachment.ID> = []
    /// The fields being edited in place, by item. Kept while another item is
    /// open, so an edit is not lost by looking elsewhere.
    @Published var fieldEdits: [WorkItem.ID: [WorkEditField: WorkFieldEdit]] = [:]
    /// The item a Create Branch sheet is open for.
    @Published public var branchTarget: WorkItem?
    /// A draft the New sheet opens with, such as an item's copy.
    @Published var alikeDraft: AlikeDraft?
    /// The item a delete is waiting on a confirmation for.
    @Published public var deleteTarget: WorkItem?
    /// A close waiting for a confirmation, when the configuration asks for one.
    @Published var pendingClose: PendingClose?

    @Published public internal(set) var items: [WorkItem] = [] { didSet { cachedGraph = nil } }
    @Published public private(set) var isLoading = false
    @Published public private(set) var loadedAt: Date?
    @Published public private(set) var loadErrors: [String] = []
    @Published public internal(set) var currentPerson: String?
    /// Every id the signed-in person goes by, one per host, for Mine.
    @Published public internal(set) var currentPeople: Set<String> = []
    /// The one host to show, by name, or nil for every host.
    @Published public var hostFilter: String? {
        didSet { defaults.set(hostFilter, forKey: key("host")) }
    }

    @Published public var query: IssueQuery {
        didSet {
            var stored = query
            stored.search = ""
            if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: key("query")) }
            // The read asks for closed items only when the view shows them.
            if (oldValue.state == .open) != (query.state == .open), readsClosedOnDemand { load(force: true) }
        }
    }
    @Published public var mode: Mode {
        didSet {
            defaults.set(mode.rawValue, forKey: key("mode"))
            if mode != .mine, tile != nil { tile = nil }
            if mode != .board, mode != .map { lastListMode = mode }
            if mode == .queries { loadQueriesIfStale() }
            // The map opens on the branch the selected item is on.
            if mode == .map, oldValue != .map, let id = selectedItemID, id != mapFocus { focusMap(on: id) }
        }
    }
    @Published public var grouping: IssueGrouping {
        didSet { defaults.set(grouping.rawValue, forKey: key("grouping")) }
    }
    /// A provider board's id, or nil to group the items.
    @Published public var boardID: String? {
        didSet {
            defaults.set(boardID, forKey: key("board"))
            if let boardID, boardID != oldValue { loadBoard(boardID) }
        }
    }
    /// The detail's share of the width once the person drags the divider;
    /// zero until then, when the list opens at a quarter of the width.
    @Published public var detailFraction: Double {
        didSet { defaults.set(detailFraction, forKey: key("detailShare")) }
    }
    /// The same for the map, which needs more of the width than a list.
    @Published public var mapDetailFraction: Double {
        didSet { defaults.set(mapDetailFraction, forKey: key("map.detailShare")) }
    }
    @Published var sort: WorkItemSort {
        didSet { defaults.set(sort.stored, forKey: key("sort")) }
    }
    @Published var columnCustomization: TableColumnCustomization<WorkItem> {
        didSet {
            if let data = try? JSONEncoder().encode(columnCustomization) { defaults.set(data, forKey: key("columns")) }
        }
    }

    @Published public var selectedItemID: WorkItem.ID? {
        didSet {
            defaults.set(selectedItemID, forKey: key("selectedIssue"))
            if selectedItemID != oldValue { loadDetail() }
        }
    }
    @Published public internal(set) var detail: WorkItem?
    @Published public private(set) var links: [WorkLink] = []
    @Published public private(set) var isLoadingDetail = false
    @Published public private(set) var detailError: String?
    @Published public internal(set) var metadata: [String: WorkMetadata] = [:]

    @Published public private(set) var boards: [WorkBoardSummary] = []
    @Published private var loadedBoards: [String: WorkBoard] = [:] { didSet { cachedGraph = nil } }
    var loadedBoardsForSheets: [String: WorkBoard] { loadedBoards }
    @Published public private(set) var boardError: String?
    /// Card moves waiting on the provider, by card id.
    @Published private var pendingCards: [String: PendingCardMove] = [:]
    /// Item changes waiting on the provider, by item id.
    @Published var pendingItems: [String: WorkItem] = [:] { didSet { cachedGraph = nil } }
    @Published public var moveFailure: BoardMoveFailure?
    /// The grouping chosen for each board, by board id.
    @Published var boardGroupChoices: [String: String] = [:]

    @Published public internal(set) var queries: [WorkQuerySummary] = [] { didSet { cachedGraph = nil } }
    /// The query last chosen. Every query runs; this one's results are
    /// `queryResults`.
    @Published public var selectedQueryID: String? {
        didSet { defaults.set(selectedQueryID, forKey: key("query.selected")) }
    }
    /// Each query's results, by query id, as they arrive.
    @Published public internal(set) var queryRuns: [String: WorkQueryResult] = [:] { didSet { cachedGraph = nil } }
    /// Why a query could not run, by query id.
    @Published public internal(set) var queryErrors: [String: String] = [:]
    /// Why the list of queries could not be read.
    @Published public internal(set) var queriesLoadError: String?
    @Published public internal(set) var isLoadingQueries = false
    @Published public internal(set) var queriesLoadedAt: Date?
    @Published public internal(set) var isRunningQuery = false
    /// The queries shown open.
    @Published public var expandedQueryIDs: Set<String> {
        didSet { defaults.set(expandedQueryIDs.sorted(), forKey: key("queries.expanded")) }
    }
    /// How the queries and their groups are ordered.
    @Published public var queryOrder: WorkQueryOrder {
        didSet { defaults.set(queryOrder.rawValue, forKey: key("queries.order")) }
    }
    @Published public var queryOrderAscending: Bool {
        didSet { defaults.set(queryOrderAscending, forKey: key("queries.orderAscending")) }
    }
    /// The sort on the rows inside each query, or nil for the query's order.
    @Published public var queryRowSort: WorkQueryRowSort? {
        didSet {
            if let data = try? JSONEncoder().encode(queryRowSort) { defaults.set(data, forKey: key("queries.rowSort")) }
        }
    }
    /// The queries grid's column widths, by column.
    @Published var queryColumnWidths: [WorkQueryColumn: Double] {
        didSet {
            let stored = Dictionary(uniqueKeysWithValues: queryColumnWidths.map { ($0.key.rawValue, $0.value) })
            defaults.set(stored, forKey: key("queries.widths"))
        }
    }

    /// The items the detail beside the list has shown by way of links and
    /// parents, for its Back and Forward.
    @Published public internal(set) var selectionTrail: LightboxHistory<WorkItem.ID>?
    /// An item being read so it can be selected, because no loaded list held it.
    @Published public internal(set) var revealing: WorkItem.ID?
    @Published public internal(set) var revealError: String?

    /// What the lightbox shows and how it got there; nil while it is closed.
    @Published public internal(set) var lightbox: LightboxHistory<WorkItem.ID>?
    /// Items the lightbox has read in full, by id.
    @Published var lightboxItems: [WorkItem.ID: WorkItem] = [:]
    @Published var lightboxLinks: [WorkItem.ID: [WorkLink]] = [:]
    @Published var lightboxErrors: [WorkItem.ID: String] = [:]
    @Published var lightboxLoading: Set<WorkItem.ID> = []

    /// What the provider has said about how items connect.
    @Published var graphFacts = WorkGraphFacts() { didSet { cachedGraph = nil } }
    /// `graph`, until something it is built from changes.
    var cachedGraph: WorkGraph? { didSet { if cachedGraph == nil { cachedRollups = nil; cachedProjects = nil; cachedOpenBelow = nil } } }
    var cachedRollups: [WorkItem.ID: String]?
    var cachedProjects: WorkProjects?
    var cachedOpenBelow: [WorkItem.ID: Int]?
    /// The list style chosen in each view, by mode.
    @Published var listStyles: [String: String] {
        didSet { defaults.set(listStyles, forKey: key("listStyles")) }
    }
    /// What the person opened or closed in each view's hierarchy.
    @Published var outlineExpansion: [String: [WorkItem.ID: Bool]] {
        didSet { defaults.set(outlineExpansion, forKey: key("outline.expanded")) }
    }
    /// The same while a search or a tile narrows the list, which opens every
    /// level; not saved.
    @Published var narrowedExpansion = NarrowedExpansion()
    /// Parents already asked for, so one that cannot be read is asked once.
    var askedParents: Set<WorkItem.ID> = []
    var readingParents = false
    /// The item the map is about; nil shows every top item.
    @Published var mapFocus: WorkItem.ID? {
        didSet { defaults.set(mapFocus, forKey: key("map.focus")) }
    }
    /// What the person opened or closed on the map.
    @Published var mapExpansion: [WorkItem.ID: Bool] = [:]
    @Published var mapShowsLinks: Bool {
        didSet { defaults.set(mapShowsLinks, forKey: key("map.links")) }
    }
    @Published var mapLoading: Set<WorkItem.ID> = []
    @Published var mapError: String?
    /// The item whose map is open over the view.
    @Published var mapLightbox: WorkItem.ID?
    var loadingDependencies = false
    var dependenciesLoadedAt: Date?

    /// An item the search names by number that no loaded list holds, read
    /// from the provider.
    @Published public internal(set) var directHit: WorkItem?

    @Published public var actionError: String?
    @Published public internal(set) var isWorking = false
    @Published public var showingNewItem = false
    @Published private var commentDrafts: [String: String] = [:]
    /// People the Mention menu put in each draft, which is never saved.
    var commentMentions: [String: [WorkPerson]] = [:]

    private struct PendingCardMove { var boardID: String; var columnID: String }

    private var lastListMode: Mode = .recent
    private var detailTask: Task<Void, Never>?
    private var boardGenerations: [String: Int] = [:]
    private var loadGeneration = 0
    var queryGeneration = 0
    /// Items changed while a list read was out, whose answer would be older.
    private var changedDuringLoad: Set<String> = []
    private var changedDuringAssigned: Set<String> = []
    private var loadTask: Task<Void, Never>?
    private var loadingOptions: WorkListOptions?
    private var assignedTask: Task<Void, Never>?
    private var assignedGeneration = 0
    private var isLoadingAssigned = false
    /// The least time between two updates of a list still being read.
    static let publishInterval: TimeInterval = 0.4

    public init(provider: any ProjectsProvider, configuration: ProjectsConfiguration,
                defaults: UserDefaults = .standard) {
        self.provider = provider
        self.configuration = configuration
        self.defaults = defaults
        let prefix = configuration.defaultsPrefix
        query = defaults.data(forKey: prefix + "query").flatMap { try? JSONDecoder().decode(IssueQuery.self, from: $0) }
            ?? IssueQuery()
        // An app that saved List or Board before the views existed.
        let legacyLayout = defaults.string(forKey: prefix + "layout")
        let savedMode = Mode(rawValue: defaults.string(forKey: prefix + "mode") ?? "")
        var initialMode = savedMode ?? (legacyLayout == "Board" ? .board : .recent)
        if initialMode == .all || (initialMode == .queries && !provider.features.contains(.queries))
            || (initialMode == .map && !provider.features.contains(.relations)) {
            initialMode = .recent
        }
        mode = initialMode
        listStyles = defaults.dictionary(forKey: prefix + "listStyles") as? [String: String] ?? [:]
        outlineExpansion = defaults.dictionary(forKey: prefix + "outline.expanded") as? [String: [WorkItem.ID: Bool]] ?? [:]
        mapFocus = defaults.string(forKey: prefix + "map.focus")
        mapShowsLinks = defaults.object(forKey: prefix + "map.links") as? Bool ?? true
        grouping = IssueGrouping(rawValue: defaults.string(forKey: prefix + "grouping") ?? "") ?? .plan
        boardID = defaults.string(forKey: prefix + "board")
            ?? (defaults.object(forKey: prefix + "boardProject") as? Int).map(String.init)
        mapDetailFraction = defaults.object(forKey: prefix + "map.detailShare") as? Double ?? 0.45
        detailFraction = defaults.object(forKey: prefix + "detailShare") as? Double ?? 0
        sort = WorkItemSort(stored: defaults.string(forKey: prefix + "sort"))
        columnCustomization = defaults.data(forKey: prefix + "columns")
            .flatMap { try? JSONDecoder().decode(TableColumnCustomization<WorkItem>.self, from: $0) } ?? .init()
        selectedQueryID = defaults.string(forKey: prefix + "query.selected")
        expandedQueryIDs = Set(defaults.stringArray(forKey: prefix + "queries.expanded") ?? [])
        let order = WorkQueryOrder(rawValue: defaults.string(forKey: prefix + "queries.order") ?? "") ?? .default
        queryOrder = order
        queryOrderAscending = defaults.object(forKey: prefix + "queries.orderAscending") as? Bool ?? order.defaultAscending
        queryRowSort = defaults.data(forKey: prefix + "queries.rowSort")
            .flatMap { try? JSONDecoder().decode(WorkQueryRowSort?.self, from: $0) } ?? nil
        let widths = defaults.dictionary(forKey: prefix + "queries.widths") as? [String: Double] ?? [:]
        queryColumnWidths = Dictionary(uniqueKeysWithValues: widths.compactMap { name, width in
            WorkQueryColumn(rawValue: name).map { ($0, width) }
        })
        if let data = defaults.data(forKey: prefix + "commentDrafts"),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            commentDrafts = saved
        }
        if let cached = configuration.cache?.load([WorkItem].self, key: Self.cacheKey) { items = cached.value }
        selectedItemID = defaults.string(forKey: prefix + "selectedIssue")
        // A single draft from before drafts were kept per item belongs to the
        // item that was open, which is the one it would have been sent to.
        if let old = defaults.string(forKey: prefix + "commentDraft") {
            if !old.isEmpty, let id = selectedItemID, commentDrafts[id] == nil { setCommentDraft(old, for: id) }
            defaults.removeObject(forKey: prefix + "commentDraft")
        }
        hostFilter = defaults.string(forKey: prefix + "host")
        if mode != .board, mode != .map { lastListMode = mode }
    }

    nonisolated static let cacheKey = "projects.items"

    func key(_ name: String) -> String { configuration.defaultsPrefix + name }

    // MARK: What shows

    public var vocabulary: ProjectsVocabulary { provider.vocabulary }
    public var features: ProjectFeatures { provider.features }

    /// The view switch: Mine, Queries when the provider has them, Recent,
    /// Board, and Map when it knows how items connect.
    public var availableModes: [Mode] {
        [.mine, .queries, .recent, .board, .map].filter {
            ($0 != .queries || features.contains(.queries)) && ($0 != .map || offersMap)
        }
    }

    /// Every item, with changes still on their way shown as if landed.
    var displayedItems: [WorkItem] {
        guard !pendingItems.isEmpty else { return items }
        return items.map { pendingItems[$0.id] ?? $0 }
    }

    /// The items the open view and the filters leave.
    public var visible: [WorkItem] { visible(now: Date()) }

    func visible(now: Date) -> [WorkItem] {
        let base: [WorkItem]
        switch mode {
        case .mine:
            base = mineItems
        case .queries:
            base = queryItems
        case .recent, .all, .board, .map:
            base = displayedItems
        }
        var rows = activeQuery.apply(base.filter(inHostFilter))
        if mode == .mine, let tile { rows = rows.filter { tile.matches($0, now: now) } }
        return rows
    }

    /// Every item assigned to the signed-in person: the provider's own list
    /// when it has one, with any loaded item of theirs it left out.
    var mineItems: [WorkItem] {
        let known = displayedItems.filter(isMine)
        guard assignedLoaded else { return currentPeople.isEmpty ? [] : known }
        var seen = Set(known.map(\.id))
        let extra = assigned.map { pendingItems[$0.id] ?? $0 }.filter { seen.insert($0.id).inserted }
        return known + extra
    }

    /// Whether showing closed items needs a new read.
    var readsClosedOnDemand: Bool { configuration.listLimit != nil || usesOrgWideList }

    var usesOrgWideList: Bool { configuration.orgWideList && features.contains(.orgWideList) }

    public var selectedItem: WorkItem? {
        guard let id = selectedItemID else { return nil }
        return pendingItems[id] ?? items.first { $0.id == id } ?? assigned.first { $0.id == id } ?? queryItem(id)
    }

    /// The selected item with its body and comments when they have been read.
    public var selectedFullItem: WorkItem? {
        guard let summary = selectedItem else { return nil }
        guard var full = detail, full.id == summary.id else { return summary }
        if pendingItems[summary.id] != nil {
            full.tags = summary.tags
            full.people = summary.people
            full.plan = summary.plan
            full.isOpen = summary.isOpen
            full.stateName = summary.stateName
            full.resolution = summary.resolution
        }
        return full
    }

    public var knownTags: [String] {
        Set(items.flatMap { $0.tags.map(\.name) }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public var knownPeople: [String] { Set(items.flatMap { $0.people.map(\.id) }).sorted() }

    public var knownPlans: [String] {
        Set(items.compactMap { $0.plan?.title }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public var newItemContainer: String {
        activeQuery.container ?? projects.divided ?? selectedItem?.container ?? configuration.defaultContainer
            ?? configuration.containers.first ?? ""
    }

    /// The open board with moves still on their way shown as if landed.
    var displayedBoard: WorkBoard? {
        guard let boardID, var board = loadedBoards[boardID] else { return nil }
        for (cardID, move) in pendingCards where move.boardID == boardID {
            board = board.moving(cardID, to: move.columnID)
        }
        return board
    }

    /// The work items the open board's cards carry, for lookups.
    var loadedBoardItems: [WorkItem] { loadedBoards.values.flatMap { $0.cards.compactMap(\.item) } }

    func isPending(cardID: String) -> Bool { pendingCards[cardID] != nil || pendingItems[cardID] != nil }

    public func commentDraft(for id: WorkItem.ID) -> String { commentDrafts[id] ?? "" }

    public func setCommentDraft(_ text: String, for id: WorkItem.ID) {
        if text.isEmpty { commentDrafts[id] = nil } else { commentDrafts[id] = text }
        if let data = try? JSONEncoder().encode(commentDrafts) { defaults.set(data, forKey: key("commentDrafts")) }
    }

    public func clearFilters() { query = IssueQuery(state: query.state) }

    /// Between the board and the list view last open.
    public func toggleBoard() { mode = mode == .board ? lastListMode : .board }

    // MARK: Loading

    public func refresh() {
        dependenciesLoadedAt = nil
        askedParents = []
        load(force: true)
        loadDetail()
        if mode == .queries { loadQueries() }
    }

    /// A quiet read for a cadence or the window becoming key: nothing when the
    /// list was read within `age` seconds, and no change on screen unless the
    /// data changed.
    public func refreshIfOlder(than age: TimeInterval) {
        guard loadedAt.map({ Date().timeIntervalSince($0) > age }) ?? true else { return }
        load(force: true)
        if detail != nil { loadDetail() }
        if mode == .queries { loadQueriesIfStale() }
    }

    /// Reads the list page by page: the first shows at once and the rest join
    /// it. A read that no longer asks for what the view needs is stopped.
    public func load(force: Bool = false) {
        let isStale = loadedAt.map { Date().timeIntervalSince($0) > Self.freshness } ?? true
        let options = WorkListOptions(limit: configuration.listLimit, includeClosed: query.state != .open)
        guard isLoading ? (force && loadingOptions != options) : (force || isStale) else { return }
        loadTask?.cancel()
        isLoading = true
        loadingOptions = options
        listProgress = nil
        loadGeneration += 1
        changedDuringLoad = []
        let generation = loadGeneration
        let provider = provider
        let containers = configuration.containers
        let scopes = usesOrgWideList ? [WorkListScope.everything] : containers.map(WorkListScope.container)
        loadTask = Task {
            var read = WorkListReading(scopes)
            var publishedAt: Date?
            for await event in WorkListReading.events(scopes, options: options, provider: provider, atOnce: Self.readLimit) {
                guard generation == loadGeneration else { return }
                read.take(event)
                // Each publish draws the lists again, so pages that arrive
                // together are shown together.
                guard publishedAt.map({ Date().timeIntervalSince($0) > Self.publishInterval }) ?? !read.isEmpty else { continue }
                publishedAt = Date()
                listProgress = read.progress
                let shown = read.joined(to: items, keeping: changedDuringLoad)
                if items != shown { items = shown }
            }
            guard generation == loadGeneration, !Task.isCancelled else { return }
            let merged = read.finished(replacing: items, keeping: changedDuringLoad)
            if items != merged { items = merged }
            loadedAt = Date()
            let errors = read.errors
            if loadErrors != errors { loadErrors = errors }
            if listTruncated != read.truncated { listTruncated = read.truncated }
            listProgress = nil
            isLoading = false
            changedDuringLoad = []
            if let cache = configuration.cache {
                Task.detached(priority: .utility) { cache.save(merged, key: Self.cacheKey) }
            }
            if detail == nil { loadDetail() }
            refreshConnections()
            readMissingParents()
        }
        loadPerson()
        loadBoards()
        readAssigned()
    }

    /// Reads what is assigned to the signed-in person, for providers that
    /// can list it across containers.
    public func loadAssigned() {
        guard !isLoadingAssigned else { return }
        readAssigned()
    }

    private func readAssigned() {
        guard features.contains(.assignedItems) else { return }
        assignedTask?.cancel()
        isLoadingAssigned = true
        assignedGeneration += 1
        changedDuringAssigned = []
        let generation = assignedGeneration
        let provider = provider
        let options = WorkListOptions()
        assignedTask = Task {
            var read = WorkListReading([.assigned])
            var publishedAt: Date?
            for await event in WorkListReading.events([.assigned], options: options, provider: provider, atOnce: 1) {
                guard generation == assignedGeneration else { return }
                read.take(event)
                guard publishedAt.map({ Date().timeIntervalSince($0) > Self.publishInterval }) ?? !read.isEmpty else { continue }
                publishedAt = Date()
                assignedProgress = read.progress
                let shown = read.joined(to: assigned, keeping: changedDuringAssigned)
                if assigned != shown { assigned = shown }
                assignedLoaded = true
            }
            guard generation == assignedGeneration, !Task.isCancelled else { return }
            let errors = read.errors
            if assignedErrors != errors { assignedErrors = errors }
            if errors.isEmpty {
                let merged = read.finished(replacing: assigned, keeping: changedDuringAssigned)
                if assigned != merged { assigned = merged }
                assignedLoaded = true
            }
            if assignedTruncated != read.truncated { assignedTruncated = read.truncated }
            assignedProgress = nil
            isLoadingAssigned = false
            changedDuringAssigned = []
            readMissingParents()
        }
    }

    /// Notes an item changed here, so a read already out does not put its
    /// older answer back.
    private func markChanged(_ id: WorkItem.ID) {
        if isLoading { changedDuringLoad.insert(id) }
        if isLoadingAssigned { changedDuringAssigned.insert(id) }
    }

    private func loadPerson() {
        guard currentPerson == nil else { return }
        let provider = provider
        Task {
            if let people = try? await provider.currentPeople(), !people.isEmpty {
                currentPeople = people
                currentPerson = people.sorted().first
            }
        }
    }

    public func loadBoards() {
        guard features.contains(.boards) else { return }
        let provider = provider
        Task {
            do {
                let found = try await provider.boards()
                if boards != found { boards = found }
                if boardError != nil { boardError = nil }
                if let id = boardID, !found.contains(where: { $0.id == id }) { boardID = nil }
                // An app's preferred board opens when the person never chose one.
                if boardID == nil, defaults.object(forKey: key("board")) == nil,
                   let preferred = configuration.preferredBoard?.lowercased(),
                   let match = found.first(where: { $0.id.lowercased() == preferred || $0.title.lowercased() == preferred }) {
                    boardID = match.id
                }
                if let id = boardID { loadBoard(id) }
            } catch {
                boardError = error.localizedDescription
            }
        }
    }

    public func loadBoard(_ id: String) {
        guard features.contains(.boards) else { return }
        let generation = (boardGenerations[id] ?? 0) + 1
        boardGenerations[id] = generation
        let provider = provider
        Task {
            do {
                let board = try await provider.board(id: id)
                guard boardGenerations[id] == generation else { return }
                loadedBoards[id] = board
            } catch {
                guard boardGenerations[id] == generation else { return }
                actionError = error.localizedDescription
            }
        }
    }

    public func loadDetail() {
        detailTask?.cancel()
        guard let item = selectedItem else {
            detail = nil
            links = []
            isLoadingDetail = false
            return
        }
        if detail?.id != item.id {
            detail = nil
            links = []
            relations = []
            attachments = []
        }
        isLoadingDetail = true
        detailError = nil
        // Nothing is read until the sign-in lands; `isAwaitingSignIn` going
        // false reads it then.
        guard !isAwaitingSignIn else { return }
        let container = item.container
        let wantsLinks = features.contains(.linkedPullRequests)
        let wantsRelations = features.contains(.relations)
        let wantsAttachments = features.contains(.attachments)
        let wantsSchema = features.contains(.fields)
        let provider = provider
        detailTask = Task {
            // The links, relations and attachments are read alongside the
            // item, but the item shows as soon as it lands: an item with many
            // linked pull requests takes far longer to list them than to read.
            async let found = wantsLinks ? (try? await provider.links(for: item)) ?? [] : []
            async let related = wantsRelations ? try? await provider.relations(for: item) : nil
            async let attached = wantsAttachments ? (try? await provider.attachments(for: item)) ?? [] : []
            do {
                let value = try await provider.fullItem(item)
                guard !Task.isCancelled else { return }
                detail = value
                replaceInList(value)
                isLoadingDetail = false
                let (foundRelations, foundAttachments) = await (related, attached)
                guard !Task.isCancelled else { return }
                relations = foundRelations ?? []
                if let foundRelations { noteRelations(foundRelations, of: value) }
                attachments = foundAttachments
                if wantsSchema, let schema = try? await provider.fieldSchema(for: value) { fieldSchemas[value.id] = schema }
                let foundLinks = await found
                guard !Task.isCancelled else { return }
                links = foundLinks
            } catch {
                guard !Task.isCancelled else { return }
                detailError = error.localizedDescription
                isLoadingDetail = false
            }
        }
        loadMetadata(container)
    }

    public func loadMetadata(_ container: String, force: Bool = false) {
        guard force || metadata[container] == nil else { return }
        metadata[container] = metadata[container] ?? WorkMetadata()
        let provider = provider
        Task {
            if let found = try? await provider.metadata(for: container) { metadata[container] = found }
        }
    }

    private func replaceInList(_ value: WorkItem) {
        guard let index = items.firstIndex(where: { $0.id == value.id }) else { return }
        items[index] = value.summary
        markChanged(value.id)
    }

    // MARK: Changing items

    /// Sends a change, then reads the item again. Returns false when it failed.
    @discardableResult
    public func change(_ item: WorkItem, _ change: WorkItemChange) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            try await provider.apply(change, to: item)
            await reread(item, fallback: nil)
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    private func reread(_ item: WorkItem, fallback: WorkItem?) async {
        if lightbox?.current == item.id { loadLightboxItem(item.id) }
        if selectedItemID == item.id {
            loadDetail()
            if let fallback { store(fallback) }
        } else if let fresh = try? await provider.fullItem(item) {
            store(fresh)
        } else if let fallback {
            store(fallback)
        }
    }

    func store(_ value: WorkItem) {
        guard let index = items.firstIndex(where: { $0.id == value.id }) else { return }
        items[index] = value.summary
        markChanged(value.id)
    }

    public func toggleTag(_ name: String, on item: WorkItem) {
        let has = item.tags.contains { $0.name == name }
        Task { await saveNow(item, WorkItemChange(addTags: has ? [] : [name], removeTags: has ? [name] : [])) }
    }

    public func togglePerson(_ id: String, on item: WorkItem) {
        let has = item.people.contains { $0.id == id }
        Task { await saveNow(item, WorkItemChange(addPeople: has ? [] : [id], removePeople: has ? [id] : [])) }
    }

    public func setPlan(_ id: String?, on item: WorkItem) {
        guard id != item.plan?.id else { return }
        Task { await saveNow(item, WorkItemChange(plan: id.map { .set($0) } ?? .remove), field: .plan) }
    }

    /// Closes the item, after a confirmation when the configuration asks for one.
    public func requestClose(_ item: WorkItem, reason: WorkCloseReason?) {
        if configuration.confirmsClose { pendingClose = PendingClose(item: item, reason: reason) }
        else { close(item, reason: reason) }
    }

    public func close(_ item: WorkItem, reason: WorkCloseReason?) {
        Task { await change(item, WorkItemChange(state: .close(reason))) }
    }

    public func reopen(_ item: WorkItem) {
        Task { await change(item, WorkItemChange(state: .reopen)) }
    }

    /// Adds a comment, and clears that item's draft only once it has posted.
    @discardableResult
    public func postComment(on item: WorkItem) async -> Bool {
        let text = commentDraft(for: item.id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let plain = RichBody.comment(text).plainText
            // Only a mention still in the text counts, and only one the menu inserted.
            let named = (commentMentions[item.id] ?? []).filter {
                let mention = mention($0, on: item)
                return text.contains(mention) || plain.contains(mention)
            }
            try await provider.comment(text, mentions: named, on: item)
            setCommentDraft("", for: item.id)
            commentMentions[item.id] = nil
            await reread(item, fallback: nil)
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    public func create(_ draft: WorkItemDraft) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            guard let number = try await provider.create(draft),
                  let created = try? await provider.item(container: draft.container, number: number) else {
                // It was created, so it must not look like a failure to retry.
                load(force: true)
                return true
            }
            let summary = created.summary
            items.removeAll { $0.id == summary.id }
            items.insert(summary, at: 0)
            markChanged(summary.id)
            if !activeQuery.matches(summary) { query = IssueQuery(state: summary.isOpen ? .open : .all) }
            if mode == .mine, !isMine(summary) { mode = .recent }
            if mode == .queries { mode = .recent }
            selectedItemID = summary.id
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    // MARK: Lanes

    public var canOpenLane: Bool {
        guard onOpenLane != nil else { return false }
        if let composite = provider as? CompositeProjectsProvider {
            return composite.hosts.contains { $0.lanePolicy != nil && $0.provider.laneProvider != nil }
        }
        return provider.laneProvider != nil && configuration.lanePolicy != nil
    }

    /// Whether a lane can open on this item: its host must have a lane
    /// policy as well as a lane provider.
    public func canOpenLane(on item: WorkItem) -> Bool {
        onOpenLane != nil && provider.laneProvider(for: item) != nil && lanePolicy(for: item) != nil
    }

    func lanePolicy(for item: WorkItem) -> LanePromptPolicy? {
        if let composite = provider as? CompositeProjectsProvider { return composite.host(for: item)?.lanePolicy }
        return configuration.lanePolicy
    }

    /// Reads the item in full, has the safety layer build the request, and
    /// hands that to the app. The prompt is pasted and never sent.
    public func openLane(on item: WorkItem) {
        guard let laneProvider = provider.laneProvider(for: item), let policy = lanePolicy(for: item),
              let onOpenLane else { return }
        if let detail, detail.id == item.id, detail.body != nil {
            onOpenLane(LaneSafety.issueRequest(for: detail.untrustedIssue(provider: laneProvider), policy: policy))
            return
        }
        let provider = provider
        Task {
            do {
                let full = try await provider.fullItem(item)
                onOpenLane(LaneSafety.issueRequest(for: full.untrustedIssue(provider: laneProvider), policy: policy))
            } catch {
                actionError = "No lane was opened: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Moving cards

    var dragBoardKey: String {
        if let boardID { return "board:" + boardID + (groupsBoardByField ? ":" + boardGrouping.id : "") }
        return "group:" + grouping.rawValue
    }

    /// Whether the open grouped board's cards can be dragged.
    var canMoveGroupedCards: Bool { boardID == nil && grouping.isMovable(features: features) }

    /// Whether a drag can land in a column. A drag is only ever trusted as far
    /// as naming a card on the open board.
    func canDrop(_ drag: WorkCardDrag, onColumn columnID: String) -> Bool {
        guard drag.boardKey == dragBoardKey, !isPending(cardID: drag.cardID) else { return false }
        if groupsBoardByField { return canDropOnLane(drag, laneID: columnID) }
        if let board = displayedBoard {
            guard let card = board.cards.first(where: { $0.id == drag.cardID }),
                  let column = board.columns.first(where: { $0.id == columnID }) else { return false }
            return column.acceptsDrops && card.columnID != columnID
        }
        guard boardID == nil, canMoveGroupedCards,
              let item = displayedItems.first(where: { $0.id == drag.cardID }) else { return false }
        let columns = groupedColumns()
        guard let column = columns.first(where: { $0.id == columnID }) else { return false }
        return grouping.change(moving: item, from: drag.columnKey, to: column.key, closeReason: provider.closeReasons(for: item).first,
                               plans: metadata[item.container]?.plans ?? []) != nil
    }

    /// Lands a drag. Returns false when it was not a move this board can make.
    @discardableResult
    func drop(_ drag: WorkCardDrag, onColumn columnID: String) -> Bool {
        guard canDrop(drag, onColumn: columnID) else { return false }
        if groupsBoardByField { return dropOnLane(drag, laneID: columnID) }
        if let boardID {
            moveCard(drag.cardID, on: boardID, to: columnID)
            return true
        }
        guard let column = groupedColumns().first(where: { $0.id == columnID }) else {
            return false
        }
        moveItem(drag.cardID, grouping: grouping, from: drag.columnKey, to: column.key)
        return true
    }

    func moveCard(_ cardID: String, on boardID: String, to columnID: String) {
        guard let board = loadedBoards[boardID], pendingCards[cardID] == nil,
              let card = board.cards.first(where: { $0.id == cardID }),
              let column = board.columns.first(where: { $0.id == columnID }),
              column.acceptsDrops, card.columnID != columnID else { return }
        moveFailure = nil
        pendingCards[cardID] = PendingCardMove(boardID: boardID, columnID: columnID)
        let provider = provider
        Task {
            do {
                try await provider.move(card, on: board, to: column)
                loadedBoards[boardID] = loadedBoards[boardID]?.moving(cardID, to: columnID)
                pendingCards[cardID] = nil
                loadBoard(boardID)
            } catch {
                // Removing the overlay puts the card back where it was.
                pendingCards[cardID] = nil
                moveFailure = BoardMoveFailure(cardID: cardID, title: card.title, destination: column.name,
                                               message: error.localizedDescription,
                                               retry: .card(boardID: boardID, cardID: cardID, columnID: columnID))
            }
        }
    }

    func moveItem(_ itemID: String, grouping: IssueGrouping, from: String?, to: String?) {
        guard pendingItems[itemID] == nil, let item = items.first(where: { $0.id == itemID }) else { return }
        let known = metadata[item.container] ?? WorkMetadata()
        guard let change = grouping.change(moving: item, from: from, to: to, closeReason: provider.closeReasons(for: item).first,
                                           plans: known.plans) else { return }
        moveFailure = nil
        let optimistic = item.applying(change, metadata: known)
        pendingItems[itemID] = optimistic
        let provider = provider
        let destination = to.map { grouping == .state ? ($0 == IssueGrouping.openKey ? vocabulary.openTitle : vocabulary.closedTitle) : $0 }
            ?? IssueGrouping.noneTitle
        Task {
            do {
                try await provider.apply(change, to: item)
                if let fresh = try? await provider.fullItem(item) {
                    store(fresh)
                    if detail?.id == fresh.id { detail = fresh }
                } else {
                    store(optimistic)
                }
                pendingItems[itemID] = nil
                markChanged(itemID)
            } catch {
                pendingItems[itemID] = nil
                moveFailure = BoardMoveFailure(cardID: itemID, title: item.title, destination: destination,
                                               message: error.localizedDescription,
                                               retry: .grouped(grouping: grouping, itemID: itemID, from: from, to: to))
            }
        }
    }

    public func retryFailedMove() {
        guard let failure = moveFailure else { return }
        moveFailure = nil
        switch failure.retry {
        case .card(let boardID, let cardID, let columnID):
            moveCard(cardID, on: boardID, to: columnID)
        case .grouped(let grouping, let itemID, let from, let to):
            moveItem(itemID, grouping: grouping, from: from, to: to)
        case .fields(let itemID, let change, let destination):
            applyBoardChange(itemID: itemID, change: change, destination: destination)
        }
    }

    // MARK: Move to

    /// Where the selected item's card can go on the open board, for the
    /// menu bar and for anyone not using a pointer.
    public var moveTargetsForSelection: [BoardMoveTarget] {
        guard mode == .board, let id = selectedItemID else { return [] }
        if groupsBoardByField { return laneMoveTargets(forItemID: id) }
        if let board = displayedBoard {
            guard let card = board.cards.first(where: { $0.itemID == id }) else { return [] }
            return moveTargets(forCard: card, on: board)
        }
        guard let item = displayedItems.first(where: { $0.id == id }) else { return [] }
        return moveTargets(forItem: item, inColumn: groupedColumnKey(of: item))
    }

    public func moveSelection(to targetID: String) {
        guard mode == .board, let id = selectedItemID else { return }
        if groupsBoardByField {
            if let card = displayedBoard?.cards.first(where: { $0.itemID == id }) { moveCardToLane(card, laneID: targetID) }
            return
        }
        if let board = displayedBoard {
            if let card = board.cards.first(where: { $0.itemID == id }) { moveCard(card.id, on: board.id, to: targetID) }
            return
        }
        guard let item = displayedItems.first(where: { $0.id == id }) else { return }
        moveGrouped(item, from: groupedColumnKey(of: item), toColumn: targetID)
    }

    /// The column an item with several values is moved out of: its first.
    private func groupedColumnKey(of item: WorkItem) -> String? { grouping.keys(item).first }

    func moveTargets(forCard card: WorkBoardCard, on board: WorkBoard) -> [BoardMoveTarget] {
        board.columns.filter(\.acceptsDrops).map {
            BoardMoveTarget(id: $0.id, name: $0.name, isCurrent: $0.id == card.columnID)
        }
    }

    func moveTargets(forItem item: WorkItem, inColumn key: String?) -> [BoardMoveTarget] {
        guard canMoveGroupedCards else { return [] }
        return groupedColumns().map {
            BoardMoveTarget(id: $0.id, name: $0.name, isCurrent: $0.key == key)
        }
    }

    func moveGrouped(_ item: WorkItem, from key: String?, toColumn columnID: String) {
        guard let column = groupedColumns().first(where: { $0.id == columnID }) else {
            return
        }
        moveItem(item.id, grouping: grouping, from: key, to: column.key)
    }

    /// Selection left, right, up or down across the board's columns.
    func moveBoardSelection(_ direction: MoveCommandDirection) {
        let columns: [[String]]
        if groupsBoardByField {
            columns = boardLanes().map { $0.cards.compactMap(\.itemID) }
        } else if let board = displayedBoard {
            let visibleIDs = Set(visible.map(\.id))
            columns = board.columns.map { column in
                board.cards(in: column.id).compactMap { $0.itemID }.filter(visibleIDs.contains)
            }
        } else {
            columns = groupedColumns().map { $0.items.map(\.id) }
        }
        let filled = columns.filter { !$0.isEmpty }
        guard let first = filled.first?.first else { return }
        guard let id = selectedItemID,
              let columnIndex = filled.firstIndex(where: { $0.contains(id) }),
              let rowIndex = filled[columnIndex].firstIndex(of: id) else {
            selectedItemID = first
            return
        }
        switch direction {
        case .up: if rowIndex > 0 { selectedItemID = filled[columnIndex][rowIndex - 1] }
        case .down: if rowIndex + 1 < filled[columnIndex].count { selectedItemID = filled[columnIndex][rowIndex + 1] }
        case .left:
            if columnIndex > 0 {
                let target = filled[columnIndex - 1]
                selectedItemID = target[min(rowIndex, target.count - 1)]
            }
        case .right:
            if columnIndex + 1 < filled.count {
                let target = filled[columnIndex + 1]
                selectedItemID = target[min(rowIndex, target.count - 1)]
            }
        default: break
        }
    }

    // MARK: Test support

    func setItemsForTesting(_ rows: [WorkItem]) { items = rows }
    func setBoardForTesting(_ board: WorkBoard) { loadedBoards[board.id] = board }
    func setPersonForTesting(_ person: String?) {
        currentPerson = person
        currentPeople = person.map { [$0] } ?? []
    }
}

/// The table's sort, kept as a column name and a direction.
struct WorkItemSort: Equatable, Sendable {
    enum Column: String, CaseIterable, Sendable {
        case number, title, container, plan, updated, state, tags, people, priority, area, due
    }

    var column: Column = .updated
    var ascending = false

    init(column: Column = .updated, ascending: Bool = false) {
        self.column = column
        self.ascending = ascending
    }

    init(stored: String?) {
        let parts = stored?.split(separator: ":").map(String.init) ?? []
        if parts.count == 2, let column = Column(rawValue: parts[0]) {
            self.column = column
            ascending = parts[1] == "asc"
        }
    }

    var stored: String { "\(column.rawValue):\(ascending ? "asc" : "desc")" }

    var comparator: KeyPathComparator<WorkItem> {
        let order: SortOrder = ascending ? .forward : .reverse
        switch column {
        case .number: return KeyPathComparator(\WorkItem.number, order: order)
        case .title: return KeyPathComparator(\WorkItem.title, order: order)
        case .container: return KeyPathComparator(\WorkItem.container, order: order)
        case .plan: return KeyPathComparator(\WorkItem.sortPlan, order: order)
        case .updated: return KeyPathComparator(\WorkItem.sortUpdated, order: order)
        case .state: return KeyPathComparator(\WorkItem.stateName, order: order)
        case .tags: return KeyPathComparator(\WorkItem.sortTags, order: order)
        case .people: return KeyPathComparator(\WorkItem.sortPeople, order: order)
        case .priority: return KeyPathComparator(\WorkItem.sortPriority, order: order)
        case .area: return KeyPathComparator(\WorkItem.sortArea, order: order)
        case .due: return KeyPathComparator(\WorkItem.sortDue, order: order)
        }
    }

    init(comparator: KeyPathComparator<WorkItem>) {
        ascending = comparator.order == .forward
        switch comparator.keyPath {
        case \WorkItem.number: column = .number
        case \WorkItem.title: column = .title
        case \WorkItem.container: column = .container
        case \WorkItem.sortPlan: column = .plan
        case \WorkItem.stateName: column = .state
        case \WorkItem.sortTags: column = .tags
        case \WorkItem.sortPeople: column = .people
        case \WorkItem.sortPriority: column = .priority
        case \WorkItem.sortArea: column = .area
        case \WorkItem.sortDue: column = .due
        default: column = .updated
        }
    }
}

extension WorkItem {
    var sortUpdated: Date { updatedAt ?? .distantPast }
    var sortPlan: String { plan?.title ?? "" }
    var sortTags: String { tags.first?.name ?? "" }
    var sortPeople: String { people.first?.display ?? "" }
    var sortPriority: Int { priority ?? Int.max }
    var sortArea: String { area ?? "" }
    var sortDue: Date { dueDate ?? .distantFuture }
}

struct PendingClose: Identifiable {
    let id = UUID()
    var item: WorkItem
    var reason: WorkCloseReason?
}

import DevMateCore
import Foundation

// Field edits, completion, deleting, branches, comments and the lookups an
// app's dashboard can call. Every change goes through `change(_:_:)`, so it
// reads the item again afterwards the way the instant menus do.
extension ProjectsModel {
    // MARK: Fields

    /// Sets one field by its key, such as `WorkFieldKey.priority`. An empty
    /// value clears it.
    public func setField(_ key: String, to value: String, on item: WorkItem) {
        guard value != currentValue(of: key, in: item) else { return }
        Task { await saveNow(item, WorkItemChange(setFields: [key: value]), field: .field(key)) }
    }

    /// Saves several fields at once, with a new title or body. Returns false
    /// when the provider refused.
    public func saveFields(_ values: [String: String], title: String? = nil, body: String? = nil,
                           on item: WorkItem) async -> Bool {
        let change = WorkItemChange(title: title, body: body, setFields: values)
        guard change.title != nil || change.body != nil || !values.isEmpty else { return true }
        return await self.change(item, change)
    }

    /// The fields that differ between an item and edited values, so a save
    /// sends only what changed.
    public func changedFields(_ edited: [String: String], from item: WorkItem) -> [String: String] {
        edited.filter { key, value in value != currentValue(of: key, in: item) }
    }

    /// An item's value for a field key, as text.
    public func currentValue(of key: String, in item: WorkItem) -> String {
        switch key {
        case WorkFieldKey.state: return item.stateName
        case WorkFieldKey.kind: return item.kind ?? ""
        case WorkFieldKey.priority: return item.priority.map(String.init) ?? ""
        case WorkFieldKey.area: return item.area ?? ""
        case WorkFieldKey.iteration: return item.plan?.id ?? ""
        case WorkFieldKey.dueDate: return item.dueDate.map(WorkFieldKey.format) ?? ""
        default: return item.fields?[key] ?? ""
        }
    }

    public func schema(for item: WorkItem) -> [WorkFieldDescriptor] { fieldSchemas[item.id] ?? [] }

    /// The values a picker offers: the schema's, else what metadata knows.
    public func options(for descriptor: WorkFieldDescriptor, item: WorkItem) -> [String] {
        guard descriptor.options.isEmpty else { return descriptor.options }
        let known = metadata[item.container] ?? WorkMetadata()
        switch descriptor.key {
        case WorkFieldKey.state: return known.states(for: item.kind)
        case WorkFieldKey.kind: return known.kinds
        case WorkFieldKey.area: return known.areas
        case WorkFieldKey.priority: return known.priorities.map(String.init)
        case WorkFieldKey.iteration: return known.plans.map(\.id)
        default: return []
        }
    }

    /// Assigns the item to one person, replacing anyone it had.
    public func assign(_ id: String, to item: WorkItem) {
        let has = item.people.contains { $0.id == id }
        let others = item.people.map(\.id).filter { $0 != id }
        Task {
            await change(item, WorkItemChange(addPeople: has ? [] : [id], removePeople: has ? [id] : others))
        }
    }

    public func reschedule(_ item: WorkItem, _ option: WorkReschedule) {
        Task { await change(item, option.change()) }
    }

    /// Completes the item in the state its own type uses, or closes it the
    /// provider's way when the type's states are not known.
    public func complete(_ item: WorkItem, reason: WorkCloseReason? = nil) {
        if let state = metadata[item.container]?.completionState(for: item.kind) {
            Task { await change(item, WorkItemChange(setFields: [WorkFieldKey.state: state])) }
        } else {
            close(item, reason: reason ?? provider.closeReasons(for: item).first)
        }
    }

    public func reactivate(_ item: WorkItem) {
        if let state = metadata[item.container]?.reactivationState(for: item.kind) {
            Task { await change(item, WorkItemChange(setFields: [WorkFieldKey.state: state])) }
        } else {
            reopen(item)
        }
    }

    public func setLocked(_ locked: Bool, on item: WorkItem) {
        Task { await change(item, WorkItemChange(locked: locked)) }
    }

    /// A draft prefilled from an item, for Create New Alike.
    public func draftAlike(_ item: WorkItem) -> WorkItemDraft { WorkItemDraft(from: item) }

    /// Opens the New sheet filled in from an item.
    public func createNewAlike(_ item: WorkItem) { alikeDraft = AlikeDraft(value: WorkItemDraft(from: item)) }

    /// Says the host would not give the whole of the open list.
    var listTruncationNote: String? {
        if mode == .mine, features.contains(.assignedItems) {
            return assignedTruncated ? Self.truncationNote(assigned.count) : nil
        }
        return listTruncated && mode != .queries ? Self.truncationNote(items.count) : nil
    }

    static func truncationNote(_ count: Int) -> String {
        "the host lists only the first \(count.formatted())"
    }

    /// How far the open view's list has been read, while it is.
    var loadProgress: WorkLoadProgress? {
        switch mode {
        case .mine: assignedProgress ?? listProgress
        case .queries: nil
        case .recent, .all, .board, .map: listProgress
        }
    }

    /// What could not be read, for the footer.
    var readErrors: [String] { loadErrors + assignedErrors.filter { !loadErrors.contains($0) } }

    /// Says the open board stopped at its limit.
    var boardTruncation: String? {
        guard let board = displayedBoard, board.truncated else { return nil }
        return "showing first \(board.limit.map(String.init) ?? "part")"
    }

    // MARK: Grouped boards

    /// The columns of the open grouping: states in the order the provider
    /// lists them, and Unassigned first when the provider has fields.
    func groupedColumns() -> [WorkItemColumn] {
        var order: [String] = []
        if grouping == .status {
            var seen = Set<String>()
            let containers = Set(visible.map(\.container))
            for container in configuration.containers where containers.contains(container) {
                let known = metadata[container] ?? WorkMetadata()
                for state in known.states(for: nil) where seen.insert(state.lowercased()).inserted { order.append(state) }
            }
        }
        return grouping.columns(for: visible, vocabulary: vocabulary, stateOrder: order,
                                unassignedFirst: features.contains(.fields))
    }

    // MARK: Deleting

    /// The item that takes the selection when `item` goes: the one after it
    /// in the list, else the one before.
    func neighbour(of id: WorkItem.ID) -> WorkItem.ID? {
        let rows = visible
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        if index + 1 < rows.count { return rows[index + 1].id }
        return index > 0 ? rows[index - 1].id : nil
    }

    /// Deletes the item, then selects the next one. Returns false when the
    /// provider refused.
    @discardableResult
    public func delete(_ item: WorkItem) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        let next = neighbour(of: item.id)
        do {
            try await provider.delete(item)
            items.removeAll { $0.id == item.id }
            assigned.removeAll { $0.id == item.id }
            if lightbox?.current == item.id { closeLightbox() }
            if selectedItemID == item.id { selectedItemID = next }
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    // MARK: Branches

    public func suggestedBranchName(for item: WorkItem) -> String {
        WorkBranchRequest.suggestedName(for: item, prefix: configuration.branchPrefix)
    }

    /// Creates the branch and links it to the item, with the app's note.
    @discardableResult
    public func createBranch(for item: WorkItem, repository: String, name: String, base: String? = nil) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        let request = WorkBranchRequest(repository: repository, name: name, base: base,
                                        linkComment: configuration.branchLinkComment?(item, name))
        do {
            try await provider.createBranch(request, for: item)
            await refreshDetail(of: item)
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    // MARK: Code links

    public func linkCandidates(for item: WorkItem, matching text: String) async -> [WorkLink] {
        do { return try await provider.linkCandidates(for: item, matching: text) }
        catch {
            actionError = error.localizedDescription
            return []
        }
    }

    @discardableResult
    public func addLink(_ link: WorkLink, to item: WorkItem) async -> Bool {
        do {
            try await provider.addLink(link, to: item)
            await refreshDetail(of: item)
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    func refreshDetail(of item: WorkItem) async {
        if selectedItemID == item.id { loadDetail() }
        if lightbox?.current == item.id { loadLightboxItem(item.id) }
    }

    // MARK: Comments

    /// Whether the signed-in person wrote the comment.
    public func isOwn(_ comment: WorkComment) -> Bool {
        if let own = comment.isOwn { return own }
        guard let author = comment.author else { return false }
        return currentPeople.contains(author.id)
    }

    @discardableResult
    public func editComment(_ comment: WorkComment, body: String, on item: WorkItem) async -> Bool {
        await commentAction(item) { try await $0.editComment(comment, body: body, on: item) }
    }

    @discardableResult
    public func deleteComment(_ comment: WorkComment, on item: WorkItem) async -> Bool {
        await commentAction(item) { try await $0.deleteComment(comment, on: item) }
    }

    @discardableResult
    public func react(_ reaction: String, to comment: WorkComment, on item: WorkItem) async -> Bool {
        await commentAction(item) { try await $0.react(reaction, to: comment, on: item) }
    }

    private func commentAction(_ item: WorkItem, _ action: (any ProjectsProvider) async throws -> Void) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            try await action(provider)
            await refreshDetail(of: item)
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    /// What a mention of `person` looks like in a comment on `item`.
    public func mention(_ person: WorkPerson, on item: WorkItem) -> String {
        if let composite = provider as? CompositeProjectsProvider { return composite.mention(person, on: item) }
        return provider.mention(person)
    }

    /// The people a comment on `item` can mention.
    public func mentionable(on item: WorkItem) -> [WorkPerson] { metadata[item.container]?.people ?? [] }

    // MARK: Sign-in

    /// Retry: signs in through the app first when it supplied a way to, then
    /// reads again.
    public func retry() async {
        if let onAuthRequired {
            isAwaitingSignIn = true
            _ = await onAuthRequired()
            isAwaitingSignIn = false
        } else {
            refresh()
        }
    }

    // MARK: Lookups

    /// Every item any list holds, each once: the lists, what is assigned, the
    /// queries' rows and the board's cards.
    public var loadedItems: [WorkItem] {
        var seen = Set<String>()
        var all: [WorkItem] = []
        let cards = loadedBoardItems
        for item in displayedItems + assigned + queryItems + cards where seen.insert(item.id).inserted { all.append(item) }
        return all
    }

    /// Items matching `text` among everything loaded, closed ones too.
    public func search(_ text: String) -> [WorkItem] {
        IssueQuery(state: .all, search: text).apply(loadedItems)
    }

    /// Items changed within the interval, newest first.
    public func recentlyChanged(within interval: TimeInterval, now: Date = Date()) -> [WorkItem] {
        let cutoff = now.addingTimeInterval(-interval)
        return loadedItems.filter { ($0.updatedAt ?? .distantPast) >= cutoff }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    }

    /// The signed-in person's open items, newest change first, for a
    /// dashboard.
    public func myItems(limit: Int? = nil) -> [WorkItem] {
        let rows = mineItems.filter(\.isOpen)
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        return limit.map { Array(rows.prefix($0)) } ?? rows
    }

    /// The item a reference names: `#12`, `12`, `<prefix>#12` or
    /// `<container>#12`. Loaded items answer at once; otherwise the provider
    /// is asked, one container after another.
    public func lookup(reference: String) async -> WorkItem? {
        let text = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let loaded = loadedItems
        if let full = WorkItemReference(id: text), let hit = loaded.first(where: { $0.id == full.id }) { return hit }
        let local = text.split(separator: "/").last.map(String.init) ?? text
        guard let number = IssueQuery.number(in: local.lowercased()) else { return nil }
        let named = containerNamed(in: text)
        let candidates = loaded.filter { $0.number == number && (named == nil || $0.container.lowercased() == named) }
        if let hit = candidates.sorted(by: { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }).first {
            return hit
        }
        let containers = named.map { [$0] } ?? configuration.containers
        for container in containers.prefix(Self.readLimit) {
            if let found = try? await provider.item(container: container, number: number) { return found.summary }
        }
        return nil
    }

    /// The configured container a reference such as `owner/name#12` names.
    private func containerNamed(in text: String) -> String? {
        guard let hash = text.lastIndex(of: "#") else { return nil }
        let head = text[..<hash].lowercased()
        let tail = head.split(separator: "/").last.map(String.init) ?? head
        return configuration.containers.first { $0.lowercased() == tail }?.lowercased()
    }

    /// Finds the item a reference names and selects it in the list.
    @discardableResult
    public func select(reference: String) async -> Bool {
        guard let item = await lookup(reference: reference) else { return false }
        include(item)
        showInList(item.id)
        return true
    }

    /// Reads everything the view shows, so a dashboard that embeds it has
    /// the figures before the tab is opened.
    public func preload() {
        load()
        loadAssigned()
        if features.contains(.queries) { loadQueriesIfStale() }
    }

    // MARK: Mine's figures

    /// The tiles' counts, from the signed-in person's open items.
    /// The assigned total is known before every item has been read.
    public var tileStats: WorkItemStats {
        var stats = WorkItemStats(mineItems.filter(inHostFilter))
        if hostFilter == nil, let total = assignedProgress?.total { stats.raiseAssigned(to: total) }
        return stats
    }

    /// The items the widget strip counts: Mine's, before any tile narrows them.
    var widgetItems: [WorkItem] { mineItems.filter(inHostFilter).filter(\.isOpen) }

    public var stateCounts: [WorkItemStats.Count] { WorkItemStats.byState(widgetItems) }
    public var kindCounts: [WorkItemStats.Count] { WorkItemStats.byKind(widgetItems) }

    /// Open items counted under the nearest ancestor of the configured
    /// rollup type; empty when the app named none.
    public var rollupCounts: [WorkItemStats.Count] {
        guard hasRollup else { return [] }
        let titles = rollups
        return WorkItemStats.ranked(widgetItems) { titles[$0.id] }
    }

    /// Mine's items by project, when there is more than one to compare.
    public var projectCounts: [WorkItemStats.Count] {
        guard offersProjectPicker else { return [] }
        let projects = projects
        return WorkItemStats.ranked(widgetItems) { projectTitle(projects.key(for: $0)) }
    }

    /// How the loaded work divides into projects.
    var projects: WorkProjects {
        if let cachedProjects { return cachedProjects }
        let found = WorkProjects(items: items + assigned)
        cachedProjects = found
        return found
    }

    var noProjectTitle: String { "No \(vocabulary.container)" }

    private func projectTitle(_ key: String) -> String { key == IssueQuery.noProject ? noProjectTitle : key }

    /// The project the lists are narrowed to, by the name the chart and the
    /// pickers show. A plain container filters as one, so a new item and a
    /// search by number go to it.
    var chosenProject: String? {
        get {
            if projects.divided == nil { return query.container }
            return query.project.map(projectTitle) ?? (query.container == projects.divided ? nil : query.container)
        }
        set {
            var query = query
            if projects.divided == nil {
                query.container = newValue
                query.project = nil
            } else {
                query.container = nil
                query.project = newValue == noProjectTitle ? IssueQuery.noProject : newValue
            }
            self.query = query
        }
    }

    private var hasRollup: Bool { configuration.rollupType?.isEmpty == false }

    /// The title each item rolls up to, by item id: its nearest ancestor of
    /// the rollup type, or the item itself.
    var rollups: [WorkItem.ID: String] {
        if let cachedRollups { return cachedRollups }
        guard let type = configuration.rollupType, !type.isEmpty else { return [:] }
        let graph = graph
        var found: [WorkItem.ID: String] = [:]
        for start in graph.items.values {
            var path: [WorkItem.ID] = [], current = start, title: String?
            while title == nil {
                if let known = found[current.id] { title = known; break }
                path.append(current.id)
                if current.kind?.caseInsensitiveCompare(type) == .orderedSame {
                    let name = current.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    title = name.isEmpty ? "\(type) \(current.number)" : name
                } else if let parent = graph.parent(of: current.id), !path.contains(parent.id) {
                    current = parent
                } else {
                    title = current.parentNumber == nil ? Self.noRollup : Self.unknownRollup
                }
            }
            for id in path { found[id] = title }
        }
        cachedRollups = found
        return found
    }

    /// Nothing of the rollup type is above the item.
    static let noRollup = "Unassigned"
    /// Its parent is not in any list that was read.
    static let unknownRollup = "Unavailable"

    /// The filters with what the rollup filter lets through filled in.
    var activeQuery: IssueQuery {
        var query = query
        let projects = projects
        if let divided = projects.divided {
            query.projects = projects
            // Saved before the container was divided: all of it, not a part.
            if query.container == divided { query.container = nil }
        } else {
            query.project = nil
        }
        guard let title = query.rollup, hasRollup else {
            query.rollup = nil
            return query
        }
        query.rollupMembers = Set(rollups.filter { $0.value == title }.keys)
        return query
    }

    // MARK: The pickers over a list

    var offersProjectPicker: Bool { pickerProjects.count > 1 }
    var offersRollupPicker: Bool { hasRollup && !(pickerRollups.isEmpty && query.rollup == nil) }

    /// The projects the loaded work is in, or the app's containers and any
    /// other a loaded item is in. The chosen one is always offered.
    var pickerProjects: [String] {
        let projects = projects
        if projects.divided != nil {
            var keys = Set(items.map(projects.key)).union(assigned.map(projects.key))
            let hasTop = keys.remove(IssueQuery.noProject) != nil || query.project == IssueQuery.noProject
            if let chosen = chosenProject, chosen != noProjectTitle { keys.insert(chosen) }
            return keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } + (hasTop ? [noProjectTitle] : [])
        }
        let listed = configuration.containers
        let others = Set(items.map(\.container)).union(assigned.map(\.container)).subtracting(listed)
        return listed + others.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The top items the open view's work rolls up to, within the chosen
    /// project. The chosen one is always offered, so it can be seen and
    /// cleared.
    var pickerRollups: [String] {
        let titles = rollups
        let base = mode == .mine ? mineItems : mode == .queries ? queryItems : displayedItems
        let active = activeQuery
        var scope = IssueQuery(container: active.container, state: .all)
        scope.project = active.project
        scope.projects = active.projects
        var found = Set(base.lazy.filter(scope.matches).compactMap { titles[$0.id] })
        if let chosen = query.rollup { found.insert(chosen) }
        found.subtract([Self.noRollup, Self.unknownRollup])
        return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Top lists for the strip: what changed last, what is due soonest and
    /// what has gone quiet.
    public func topLists(limit: Int = 5, now: Date = Date()) -> [WidgetList] {
        let open = widgetItems
        let recent = open.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        let due = open.filter { $0.dueDate != nil }.sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
        let quiet = open.filter { WorkItemTile.stale.matches($0, now: now) }
            .sorted { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) }
        return [WidgetList(title: "Recently Updated", items: recent, tile: .updatedThisWeek),
                WidgetList(title: "Due Soonest", items: due, tile: .overdue),
                WidgetList(title: "No Change in \(WorkItemTile.staleDays) Days", items: quiet, tile: .stale)]
            .filter { !$0.items.isEmpty }.map { WidgetList(title: $0.title, items: Array($0.items.prefix(limit)), tile: $0.tile, total: $0.items.count) }
    }

    /// The iteration whose end date is next, as the current one.
    public func currentPlanText(now: Date = Date()) -> String? {
        let plans = metadata.values.flatMap(\.plans).filter { ($0.dueOn ?? .distantPast) >= now }
        return plans.min { ($0.dueOn ?? .distantFuture) < ($1.dueOn ?? .distantFuture) }?.title
    }

    // MARK: What filters offer

    public var knownAreas: [String] {
        Set(items.compactMap(\.area) + metadata.values.flatMap(\.areas)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public var knownKinds: [String] {
        Set(items.compactMap(\.kind) + metadata.values.flatMap(\.kinds)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public var knownPriorities: [Int] { Set(items.compactMap(\.priority) + metadata.values.flatMap(\.priorities)).sorted() }

    /// The board a draft names, once read.
    func loadedBoard(_ id: String) -> WorkBoard? { loadedBoardsForSheets[id] }

    /// The types a board holds, so a new item's type can be limited to them.
    public func boardKinds(_ id: String?) -> [String] {
        guard let id, let board = loadedBoard(id) else { return [] }
        return board.stateMappings.keys.sorted()
    }

    public func boardColumnNames(_ id: String?) -> [String] {
        guard let id, let board = loadedBoard(id) else { return [] }
        return board.columns.filter(\.acceptsDrops).map(\.name)
    }

    // MARK: Queries

    /// A saved query as agent context, with the app's extra lines.
    public func agentContext(for query: WorkQuerySummary) -> DevAgentContext {
        let count = queryRuns[query.id]?.rows.count
        var host = vocabulary.siteName
        if let composite = provider as? CompositeProjectsProvider, let index = composite.hostIndex(ofTagged: query.id) {
            host = composite.hosts[index].kind?.chipTitle ?? composite.hosts[index].name
        }
        return .query(query, resultCount: count, host: host, extra: configuration.queryAgentContext?(query, count) ?? [])
    }

    /// The id a query is known by to its provider, for Copy Query ID.
    public func copyableID(of query: WorkQuerySummary) -> String {
        query.id.split(separator: "|").last.map(String.init) ?? query.id
    }
}

/// A list on the widget strip, newest or most urgent first.
public struct WidgetList: Identifiable {
    public var title: String
    public var items: [WorkItem]
    /// The tile that shows the whole set, for Show All.
    public var tile: WorkItemTile
    public var total: Int
    public var id: String { title }

    init(title: String, items: [WorkItem], tile: WorkItemTile, total: Int? = nil) {
        self.title = title
        self.items = items
        self.tile = tile
        self.total = total ?? items.count
    }
}

struct AlikeDraft: Identifiable {
    let id = UUID()
    var value: WorkItemDraft
}

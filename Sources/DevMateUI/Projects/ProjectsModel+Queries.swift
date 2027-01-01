import DevMateCore
import Foundation

// Saved queries: every query runs, and the list shows them all, grouped by
// container, each one opening in place.
extension ProjectsModel {
    /// The selected query's results.
    public var queryResults: [WorkItem] {
        guard let id = selectedQueryID else { return [] }
        return queryRuns[id]?.items ?? []
    }

    /// Every query's items, each once.
    var queryItems: [WorkItem] {
        var seen = Set<String>()
        return queries.flatMap { queryRuns[$0.id]?.items ?? [] }.filter { seen.insert($0.id).inserted }
    }

    func queryItem(_ id: WorkItem.ID) -> WorkItem? {
        for query in queries {
            if let row = queryRuns[query.id]?.rows.first(where: { $0.id == id }) { return row.item }
        }
        return nil
    }

    /// The queries list: grouped by container, narrowed by the search and
    /// filters, and ordered by `queryOrder`.
    public var querySections: [WorkQuerySection] {
        WorkQuerySections.build(queries: queries.filter(queryInHostFilter), results: queryRuns, filter: activeQuery, order: queryOrder,
                                ascending: queryOrderAscending, groupKey: configuration.queryGroupKey)
    }

    /// The rows of one query in the order they show.
    public func displayRows(_ rows: [WorkQueryRow]) -> [WorkQueryRow] {
        queryRowSort.map { $0.apply(rows) } ?? rows
    }

    /// The items a person can walk with the arrow keys: open queries' rows,
    /// in the order they show.
    var visibleQueryItems: [WorkItem] {
        querySections.flatMap { section in
            section.entries.flatMap { entry in
                expandedQueryIDs.contains(entry.id) ? displayRows(entry.rows).map(\.item) : []
            }
        }
    }

    /// Runs the queries again when they were last run more than
    /// `freshness` ago, or never.
    public func loadQueriesIfStale() {
        guard !isLoadingQueries else { return }
        if let at = queriesLoadedAt, Date().timeIntervalSince(at) < Self.freshness { return }
        loadQueries()
    }

    /// Reads the queries, then runs every one, a few at a time.
    public func loadQueries() {
        guard features.contains(.queries) else { return }
        queryGeneration += 1
        let generation = queryGeneration
        isLoadingQueries = true
        let provider = provider
        Task {
            do {
                let found = try await provider.savedQueries()
                guard generation == queryGeneration else { return }
                if queries != found { queries = found }
                queriesLoadError = nil
                if let id = selectedQueryID, !found.contains(where: { $0.id == id }) { selectedQueryID = nil }
                if selectedQueryID == nil { selectedQueryID = found.first?.id }
                let known = Set(found.map(\.id))
                queryRuns = queryRuns.filter { known.contains($0.key) }
                await runQueries(found, generation: generation)
            } catch {
                guard generation == queryGeneration else { return }
                queriesLoadError = error.localizedDescription
            }
            if generation == queryGeneration {
                isLoadingQueries = false
                queriesLoadedAt = Date()
            }
        }
    }

    private func runQueries(_ list: [WorkQuerySummary], generation: Int) async {
        isRunningQuery = true
        let provider = provider
        await withTaskGroup(of: (String, Result<WorkQueryResult, Error>).self) { group in
            var pending = list.makeIterator()
            func addNext() {
                guard let query = pending.next() else { return }
                group.addTask { await Self.runQuery(query, on: provider) }
            }
            for _ in 0..<Self.readLimit { addNext() }
            while let (id, result) = await group.next() {
                if generation == queryGeneration {
                    switch result {
                    case .success(let found):
                        if queryRuns[id] != found { queryRuns[id] = found }
                        queryErrors[id] = nil
                    case .failure(let error):
                        queryErrors[id] = error.localizedDescription
                    }
                }
                addNext()
            }
        }
        if generation == queryGeneration { isRunningQuery = false }
    }

    /// One query's results, or why it failed. The catch lives here rather
    /// than inline in the child task, as with `read(_:from:)`.
    nonisolated static func runQuery(_ query: WorkQuerySummary, on provider: any ProjectsProvider) async
        -> (String, Result<WorkQueryResult, Error>) {
        do { return (query.id, .success(try await provider.results(of: query))) }
        catch { return (query.id, .failure(error)) }
    }

    public func toggleQuery(_ id: String) {
        if expandedQueryIDs.contains(id) { expandedQueryIDs.remove(id) } else { expandedQueryIDs.insert(id) }
    }

    public func expandAllQueries() { expandedQueryIDs = Set(queries.map(\.id)) }
    public func collapseAllQueries() { expandedQueryIDs = [] }

    /// A new order starts in its natural direction.
    public func setQueryOrder(_ order: WorkQueryOrder) {
        if order != queryOrder { queryOrderAscending = order.defaultAscending }
        queryOrder = order
    }

    /// A column header click. Title and Changed also order the queries
    /// themselves, so the click shows while every query is collapsed.
    public func cycleQuerySort(_ column: WorkQueryColumn) {
        queryRowSort = WorkQueryRowSort.cycled(queryRowSort, by: column)
        guard let sort = queryRowSort else { return }
        switch column {
        case .title:
            queryOrder = .name
            queryOrderAscending = sort.ascending
        case .changed:
            queryOrder = .lastChanged
            queryOrderAscending = sort.ascending
        default:
            break
        }
    }

    // MARK: Column widths

    static let defaultQueryWidths: [WorkQueryColumn: Double] = [.id: 52, .state: 100, .tags: 150, .people: 140,
                                                                .changed: 90]

    func queryWidth(_ column: WorkQueryColumn) -> Double {
        queryColumnWidths[column] ?? Self.defaultQueryWidths[column] ?? 80
    }

    func setQueryWidth(_ column: WorkQueryColumn, to width: Double) {
        guard column != .title else { return }
        queryColumnWidths[column] = min(max(width, column == .id ? 36 : 56), 400)
    }

    // MARK: Search by number

    /// When the search names a number that nothing loaded has, reads it from
    /// each container in turn so the list can offer it.
    func resolveDirectHit() async {
        let search = query.search
        guard let number = IssueQuery.number(in: search) else {
            directHit = nil
            return
        }
        let loaded = items + queryItems
        guard !loaded.contains(where: { $0.number == number }) else {
            directHit = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled, query.search == search else { return }
        let containers = activeQuery.container.map { [$0] } ?? configuration.containers
        for container in containers.prefix(Self.readLimit) {
            if let found = try? await provider.item(container: container, number: number) {
                guard !Task.isCancelled, query.search == search else { return }
                directHit = found.summary
                return
            }
        }
        if query.search == search { directHit = nil }
    }

    /// Shows a search's item: in the lightbox, and in the list behind it.
    public func openDirectHit() {
        guard let hit = directHit else { return }
        include(hit)
        openLightbox(hit.id)
    }

    /// Adds an item read on its own to the list, so it can be selected.
    func include(_ item: WorkItem) {
        guard !items.contains(where: { $0.id == item.id }), queryItem(item.id) == nil else { return }
        items.insert(item.summary, at: 0)
    }
}

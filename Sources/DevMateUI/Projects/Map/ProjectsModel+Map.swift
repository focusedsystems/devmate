import DevMateCore
import Foundation

/// What the provider has said about how items connect, kept apart from the
/// lists so the graph can be built again whenever either changes.
struct WorkGraphFacts {
    struct Relations { var item: WorkItem; var relations: [WorkRelation] }

    var branches: [WorkItem.ID: [WorkItem]] = [:]
    var relations: [WorkItem.ID: Relations] = [:]
    var dependencies: WorkDependencies?
    /// Parents that no list held, such as closed ones over open work.
    var parents: [WorkItem.ID: WorkItem] = [:]
}

// How items connect: the hierarchy lines on the list and board, and the map.
extension ProjectsModel {
    /// Every loaded item and how they connect.
    var graph: WorkGraph {
        if let cachedGraph { return cachedGraph }
        var graph = WorkGraph()
        for (id, branch) in graphFacts.branches { graph.setBranch(branch, under: id) }
        graph.insert(Array(graphFacts.parents.values))
        graph.insert(loadedItems)
        if let dependencies = graphFacts.dependencies { graph.setDependencies(dependencies) }
        for fact in graphFacts.relations.values {
            graph.setRelations(fact.relations, of: graph.items[fact.item.id] ?? fact.item)
        }
        cachedGraph = graph
        return graph
    }

    var offersMap: Bool { features.contains(.relations) }

    /// The item the map is about, or nil for every top item.
    func focusMap(on id: WorkItem.ID?) {
        mapFocus = id
        mapExpansion = [:]
        if let id { loadBranch(of: id) }
    }

    /// Opens the map on the selected item.
    public func showMap(of id: WorkItem.ID) {
        guard offersMap else { return }
        focusMap(on: id)
        mode = .map
        if selectedItemID != id { selectMapItem(id) }
    }

    /// Opens an item's map over the view.
    public func presentMap(of id: WorkItem.ID) {
        guard offersMap else { return }
        closeLightbox()
        mapLightbox = id
    }

    /// Opens everything the map knows, and every level of the branch's top.
    public func expandWholeMap() {
        focusMap(on: mapFocus.flatMap { graph.ancestors(of: $0).last } ?? mapFocus)
        expandMap(true, focus: mapFocus)
    }

    /// Selects an item in the map without leaving it. One no list holds
    /// joins the loaded items, so the detail has something to read.
    func selectMapItem(_ id: WorkItem.ID) {
        if !loadedItems.contains(where: { $0.id == id }), let item = graph.items[id] { include(item) }
        selectedItemID = id
    }

    var map: WorkMap { map(focus: mapFocus) }

    func map(focus: WorkItem.ID?) -> WorkMap {
        let graph = graph
        return WorkMap.build(graph: graph, focus: focus, roots: focus == nil ? mapRoots(graph) : [], expansion: mapExpansion,
                             showsLinks: mapShowsLinks)
    }

    /// The top items over what the filters leave.
    private func mapRoots(_ graph: WorkGraph) -> [WorkItem.ID] {
        let order = Dictionary(uniqueKeysWithValues: WorkMapRank.allCases.enumerated().map { ($1, $0) })
        return graph.roots(among: visible.map(\.id)).sorted { lhs, rhs in
            guard let left = graph.items[lhs], let right = graph.items[rhs] else { return lhs < rhs }
            let ranks = (order[WorkMapRank(left.kind)] ?? 0, order[WorkMapRank(right.kind)] ?? 0)
            return ranks.0 == ranks.1 ? left.number < right.number : ranks.0 < ranks.1
        }
    }

    func setMapExpanded(_ id: WorkItem.ID, _ open: Bool) {
        mapExpansion[id] = open
        if open, !graph.complete.contains(id) { loadRelations(of: id) }
    }

    /// Opens everything known under what the map shows, or closes it all.
    func expandMap(_ open: Bool, focus: WorkItem.ID?) {
        let graph = graph
        var expansion: [WorkItem.ID: Bool] = [:]
        for id in focus.map({ [$0] }) ?? mapRoots(graph) {
            for each in [id] + graph.descendants(of: id) where graph.hasChildren(each) { expansion[each] = open }
        }
        if !open, let focus { expansion[focus] = true }
        mapExpansion = expansion
    }

    // MARK: Reading

    /// Takes relations another view just read.
    func noteRelations(_ relations: [WorkRelation], of item: WorkItem) {
        guard features.contains(.relations) else { return }
        graphFacts.relations[item.id] = .init(item: item.summary, relations: relations)
    }

    private func loadRelations(of id: WorkItem.ID) {
        guard features.contains(.relations), let item = graph.items[id], mapLoading.insert(id).inserted else { return }
        let provider = provider
        Task {
            defer { mapLoading.remove(id) }
            do { noteRelations(try await provider.relations(for: item), of: item) }
            catch { mapError = error.localizedDescription }
        }
    }

    /// Reads the parents above an item, then everything under the topmost
    /// one when the provider can in one request, or the item's own children.
    /// What was already read is kept unless `again`.
    func loadBranch(of id: WorkItem.ID, again: Bool = false) {
        guard features.contains(.relations), mapLoading.insert(id).inserted else { return }
        mapError = nil
        let provider = provider
        Task {
            defer { mapLoading.remove(id) }
            do {
                var current: WorkItem.ID? = id
                var seen = Set<WorkItem.ID>()
                var top = id
                while let next = current, seen.insert(next).inserted, seen.count <= Self.mapAncestorLimit {
                    guard let item = try await mapItem(next) else { break }
                    if again || graphFacts.relations[item.id] == nil {
                        noteRelations(try await provider.relations(for: item), of: item)
                    }
                    top = item.id
                    current = graph.parentOf[item.id]
                }
                guard again || graphFacts.branches[top] == nil else { return }
                if let item = graph.items[top], let branch = try await provider.descendants(of: item) {
                    graphFacts.branches[top] = branch
                }
            } catch {
                mapError = error.localizedDescription
            }
        }
        loadDependencies()
    }

    private static let mapAncestorLimit = 12

    private func mapItem(_ id: WorkItem.ID) async throws -> WorkItem? {
        if let item = graph.items[id] { return item }
        guard let reference = WorkItemReference(id: id) else { return nil }
        return try await provider.item(container: reference.container, number: reference.number)
    }

    /// Reads what blocks what across the containers, unless it was just read.
    func loadDependencies() {
        let fresh = dependenciesLoadedAt.map { Date().timeIntervalSince($0) < Self.freshness } ?? false
        guard features.contains(.relations), !fresh, !loadingDependencies else { return }
        loadingDependencies = true
        let provider = provider
        Task {
            if let found = try? await provider.dependencies() { graphFacts.dependencies = found }
            dependenciesLoadedAt = Date()
            loadingDependencies = false
        }
    }

    /// After the lists are read again: the branch on the map is read again
    /// too, and others when they are next looked at.
    func refreshConnections() {
        guard features.contains(.relations) else { return }
        let kept = mode == .map ? mapFocus.map { [$0] + graph.ancestors(of: $0) } ?? [] : []
        graphFacts.branches = graphFacts.branches.filter { kept.contains($0.key) }
        if mode == .map, let mapFocus { loadBranch(of: mapFocus, again: true) }
        loadDependencies()
    }
}

/// The usual order of item types, broadest first.
enum WorkMapRank: CaseIterable {
    case top, middle, item, work

    init(_ kind: String?) {
        switch (kind ?? "").lowercased() {
        case "initiative", "epic": self = .top
        case "workstream", "feature": self = .middle
        case "task", "bug": self = .work
        default: self = .item
        }
    }
}

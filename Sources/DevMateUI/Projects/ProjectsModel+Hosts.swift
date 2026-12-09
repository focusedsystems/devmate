import DevMateCore
import Foundation

// Several hosts in one Projects view: the host chips narrow every mode to one
// host, the way they do in Pulls, Commits and Pipelines.
extension ProjectsModel {
    /// The hosts this view reads, when its provider spans more than one.
    public var hosts: [ProjectsHostSource] {
        (provider as? CompositeProjectsProvider)?.hosts ?? []
    }

    /// Whether the view has more than one host, and so shows host chips.
    public var showsHostChips: Bool { hosts.count > 1 }

    /// The host that owns an item's container.
    public func host(of item: WorkItem) -> ProjectsHostSource? {
        (provider as? CompositeProjectsProvider)?.host(for: item.container)
    }

    /// The host shown alone; nil when every host shows or the saved one is
    /// gone.
    var activeHost: ProjectsHostSource? {
        guard let name = hostFilter else { return nil }
        return hosts.first { $0.name == name }
    }

    public func toggleHost(_ name: String) {
        hostFilter = hostFilter == name ? nil : name
    }

    /// What Send to Agent hands over for an item.
    func agentContext(_ item: WorkItem) -> DevAgentContext {
        let host = host(of: item)
        return .workItem(item, reference: provider.reference(for: item),
                         host: host?.kind?.chipTitle ?? host?.name ?? vocabulary.siteName)
    }

    func isMine(_ item: WorkItem) -> Bool {
        item.people.contains { currentPeople.contains($0.id) }
    }

    func inHostFilter(_ item: WorkItem) -> Bool {
        guard let active = activeHost else { return true }
        let wanted = item.container.lowercased()
        return active.containers.contains { $0.lowercased() == wanted }
    }

    func queryInHostFilter(_ query: WorkQuerySummary) -> Bool {
        guard let active = activeHost, let composite = provider as? CompositeProjectsProvider,
              let index = composite.hosts.firstIndex(where: { $0.name == active.name }) else { return true }
        return composite.hostIndex(ofTagged: query.id) == index
    }

    /// The boards the host filter leaves.
    public var visibleBoards: [WorkBoardSummary] {
        guard let active = activeHost, let composite = provider as? CompositeProjectsProvider,
              let index = composite.hosts.firstIndex(where: { $0.name == active.name }) else { return boards }
        return boards.filter { composite.hostIndex(ofTagged: $0.id) == index }
    }

    /// How many items the open mode shows from one host, before the host
    /// filter, for its chip.
    public func itemCount(host name: String) -> Int {
        guard let host = hosts.first(where: { $0.name == name }) else { return 0 }
        let owned = Set(host.containers.map { $0.lowercased() })
        let base: [WorkItem]
        switch mode {
        case .mine: base = displayedItems.filter(isMine)
        case .queries: base = queryItems
        case .recent, .all, .board: base = displayedItems
        }
        return query.apply(base).filter { owned.contains($0.container.lowercased()) }.count
    }
}

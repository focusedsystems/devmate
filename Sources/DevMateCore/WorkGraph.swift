import Foundation

// How work items connect: parents and children, what blocks what, and what is
// merely related. The list and board read it for their hierarchy lines, and
// the map draws it.

/// A link between two items that is not parent and child.
public struct WorkItemLink: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        /// `from` has to finish before `to` can.
        case blocks
        case related
    }

    public var kind: Kind
    public var from: WorkItem.ID
    public var to: WorkItem.ID

    public init(kind: Kind, from: WorkItem.ID, to: WorkItem.ID) {
        self.kind = kind
        // A related link has no direction, so either way round is one link.
        if kind == .related, to < from {
            self.from = to
            self.to = from
        } else {
            self.from = from
            self.to = to
        }
    }

    public func other(than id: WorkItem.ID) -> WorkItem.ID? {
        if from == id { return to }
        return to == id ? from : nil
    }
}

/// Dependencies a provider read across its containers, with a summary of each
/// item they name.
public struct WorkDependencies: Sendable {
    public var links: [WorkItemLink]
    public var items: [WorkItem]

    public init(links: [WorkItemLink] = [], items: [WorkItem] = []) {
        self.links = links
        self.items = items
    }
}

/// Every known item and how they connect. It grows as lists, relations and
/// branches are read; a later read of an item's own links replaces what was
/// known about them.
public struct WorkGraph: Equatable, Sendable {
    public private(set) var items: [WorkItem.ID: WorkItem] = [:]
    public private(set) var parentOf: [WorkItem.ID: WorkItem.ID] = [:]
    private var childrenOf: [WorkItem.ID: [WorkItem.ID]] = [:]
    public private(set) var links: Set<WorkItemLink> = []
    private var linksOf: [WorkItem.ID: Set<WorkItemLink>] = [:]
    /// Items whose own relations, or whole branch, were read, so their
    /// children are all known, closed ones included.
    public private(set) var complete: Set<WorkItem.ID> = []
    /// Items known only from a link to them: a title, a state and a type.
    private var stubs: Set<WorkItem.ID> = []
    private var byNumber: [Int: Set<WorkItem.ID>] = [:]

    public init() {}

    public init(items: [WorkItem]) { insert(items) }

    // MARK: Reading

    /// The item's children, unfinished ones first, then by number.
    public func children(of id: WorkItem.ID) -> [WorkItem.ID] {
        (childrenOf[id] ?? []).sorted { lhs, rhs in
            guard let left = items[lhs], let right = items[rhs] else { return lhs < rhs }
            if left.isOpen != right.isOpen { return left.isOpen }
            return left.number == right.number ? lhs < rhs : left.number < right.number
        }
    }

    public func hasChildren(_ id: WorkItem.ID) -> Bool { !(childrenOf[id] ?? []).isEmpty }

    public func parent(of id: WorkItem.ID) -> WorkItem? { parentOf[id].flatMap { items[$0] } }

    /// The parents above an item, nearest first. A loop ends the walk.
    public func ancestors(of id: WorkItem.ID) -> [WorkItem.ID] {
        var seen: Set<WorkItem.ID> = [id]
        var chain: [WorkItem.ID] = []
        var current = id
        while let next = parentOf[current], seen.insert(next).inserted {
            chain.append(next)
            current = next
        }
        return chain
    }

    /// Everything under an item, nearest level first.
    public func descendants(of id: WorkItem.ID) -> [WorkItem.ID] {
        var seen: Set<WorkItem.ID> = [id]
        var found: [WorkItem.ID] = []
        var level = [id]
        while !level.isEmpty {
            level = level.flatMap { children(of: $0) }.filter { seen.insert($0).inserted }
            found += level
        }
        return found
    }

    /// The top items that have something under them.
    public func roots(among ids: [WorkItem.ID]) -> [WorkItem.ID] {
        var seen = Set<WorkItem.ID>()
        return ids.map { ancestors(of: $0).last ?? $0 }.filter { hasChildren($0) && seen.insert($0).inserted }
    }

    public func links(of id: WorkItem.ID) -> [WorkItemLink] {
        (linksOf[id] ?? []).sorted { ($0.kind.rawValue, $0.from, $0.to) < ($1.kind.rawValue, $1.from, $1.to) }
    }

    /// Unfinished items that have to finish before this one.
    public func blockers(of id: WorkItem.ID) -> [WorkItem] {
        links(of: id).filter { $0.kind == .blocks && $0.to == id }.compactMap { items[$0.from] }.filter(\.isOpen)
    }

    /// Unfinished items waiting for this one.
    public func dependents(of id: WorkItem.ID) -> [WorkItem] {
        links(of: id).filter { $0.kind == .blocks && $0.from == id }.compactMap { items[$0.to] }.filter(\.isOpen)
    }

    /// What to say about an item's children: finished out of all once they
    /// are all known, else how many unfinished ones a list has shown.
    /// `short` leaves out the word, for where the children are drawn anyway.
    public func childSummary(of id: WorkItem.ID, short: Bool = false) -> String? {
        let children = (childrenOf[id] ?? []).compactMap { items[$0] }
        guard !children.isEmpty else { return nil }
        let open = children.filter(\.isOpen).count
        if complete.contains(id) { return "\(children.count - open) of \(children.count) done" }
        if short, open > 0 { return "\(open) open" }
        return open == 0 ? nil : "\(open) open \(open == 1 ? "child" : "children")"
    }

    // MARK: Growing

    /// Adds items as a list holds them, and joins each to the parent it names.
    public mutating func insert(_ added: [WorkItem]) {
        for item in added { store(item.summary, stub: false) }
        // After all are in, so a child read before its parent still joins it.
        for item in added {
            guard let number = item.parentNumber else { continue }
            if let parent = resolve(number, near: item.container) { setParent(parent, of: item.id) }
        }
        // And the other way: a parent read after its children.
        let numbers = Set(added.map(\.number))
        for child in items.values where parentOf[child.id] == nil {
            guard let number = child.parentNumber, numbers.contains(number),
                  let parent = resolve(number, near: child.container) else { continue }
            setParent(parent, of: child.id)
        }
    }

    /// Takes one item's own relations as the truth about its links.
    public mutating func setRelations(_ relations: [WorkRelation], of item: WorkItem,
                                      closedStates: Set<String> = WorkFieldKey.defaultClosedStates) {
        let id = item.id
        store(item.summary, stub: false)
        let closed = Set(closedStates.map { $0.lowercased() })
        for relation in relations where items[relation.reference.id] == nil {
            let state = relation.stateName
            store(WorkItem(container: relation.container, number: relation.number, title: relation.title,
                           isOpen: state.map { !closed.contains($0.lowercased()) } ?? true, stateName: state,
                           url: relation.url ?? "", kind: relation.itemKind), stub: true)
        }
        if let parent = relations.first(where: { $0.kind == .parent })?.reference.id {
            setParent(parent, of: id)
        } else {
            setParent(nil, of: id)
        }
        let children = relations.filter { $0.kind == .child }.map(\.reference.id)
        for old in childrenOf[id] ?? [] where !children.contains(old) { setParent(nil, of: old) }
        for child in children { setParent(id, of: child) }
        for link in linksOf[id] ?? [] { remove(link) }
        for relation in relations {
            switch relation.kind {
            case .predecessor: add(WorkItemLink(kind: .blocks, from: relation.reference.id, to: id))
            case .successor: add(WorkItemLink(kind: .blocks, from: id, to: relation.reference.id))
            case .related, .other: add(WorkItemLink(kind: .related, from: id, to: relation.reference.id))
            case .parent, .child: break
            }
        }
        complete.insert(id)
    }

    /// Takes everything under an item, each naming its parent, as read in one
    /// request. Every item in the branch then has all its children.
    public mutating func setBranch(_ branch: [WorkItem], under id: WorkItem.ID) {
        let known = Set(branch.map(\.id))
        for old in descendants(of: id) where !known.contains(old) { setParent(nil, of: old) }
        insert(branch)
        complete.insert(id)
        complete.formUnion(known)
    }

    /// Replaces what blocks what, as one read across the containers.
    public mutating func setDependencies(_ dependencies: WorkDependencies) {
        for item in dependencies.items where items[item.id] == nil || stubs.contains(item.id) { insert([item]) }
        for link in links where link.kind == .blocks { remove(link) }
        for link in dependencies.links { add(link) }
    }

    private mutating func store(_ item: WorkItem, stub: Bool) {
        if stub { stubs.insert(item.id) } else { stubs.remove(item.id) }
        items[item.id] = item
        byNumber[item.number, default: []].insert(item.id)
    }

    /// The item a parent number names: the one in the same container, or the
    /// only one with that number anywhere.
    private func resolve(_ number: Int, near container: String) -> WorkItem.ID? {
        let local = WorkItemReference(container: container, number: number).id
        if items[local] != nil { return local }
        guard let found = byNumber[number], found.count == 1 else { return nil }
        return found.first
    }

    private mutating func setParent(_ parent: WorkItem.ID?, of child: WorkItem.ID) {
        let old = parentOf[child]
        guard old != parent, parent != child else { return }
        if let old { childrenOf[old]?.removeAll { $0 == child } }
        parentOf[child] = parent
        if let parent { childrenOf[parent, default: []].append(child) }
    }

    private mutating func add(_ link: WorkItemLink) {
        guard link.from != link.to, links.insert(link).inserted else { return }
        linksOf[link.from, default: []].insert(link)
        linksOf[link.to, default: []].insert(link)
    }

    private mutating func remove(_ link: WorkItemLink) {
        links.remove(link)
        linksOf[link.from]?.remove(link)
        linksOf[link.to]?.remove(link)
    }
}

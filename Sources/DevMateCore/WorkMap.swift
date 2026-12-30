import CoreGraphics
import Foundation

/// A laid-out map of how items connect: parents to the left, children to the
/// right, and linked items beside the one the map is about.
///
/// With a focus it opens as one branch: the parents straight above it and its
/// own children. Expanding a parent brings in its other children; expanding
/// any other item brings in what is under it. With no focus it shows every
/// top item that has something under it.
public struct WorkMap: Equatable, Sendable {
    public enum Role: Equatable, Sendable {
        case ancestor, focus, descendant
        /// Not in the tree: it is here because the focus links to it.
        case blocker, dependent, related

        public var linkTitle: String? {
            switch self {
            case .blocker: "Blocked by"
            case .dependent: "Blocks"
            case .related: "Related"
            case .ancestor, .focus, .descendant: nil
            }
        }
    }

    public struct Node: Equatable, Sendable, Identifiable {
        public var item: WorkItem
        public var role: Role
        public var depth: Int
        public var parent: WorkItem.ID?
        /// Children that are known and not shown.
        public var hiddenChildren: Int
        /// False when its children have not been read, so there may be more.
        public var childrenKnown: Bool
        /// True when every known child shows and there is at least one.
        public var isExpanded: Bool
        public var frame: CGRect

        public var id: WorkItem.ID { item.id }
        public var canExpand: Bool { hiddenChildren > 0 || (!childrenKnown && !isExpanded) }
        public var canCollapse: Bool { isExpanded }
    }

    public struct Edge: Hashable, Sendable {
        public enum Kind: Hashable, Sendable { case child, blocks, related }
        public var from: WorkItem.ID
        public var to: WorkItem.ID
        public var kind: Kind
    }

    /// Sizes in points at a zoom of one.
    public struct Metrics: Equatable, Sendable {
        public var nodeWidth: CGFloat = 240
        public var nodeHeight: CGFloat = 54
        public var columnGap: CGFloat = 56
        public var rowGap: CGFloat = 12
        /// Between the top items, and above the linked ones.
        public var groupGap: CGFloat = 28
        public init() {}
    }

    public private(set) var nodes: [Node] = []
    public private(set) var edges: [Edge] = []
    public private(set) var size: CGSize = .zero
    /// True when the map stopped at its limit with more to show.
    public private(set) var truncated = false

    /// The most items one map draws.
    public static let limit = 400

    public func node(_ id: WorkItem.ID?) -> Node? { id.flatMap { id in nodes.first { $0.id == id } } }

    /// `expansion` holds what the person opened or closed; anything else is
    /// closed, apart from the focus.
    public static func build(graph: WorkGraph, focus: WorkItem.ID?, roots: [WorkItem.ID] = [],
                             expansion: [WorkItem.ID: Bool] = [:], showsLinks: Bool = true, limit: Int = limit,
                             metrics: Metrics = Metrics()) -> WorkMap {
        var builder = Builder(graph: graph, focus: focus, expansion: expansion, limit: limit, metrics: metrics)
        if let focus, graph.items[focus] != nil {
            builder.place(chain: graph.ancestors(of: focus).reversed() + [focus], showsLinks: showsLinks)
        } else {
            for root in roots { builder.placeRoot(root) }
        }
        return builder.finish(showsLinks: showsLinks)
    }

    fileprivate struct Builder {
        let graph: WorkGraph
        let focus: WorkItem.ID?
        let expansion: [WorkItem.ID: Bool]
        let limit: Int
        let metrics: Metrics
        var map = WorkMap()
        var placed: [WorkItem.ID: Int] = [:]
        var bottom: CGFloat = 0
        var nextOnBranch: [WorkItem.ID: WorkItem.ID] = [:]
        var showsLinks = false

        mutating func place(chain: [WorkItem.ID], showsLinks: Bool) {
            self.showsLinks = showsLinks
            for (upper, lower) in zip(chain, chain.dropFirst()) { nextOnBranch[upper] = lower }
            if let top = chain.first { _ = place(top, parent: nil, depth: 0) }
        }

        mutating func placeRoot(_ id: WorkItem.ID) {
            if bottom > 0 { bottom += metrics.groupGap - metrics.rowGap }
            _ = place(id, parent: nil, depth: 0)
        }

        private func role(of id: WorkItem.ID) -> Role {
            if id == focus { return .focus }
            return nextOnBranch[id] == nil ? .descendant : .ancestor
        }

        /// Places an item and what shows under it; answers its middle.
        @discardableResult
        mutating func place(_ id: WorkItem.ID, parent: WorkItem.ID?, depth: Int, as linkRole: Role? = nil) -> CGFloat? {
            guard let item = graph.items[id], placed[id] == nil else { return nil }
            guard map.nodes.count < limit else {
                map.truncated = true
                return nil
            }
            let children = graph.children(of: id)
            let open = expansion[id] ?? (id == focus)
            let role = linkRole ?? role(of: id)
            var shown: [WorkItem.ID] = []
            if linkRole != nil { shown = [] }
            else if open { shown = children }
            else if let next = nextOnBranch[id] { shown = [next] }

            let index = map.nodes.count
            placed[id] = index
            map.nodes.append(Node(item: item, role: role, depth: depth, parent: linkRole == nil ? parent : nil,
                                  hiddenChildren: 0, childrenKnown: graph.complete.contains(id), isExpanded: false,
                                  frame: .zero))
            var middles: [CGFloat] = []
            var count = 0
            for child in shown {
                if let middle = place(child, parent: id, depth: depth + 1) {
                    middles.append(middle)
                    map.edges.append(Edge(from: id, to: child, kind: .child))
                    count += 1
                }
            }
            map.nodes[index].hiddenChildren = linkRole == nil ? children.count - count : 0
            map.nodes[index].isExpanded = open && count > 0
            if linkRole != nil { map.nodes[index].childrenKnown = true }
            if id == focus, showsLinks { placeLinks(of: id, depth: depth + 1, middles: &middles) }

            let middle: CGFloat
            if let first = middles.first, let last = middles.last {
                middle = (first + last) / 2
            } else {
                middle = bottom + metrics.nodeHeight / 2
                bottom += metrics.nodeHeight + metrics.rowGap
            }
            map.nodes[index].frame = CGRect(x: CGFloat(depth) * (metrics.nodeWidth + metrics.columnGap),
                                            y: middle - metrics.nodeHeight / 2,
                                            width: metrics.nodeWidth, height: metrics.nodeHeight)
            return middle
        }

        /// The items the focus links to that the tree does not already hold,
        /// under its children.
        private mutating func placeLinks(of id: WorkItem.ID, depth: Int, middles: inout [CGFloat]) {
            let above = Set(graph.ancestors(of: id))
            var pending: [(WorkItem.ID, Role)] = []
            for link in graph.links(of: id) {
                guard let other = link.other(than: id), placed[other] == nil, !above.contains(other) else { continue }
                switch link.kind {
                case .blocks: pending.append((other, link.to == id ? .blocker : .dependent))
                case .related: pending.append((other, .related))
                }
            }
            let order: [Role] = [.blocker, .dependent, .related]
            for role in order {
                for (other, _) in pending.filter({ $0.1 == role }) {
                    if middles.count > 0, middles.count == map.edges.filter({ $0.from == id }).count {
                        bottom += metrics.groupGap - metrics.rowGap
                    }
                    if let middle = place(other, parent: nil, depth: depth, as: role) { middles.append(middle) }
                }
            }
        }

        mutating func finish(showsLinks: Bool) -> WorkMap {
            if showsLinks {
                for link in graph.links.sorted(by: { ($0.from, $0.to, $0.kind.rawValue) < ($1.from, $1.to, $1.kind.rawValue) }) {
                    guard placed[link.from] != nil, placed[link.to] != nil else { continue }
                    map.edges.append(Edge(from: link.from, to: link.to, kind: link.kind == .blocks ? .blocks : .related))
                }
            }
            map.size = CGSize(width: map.nodes.map(\.frame.maxX).max() ?? 0, height: map.nodes.map(\.frame.maxY).max() ?? 0)
            return map
        }
    }

    // MARK: Moving about

    public enum Direction: Sendable { case up, down, left, right }

    /// The item an arrow key goes to: left to the parent, right to the first
    /// child or linked item, up and down within the column.
    public func neighbour(of id: WorkItem.ID?, _ direction: Direction) -> WorkItem.ID? {
        guard let current = node(id) else { return nodes.first { $0.role == .focus }?.id ?? nodes.first?.id }
        let middle = current.frame.midY
        switch direction {
        case .left, .right:
            if direction == .left, let parent = current.parent { return parent }
            let depth = current.depth + (direction == .left ? -1 : 1)
            let column = nodes.filter { $0.depth == depth }
            let own = direction == .right ? column.filter { $0.parent == current.id } : []
            return (own.isEmpty ? column : own).min { abs($0.frame.midY - middle) < abs($1.frame.midY - middle) }?.id
        case .up:
            return nodes.filter { $0.depth == current.depth && $0.frame.midY < middle }.max { $0.frame.midY < $1.frame.midY }?.id
        case .down:
            return nodes.filter { $0.depth == current.depth && $0.frame.midY > middle }.min { $0.frame.midY < $1.frame.midY }?.id
        }
    }
}

/// The arithmetic of zooming a map inside a scrolling view. The map sits
/// centred while it is smaller than the view.
public struct WorkMapViewport: Equatable, Sendable {
    public static let zoomRange: ClosedRange<CGFloat> = 0.2...2.5
    public static let padding: CGFloat = 28

    public static func clamp(_ zoom: CGFloat) -> CGFloat {
        guard zoom.isFinite else { return 1 }
        return min(max(zoom, zoomRange.lowerBound), zoomRange.upperBound)
    }

    /// The scrolled content's size: the map with its margin, or the view.
    public static func contentSize(map: CGSize, view: CGSize, zoom: CGFloat) -> CGSize {
        CGSize(width: max(map.width * zoom + padding * 2, view.width), height: max(map.height * zoom + padding * 2, view.height))
    }

    /// Where the map's top left sits in the content.
    public static func origin(map: CGSize, view: CGSize, zoom: CGFloat) -> CGPoint {
        let content = contentSize(map: map, view: view, zoom: zoom)
        return CGPoint(x: (content.width - map.width * zoom) / 2, y: (content.height - map.height * zoom) / 2)
    }

    /// The largest zoom, up to actual size, that shows the whole map.
    public static func fit(map: CGSize, view: CGSize) -> CGFloat {
        guard map.width > 0, map.height > 0, view.width > padding * 2, view.height > padding * 2 else { return 1 }
        return clamp(min((view.width - padding * 2) / map.width, (view.height - padding * 2) / map.height, 1))
    }

    /// The scroll position after a zoom that keeps the point of the map under
    /// `anchor`, a place in the view, where it is.
    public static func offset(keeping anchor: CGPoint, from old: CGFloat, to new: CGFloat, offset: CGPoint, map: CGSize,
                              view: CGSize) -> CGPoint {
        let before = origin(map: map, view: view, zoom: old), after = origin(map: map, view: view, zoom: new)
        let point = CGPoint(x: (offset.x + anchor.x - before.x) / old, y: (offset.y + anchor.y - before.y) / old)
        return clampOffset(CGPoint(x: point.x * new + after.x - anchor.x, y: point.y * new + after.y - anchor.y),
                           map: map, view: view, zoom: new)
    }

    /// The scroll position that puts a point of the map in the middle.
    public static func offset(centring point: CGPoint, map: CGSize, view: CGSize, zoom: CGFloat) -> CGPoint {
        let origin = origin(map: map, view: view, zoom: zoom)
        return clampOffset(CGPoint(x: point.x * zoom + origin.x - view.width / 2,
                                   y: point.y * zoom + origin.y - view.height / 2), map: map, view: view, zoom: zoom)
    }

    static func clampOffset(_ offset: CGPoint, map: CGSize, view: CGSize, zoom: CGFloat) -> CGPoint {
        let content = contentSize(map: map, view: view, zoom: zoom)
        return CGPoint(x: min(max(offset.x, 0), max(content.width - view.width, 0)),
                       y: min(max(offset.y, 0), max(content.height - view.height, 0)))
    }
}

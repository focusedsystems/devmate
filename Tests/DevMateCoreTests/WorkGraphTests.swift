import CoreGraphics
import Foundation
import Testing
@testable import DevMateCore

private func item(_ number: Int, parent: Int? = nil, open: Bool = true, in container: String = "alpha") -> WorkItem {
    WorkItem(container: container, number: number, title: "Item \(number)", isOpen: open, stateName: open ? "Active" : "Closed",
             url: "https://example.org/\(number)", parentNumber: parent)
}

private func relation(_ kind: WorkRelation.Kind, _ number: Int, state: String = "Active") -> WorkRelation {
    WorkRelation(kind: kind, container: "alpha", number: number, title: "Item \(number)", stateName: state, itemKind: nil, url: nil)
}

@Suite("Work graph")
struct WorkGraphTests {
    @Test func itemsJoinTheirParentsInAnyOrder() {
        var graph = WorkGraph(items: [item(3, parent: 2), item(2, parent: 1)])
        #expect(graph.ancestors(of: "alpha#3") == ["alpha#2"])
        graph.insert([item(1)])
        #expect(graph.ancestors(of: "alpha#3") == ["alpha#2", "alpha#1"])
        #expect(graph.descendants(of: "alpha#1") == ["alpha#2", "alpha#3"])
        #expect(graph.roots(among: ["alpha#3", "alpha#2"]) == ["alpha#1"])
    }

    @Test func aParentInAnotherContainerIsFoundOnlyWhenItsNumberIsUnique() {
        #expect(WorkGraph(items: [item(1, in: "beta"), item(2, parent: 1)]).parent(of: "alpha#2")?.id == "beta#1")
        let unsure = WorkGraph(items: [item(1, in: "beta"), item(1, in: "gamma"), item(2, parent: 1)])
        #expect(unsure.parent(of: "alpha#2") == nil)
    }

    @Test func aLoopOfParentsEnds() {
        let graph = WorkGraph(items: [item(1, parent: 2), item(2, parent: 1)])
        #expect(graph.ancestors(of: "alpha#1") == ["alpha#2"])
        #expect(graph.descendants(of: "alpha#1") == ["alpha#2"])
    }

    @Test func childrenCountAsDoneOnlyOnceTheyAreAllKnown() {
        var graph = WorkGraph(items: [item(1), item(2, parent: 1), item(3, parent: 1)])
        #expect(graph.childSummary(of: "alpha#1") == "2 open children")
        graph.setBranch([item(2, parent: 1), item(3, parent: 1), item(4, parent: 1, open: false)], under: "alpha#1")
        #expect(graph.childSummary(of: "alpha#1") == "1 of 3 done")
        #expect(graph.childSummary(of: "alpha#2") == nil)
        #expect(graph.children(of: "alpha#1") == ["alpha#2", "alpha#3", "alpha#4"])
    }

    @Test func relationsReplaceWhatWasKnown() {
        var graph = WorkGraph(items: [item(1), item(2, parent: 1), item(3)])
        graph.setRelations([relation(.child, 5), relation(.predecessor, 3), relation(.successor, 6), relation(.related, 7)],
                           of: item(1))
        #expect(graph.children(of: "alpha#1") == ["alpha#5"])
        #expect(graph.parent(of: "alpha#2") == nil)
        #expect(graph.blockers(of: "alpha#1").map(\.number) == [3])
        #expect(graph.dependents(of: "alpha#1").map(\.number) == [6])
        #expect(graph.dependents(of: "alpha#3").map(\.number) == [1])
        graph.setRelations([relation(.predecessor, 3)], of: item(1))
        #expect(graph.links(of: "alpha#1").count == 1)
        #expect(graph.links(of: "alpha#7").isEmpty)
    }

    @Test func aFinishedItemBlocksNothing() {
        var graph = WorkGraph(items: [item(1)])
        graph.setRelations([relation(.predecessor, 3, state: "Closed")], of: item(1))
        #expect(graph.blockers(of: "alpha#1").isEmpty)
        #expect(graph.links(of: "alpha#1").count == 1)
    }
}

@Suite("Work map")
struct WorkMapTests {
    /// 1 > (2 > (4 > 6, 5), 3)
    private var graph: WorkGraph {
        var graph = WorkGraph(items: [item(1)])
        graph.setBranch([item(2, parent: 1), item(3, parent: 1), item(4, parent: 2), item(5, parent: 2), item(6, parent: 4)],
                        under: "alpha#1")
        return graph
    }

    private func numbers(_ map: WorkMap) -> [Int] { map.nodes.map(\.item.number).sorted() }

    @Test func itOpensOnOneBranchUpAndDown() {
        let map = WorkMap.build(graph: graph, focus: "alpha#2")
        #expect(numbers(map) == [1, 2, 4, 5])
        #expect(map.node("alpha#1")?.hiddenChildren == 1)
        #expect(map.node("alpha#1")?.role == .ancestor)
        #expect(map.node("alpha#2")?.isExpanded == true)
        #expect(map.node("alpha#4")?.hiddenChildren == 1)
        #expect(map.node("alpha#5")?.canExpand == false)
    }

    @Test func expandingShowsSiblingsAndGrandchildren() {
        let map = WorkMap.build(graph: graph, focus: "alpha#2", expansion: ["alpha#1": true, "alpha#4": true])
        #expect(numbers(map) == [1, 2, 3, 4, 5, 6])
        let closed = WorkMap.build(graph: graph, focus: "alpha#2", expansion: ["alpha#2": false])
        #expect(numbers(closed) == [1, 2])
    }

    @Test func nothingOverlapsAndParentsSitLeftOfTheirChildren() {
        let map = WorkMap.build(graph: graph, focus: "alpha#2", expansion: ["alpha#1": true, "alpha#4": true])
        for (index, node) in map.nodes.enumerated() {
            for other in map.nodes.dropFirst(index + 1) { #expect(!node.frame.intersects(other.frame)) }
            if let parent = map.node(node.parent) { #expect(parent.frame.maxX < node.frame.minX) }
            #expect(CGRect(origin: .zero, size: map.size).contains(node.frame))
        }
    }

    @Test func linkedItemsSitBesideTheFocus() {
        var graph = graph
        graph.setDependencies(WorkDependencies(links: [WorkItemLink(kind: .blocks, from: "alpha#9", to: "alpha#5"),
                                                       WorkItemLink(kind: .blocks, from: "alpha#4", to: "alpha#5")],
                                               items: [item(9)]))
        let map = WorkMap.build(graph: graph, focus: "alpha#5")
        #expect(map.node("alpha#9")?.role == .blocker)
        #expect(map.edges.contains { $0.from == "alpha#9" && $0.to == "alpha#5" && $0.kind == .blocks })
        #expect(WorkMap.build(graph: graph, focus: "alpha#5", showsLinks: false).node("alpha#9") == nil)
        let overlaps = map.nodes.enumerated().contains { index, node in
            map.nodes.dropFirst(index + 1).contains { $0.frame.intersects(node.frame) }
        }
        #expect(!overlaps)
    }

    @Test func itStopsAtItsLimit() {
        var graph = WorkGraph(items: [item(1)])
        graph.setBranch((2...600).map { item($0, parent: 1) }, under: "alpha#1")
        let map = WorkMap.build(graph: graph, focus: "alpha#1")
        #expect(map.nodes.count == WorkMap.limit)
        #expect(map.truncated)
        #expect(map.node("alpha#1")?.hiddenChildren == 200)
    }

    @Test func theOverviewShowsEachTopItemClosed() {
        let map = WorkMap.build(graph: graph, focus: nil, roots: ["alpha#1"])
        #expect(numbers(map) == [1])
        #expect(map.node("alpha#1")?.hiddenChildren == 2)
    }

    @Test func arrowsWalkTheTree() {
        let map = WorkMap.build(graph: graph, focus: "alpha#2")
        #expect(map.neighbour(of: "alpha#2", .left) == "alpha#1")
        #expect(map.neighbour(of: "alpha#1", .right) == "alpha#2")
        #expect(map.neighbour(of: "alpha#4", .down) == "alpha#5")
        #expect(map.neighbour(of: "alpha#5", .down) == nil)
        #expect(map.neighbour(of: nil, .up) == "alpha#2")
    }

    @Test func zoomingKeepsThePointUnderThePointer() {
        let map = CGSize(width: 4000, height: 3000), view = CGSize(width: 800, height: 600)
        let anchor = CGPoint(x: 300, y: 200), offset = CGPoint(x: 900, y: 700)
        let new = WorkMapViewport.offset(keeping: anchor, from: 1, to: 2, offset: offset, map: map, view: view)
        let before = CGPoint(x: offset.x + anchor.x - 28, y: offset.y + anchor.y - 28)
        #expect(abs((new.x + anchor.x - 28) / 2 - before.x) < 0.01)
        #expect(abs((new.y + anchor.y - 28) / 2 - before.y) < 0.01)
        #expect(WorkMapViewport.clamp(.nan) == 1)
        #expect(WorkMapViewport.clamp(9) == 2.5)
        #expect(WorkMapViewport.fit(map: map, view: view) < 0.2 + 0.01)
        #expect(WorkMapViewport.fit(map: CGSize(width: 100, height: 100), view: view) == 1)
    }
}

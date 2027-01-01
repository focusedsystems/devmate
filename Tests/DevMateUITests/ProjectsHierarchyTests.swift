import AppKit
import DevMateCore
import SwiftUI
import XCTest
@testable import DevMateUI

private struct TreeHost: ProjectsProvider {
    let listed: [WorkItem]
    /// Items no list returns, such as closed parents.
    var hidden: [WorkItem] = []

    var vocabulary: ProjectsVocabulary { .generic }
    var features: ProjectFeatures { [.tags, .people, .fields, .assignedItems] }
    func items(in container: String) async throws -> [WorkItem] { listed.filter { $0.container == container } }
    func assignedItems() async throws -> [WorkItem] { listed.filter { !$0.people.isEmpty } }
    func item(container: String, number: Int) async throws -> WorkItem {
        guard let found = (listed + hidden).first(where: { $0.number == number }) else { throw ProjectsProviderError("No such item.") }
        return found
    }
}

@MainActor
final class ProjectsHierarchyTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "devmate.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func item(_ number: Int, _ kind: String, parent: Int? = nil, mine: Bool = true, open: Bool = true, daysAgo: Double = 0) -> WorkItem {
        WorkItem(container: "alpha", number: number, title: "\(kind) \(number)", isOpen: open, stateName: open ? "Active" : "Closed",
                 people: mine ? [WorkPerson(id: "me")] : [], updatedAt: Date(timeIntervalSinceNow: -daysAgo * 86_400), kind: kind,
                 parentNumber: parent)
    }

    /// Two initiatives, one of them closed and in no list, and a loose task.
    private var listed: [WorkItem] {
        [item(1, "Initiative", daysAgo: 9), item(10, "Workstream", parent: 1, daysAgo: 8), item(11, "Workstream", parent: 1, daysAgo: 2),
         item(100, "Deliverable", parent: 10, mine: false, daysAgo: 7), item(1000, "Task", parent: 100, daysAgo: 6),
         item(1001, "Task", parent: 100, daysAgo: 1), item(20, "Task", parent: 2, daysAgo: 3), item(30, "Task", daysAgo: 0)]
    }
    private var hidden: [WorkItem] { [item(2, "Initiative", open: false, daysAgo: 20)] }

    private func open() async -> ProjectsModel {
        let model = ProjectsModel(provider: TreeHost(listed: listed, hidden: hidden),
                                  configuration: ProjectsConfiguration(containers: ["alpha"], rollupType: "Initiative"), defaults: defaults)
        model.setPersonForTesting("me")
        model.load(force: true)
        for _ in 0..<1000 where model.isLoading || !model.assignedLoaded || model.graph.items["alpha#2"] == nil {
            try? await Task.sleep(for: .milliseconds(5))
        }
        model.sort = WorkItemSort(column: .updated, ascending: false)
        return model
    }

    private func drawn(_ model: ProjectsModel) -> [String] {
        model.listRows.map { String(repeating: "-", count: $0.depth) + "\($0.item.number)" + ($0.isContext ? "?" : "") }
    }

    func testMineIsATreeWithEveryItemInItsPlace() async {
        let model = await open()
        model.mode = .mine
        XCTAssertTrue(model.showsHierarchy)
        XCTAssertEqual(drawn(model), ["1", "-11", "-10", "2?", "-20", "30"], "one level open, and loose items last")
        model.expandHierarchy(true)
        // 100 is someone else's and 2 is closed: both only hold a place.
        XCTAssertEqual(drawn(model), ["1", "-11", "-10", "--100?", "---1001", "---1000", "2?", "-20", "30"])
        XCTAssertEqual(model.openBelow["alpha#1"], 5)
        XCTAssertEqual(model.listRows.first { $0.item.number == 1000 }?.continues, [false, false, false])
        XCTAssertEqual(model.listRows.first { $0.item.number == 1001 }?.continues, [false, false, true])
        XCTAssertEqual(model.listRows.first { $0.item.number == 11 }?.continues, [true])
        model.sort = WorkItemSort(column: .number, ascending: true)
        XCTAssertEqual(drawn(model), ["1", "-10", "--100?", "---1000", "---1001", "-11", "2?", "-20", "30"], "siblings sort inside their parent")
        model.expandHierarchy(false)
        XCTAssertEqual(drawn(model), ["1", "2?", "30"])
    }

    func testAClosedParentGivesItsWorkAnInitiative() async {
        let model = await open()
        model.mode = .mine
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: model.rollupCounts.map { ($0.label, $0.count) }),
                       ["Initiative 1": 5, "Initiative 2": 1, "Unassigned": 1])
    }

    func testAChosenInitiativeOpensTwoLevelsAndAStyleIsRemembered() async {
        let model = await open()
        model.mode = .recent
        XCTAssertEqual(model.listStyle, .list)
        model.query.rollup = "Initiative 1"
        XCTAssertEqual(model.listStyle, .hierarchy, "narrowed to one initiative")
        XCTAssertEqual(drawn(model), ["1", "-11", "-10", "--100"])
        model.setExpanded("alpha#10", false)
        model.listStyle = .list
        XCTAssertEqual(model.listRows.count, 6)
        model.mode = .mine
        XCTAssertEqual(model.listStyle, .hierarchy, "each view has its own")
        let again = ProjectsModel(provider: TreeHost(listed: []), configuration: ProjectsConfiguration(containers: ["alpha"]), defaults: defaults)
        XCTAssertEqual(again.listStyles, model.listStyles)
        XCTAssertEqual(again.outlineExpansion, model.outlineExpansion)
    }

    func testASearchOpensEveryLevelAndForgetsThat() async {
        let model = await open()
        model.mode = .mine
        model.query.search = "Task 1000"
        XCTAssertEqual(drawn(model), ["1?", "-10?", "--100?", "---1000"])
        model.setExpanded("alpha#10", false)
        XCTAssertEqual(drawn(model), ["1?", "-10?"])
        model.query.search = ""
        XCTAssertEqual(drawn(model), ["1", "-11", "-10", "2?", "-20", "30"])
    }

    func testArrowsWalkTheTree() async {
        let model = await open()
        model.mode = .mine
        model.selectedItemID = "alpha#10"
        XCTAssertTrue(model.moveInHierarchy(right: true))
        XCTAssertEqual(drawn(model), ["1", "-11", "-10", "--100?", "2?", "-20", "30"])
        XCTAssertTrue(model.moveInHierarchy(right: true))
        XCTAssertEqual(model.selectedItemID, "alpha#100")
        XCTAssertTrue(model.moveInHierarchy(right: false))
        XCTAssertEqual(model.selectedItemID, "alpha#10")
        XCTAssertTrue(model.moveInHierarchy(right: false))
        XCTAssertTrue(model.moveInHierarchy(right: false))
        XCTAssertEqual(model.selectedItemID, "alpha#1")
        model.selectedItemID = "alpha#30"
        XCTAssertFalse(model.moveInHierarchy(right: false))
        // Closing over the selection moves it to what was closed.
        model.setExpanded("alpha#1", true, deep: true)
        model.selectedItemID = "alpha#1000"
        model.setExpanded("alpha#10", false)
        XCTAssertEqual(model.selectedItemID, "alpha#10")
        // Selecting from elsewhere opens what is over it.
        model.selectedItemID = "alpha#1001"
        model.revealInHierarchy("alpha#1001")
        XCTAssertTrue(drawn(model).contains("---1001"))
    }

    func testALoopOfParentsLosesNothing() {
        let items = [item(1, "Task", parent: 2), item(2, "Task", parent: 1), item(3, "Task", parent: 1)]
        let rows = WorkOutline.rows(items, graph: WorkGraph(items: items), sort: { $0.sorted { $0.number < $1.number } }, isExpanded: { _, _ in true })
        XCTAssertEqual(Set(rows.map(\.item.number)), [1, 2, 3])
        XCTAssertEqual(rows.count, 3)
    }

    /// The real list, in a window that is never shown: the arrow keys have to
    /// reach the tree, not stop at the list.
    func testArrowKeysReachTheList() async throws {
        let model = await open()
        model.mode = .mine
        model.selectedItemID = "alpha#10"
        let size = NSSize(width: 420, height: 600)
        let host = NSHostingView(rootView: WorkItemList(model: model) { EmptyView() }.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        func settle() async {
            for _ in 0..<10 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
        }
        func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        await settle()
        let list = try XCTUnwrap(table(in: host))
        XCTAssertTrue(window.makeFirstResponder(list))
        await settle()
        let arrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, characters: arrow,
                                                   charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: 124))
        window.sendEvent(event)
        await settle()
        XCTAssertTrue(drawn(model).contains("--100?"), "the right arrow opened the row")
    }
}

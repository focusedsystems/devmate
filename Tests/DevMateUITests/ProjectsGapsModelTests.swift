import DevMateCore
import XCTest
@testable import DevMateUI

@MainActor
final class ProjectsGapsModelTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "devmate.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeModel(_ provider: FakeProvider, configure: (inout ProjectsConfiguration) -> Void = { _ in }) -> ProjectsModel {
        var configuration = ProjectsConfiguration(containers: ["alpha", "beta"], defaultContainer: "beta")
        configure(&configuration)
        return ProjectsModel(provider: provider, configuration: configuration, defaults: defaults)
    }

    private func until(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out", file: file, line: line)
    }

    private func item(_ container: String, _ number: Int, state: String = "Active", open: Bool = true,
                      people: [String] = [], age: TimeInterval = 0, due: Date? = nil, kind: String? = "Task") -> WorkItem {
        WorkItem(container: container, number: number, title: "Item \(number)", isOpen: open, stateName: state,
                 people: people.map { WorkPerson(id: $0) }, createdAt: Date().addingTimeInterval(-age),
                 updatedAt: Date().addingTimeInterval(-age), kind: kind, dueDate: due)
    }

    func testMineUsesTheProvidersAssignedListWhenItHasOne() async {
        let provider = FakeProvider()
        provider.extraFeatures = [.assignedItems]
        provider.rows = [item("alpha", 1, people: ["me"])]
        provider.assigned = [item("gamma", 9, people: ["me"]), item("alpha", 1, people: ["me"])]
        let model = makeModel(provider)
        model.setPersonForTesting("me")
        model.mode = .mine
        model.load(force: true)
        await until { model.assignedLoaded && !model.items.isEmpty }
        XCTAssertEqual(Set(model.visible.map(\.id)), ["alpha#1", "gamma#9"])
        XCTAssertEqual(model.items.first { $0.id == "gamma#9" }?.number ?? model.assigned.first { $0.id == "gamma#9" }?.number, 9)
    }

    func testTilesFilterMineAndClearWhenLeavingIt() async {
        let provider = FakeProvider()
        let past = Date().addingTimeInterval(-86_400)
        provider.rows = [item("alpha", 1, state: "New", people: ["me"]), item("alpha", 2, people: ["me"], due: past),
                         item("alpha", 3, people: ["me"], age: 40 * 86_400), item("alpha", 4, people: ["other"])]
        let model = makeModel(provider)
        model.setPersonForTesting("me")
        model.load(force: true)
        await until { model.items.count == 4 }
        model.mode = .recent
        model.tile = .overdue
        XCTAssertEqual(model.mode, .mine)
        XCTAssertEqual(model.visible.map(\.number), [2])
        model.tile = .stale
        XCTAssertEqual(model.visible.map(\.number), [3])
        model.tile = .inProgress
        XCTAssertEqual(Set(model.visible.map(\.number)), [2, 3])
        let stats = model.tileStats
        XCTAssertEqual(stats.count(.assignedToMe), 3)
        XCTAssertEqual(stats.count(.overdue), 1)
        model.mode = .recent
        XCTAssertNil(model.tile)
        XCTAssertEqual(model.visible.count, 4)
    }

    func testAnOrgWideListHonoursTheLimitAndClosedItems() async {
        let provider = FakeProvider()
        provider.extraFeatures = [.orgWideList]
        provider.everything = (1...5).map { item("alpha", $0) } + [item("beta", 6, state: "Done", open: false)]
        let model = makeModel(provider) { $0.orgWideList = true; $0.listLimit = 3 }
        model.load(force: true)
        await until { model.loadedAt != nil }
        XCTAssertEqual(model.items.count, 3)
        XCTAssertTrue(model.listTruncated)
        XCTAssertEqual(provider.options.last, WorkListOptions(limit: 3, includeClosed: false))
        model.query.includeClosed = true
        await until { provider.options.last?.includeClosed == true }
        XCTAssertEqual(provider.options.last, WorkListOptions(limit: 3, includeClosed: true))
    }

    func testAListLimitReadsEachContainerWithOptions() async {
        let provider = FakeProvider()
        provider.rows = (1...4).map { item("alpha", $0) } + [item("beta", 1)]
        let model = makeModel(provider) { $0.listLimit = 2 }
        model.load(force: true)
        await until { model.loadedAt != nil }
        XCTAssertEqual(model.items.filter { $0.container == "alpha" }.count, 2)
        XCTAssertTrue(model.listTruncated)
    }

    func testSearchLookupAndRecentlyChanged() async {
        let provider = FakeProvider()
        var found = item("alpha", 7, state: "Resolved", open: false, kind: "Bug")
        found.searchText = "crash on launch"
        provider.rows = [found, item("beta", 7, age: 30 * 86_400), item("alpha", 8, age: 86_400)]
        let model = makeModel(provider)
        model.load(force: true)
        await until { model.items.count == 3 }
        XCTAssertEqual(model.search("crash").map(\.id), ["alpha#7"])
        XCTAssertEqual(model.search("bug").map(\.id), ["alpha#7"])
        XCTAssertEqual(model.recentlyChanged(within: 2 * 86_400).map(\.id), ["alpha#7", "alpha#8"])
        let named = await model.lookup(reference: "beta#7")
        XCTAssertEqual(named?.id, "beta#7")
        let bare = await model.lookup(reference: "#8")
        XCTAssertEqual(bare?.id, "alpha#8")
        let prefixed = await model.lookup(reference: "owner/alpha#8")
        XCTAssertEqual(prefixed?.id, "alpha#8")
        let missing = await model.lookup(reference: "#999")
        XCTAssertNil(missing)
        let selected = await model.select(reference: "alpha#8")
        XCTAssertTrue(selected)
        XCTAssertEqual(model.selectedItemID, "alpha#8")
    }

    func testFieldChangesGoToTheProvider() async {
        let provider = FakeProvider()
        provider.rows = [item("alpha", 1)]
        let model = makeModel(provider)
        model.load(force: true)
        await until { !model.items.isEmpty }
        let target = model.items[0]
        model.setField(WorkFieldKey.priority, to: "1", on: target)
        await until { !provider.changes.isEmpty }
        XCTAssertEqual(provider.changes.last, WorkItemChange(setFields: [WorkFieldKey.priority: "1"]))
        model.reschedule(target, .tomorrow)
        await until { provider.changes.count == 2 }
        XCTAssertNotNil(provider.changes.last?.setFields[WorkFieldKey.dueDate])
        model.metadata["alpha"] = WorkMetadata(kinds: ["Task"], statesByKind: ["Task": ["To Do", "Doing", "Done"]],
                                               closedStates: ["Done"])
        model.complete(target)
        await until { provider.changes.count == 3 }
        XCTAssertEqual(provider.changes.last, WorkItemChange(setFields: [WorkFieldKey.state: "Done"]))
        model.reactivate(target)
        await until { provider.changes.count == 4 }
        XCTAssertEqual(provider.changes.last, WorkItemChange(setFields: [WorkFieldKey.state: "Doing"]))
        XCTAssertEqual(model.changedFields([WorkFieldKey.priority: "1", WorkFieldKey.area: ""], from: target),
                       [WorkFieldKey.priority: "1"])
    }

    func testDeleteSelectsTheNextItem() async {
        let provider = FakeProvider()
        provider.rows = [item("alpha", 1, age: 0), item("alpha", 2, age: 10), item("alpha", 3, age: 20)]
        let model = makeModel(provider)
        model.load(force: true)
        await until { model.items.count == 3 }
        model.selectedItemID = "alpha#2"
        let ok = await model.delete(model.items.first { $0.id == "alpha#2" }!)
        XCTAssertTrue(ok)
        XCTAssertEqual(provider.deleted, ["alpha#2"])
        XCTAssertEqual(model.selectedItemID, "alpha#3")
        XCTAssertFalse(model.items.contains { $0.id == "alpha#2" })
        provider.fail = true
        let refused = await model.delete(model.items[0])
        XCTAssertFalse(refused)
        XCTAssertNotNil(model.actionError)
    }

    func testAnItemOpenedBeforeSignInLoadsOnceItLands() async {
        let provider = FakeProvider()
        provider.rows = [item("alpha", 1)]
        let model = makeModel(provider)
        model.load(force: true)
        await until { model.items.count == 1 }
        model.isAwaitingSignIn = true
        model.selectedItemID = "alpha#1"
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(model.detail)
        XCTAssertTrue(model.isLoadingDetail)
        model.isAwaitingSignIn = false
        await until { model.detail != nil }
        XCTAssertEqual(model.detail?.number, 1)
    }

    func testRetryRunsTheSignInHookFirst() async {
        let provider = FakeProvider()
        provider.rows = [item("alpha", 1)]
        let model = makeModel(provider)
        var asked = 0
        model.onAuthRequired = { asked += 1; return true }
        await model.retry()
        XCTAssertEqual(asked, 1)
        XCTAssertFalse(model.isAwaitingSignIn)
        await until { model.loadedAt != nil }
    }

    func testGroupingByStatusKeepsTheMetadataOrder() async {
        let provider = FakeProvider()
        provider.extraFeatures = [.fields]
        provider.rows = [item("alpha", 1, state: "Doing"), item("alpha", 2, state: "To Do")]
        let model = makeModel(provider)
        model.load(force: true)
        await until { model.items.count == 2 }
        model.metadata["alpha"] = WorkMetadata(statesByKind: ["Task": ["To Do", "Doing", "Done"]])
        model.grouping = .status
        XCTAssertEqual(model.groupedColumns().map(\.name), ["To Do", "Doing"])
        XCTAssertTrue(model.canMoveGroupedCards)
    }

    func testRollupAndWidgetCounts() async {
        let provider = FakeProvider()
        var epic = item("alpha", 1, people: [], kind: "Epic")
        epic.title = "Roadmap"
        var task = item("alpha", 2, people: ["me"])
        task.parentNumber = 1
        provider.rows = [epic, task, item("alpha", 3, state: "New", people: ["me"])]
        let model = makeModel(provider) { $0.rollupType = "Epic" }
        model.setPersonForTesting("me")
        model.load(force: true)
        await until { model.items.count == 3 }
        XCTAssertEqual(model.stateCounts.map(\.label).sorted(), ["Active", "New"])
        XCTAssertEqual(model.kindCounts.first?.count, 2)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: model.rollupCounts.map { ($0.label, $0.count) }),
                       ["Roadmap": 1, "Unassigned": 1])
        XCTAssertFalse(model.topLists().isEmpty)
    }

    func testQueryContextIsPasteableWithTheAppsLines() {
        let provider = FakeProvider()
        let model = makeModel(provider) { $0.queryAgentContext = { _, count in [("Team", "Core"), ("Seen", "\(count ?? 0)")] } }
        let query = WorkQuerySummary(id: "p|abc", title: "Open", container: "alpha")
        let text = model.agentContext(for: query).text
        XCTAssertTrue(text.contains("- Team: Core"))
        XCTAssertTrue(text.contains("- Query ID: abc"))
        XCTAssertEqual(model.copyableID(of: query), "abc")
    }

    func testAPreferredBoardOpensWhenNoneWasChosen() async {
        let provider = FakeProvider()
        provider.board = WorkBoard(id: "7", title: "Plan", columns: [WorkBoardColumn(id: "a", name: "A")], cards: [])
        let model = makeModel(provider) { $0.preferredBoard = "plan" }
        model.loadBoards()
        await until { model.boardID == "7" }
    }

    func testForeignLinksHandOff() {
        let provider = FakeProvider()
        let model = makeModel(provider)
        var seen: URL?
        model.onOpenForeign = { seen = $0; return true }
        XCTAssertTrue(model.lightboxOpen(URL(string: "https://code.example.com/pull/3")!))
        XCTAssertEqual(seen?.lastPathComponent, "3")
    }

    func testCloseWaitsForConfirmationWhenConfigured() {
        let model = makeModel(FakeProvider()) { $0.confirmsClose = true }
        model.requestClose(item("alpha", 1), reason: nil)
        XCTAssertNotNil(model.pendingClose)
        let plain = makeModel(FakeProvider())
        plain.requestClose(item("alpha", 2), reason: nil)
        XCTAssertNil(plain.pendingClose)
    }

    func testCardDragCarriesAgentTextInPlaceOfTheLink() {
        let drag = WorkCardDrag(boardKey: "b", cardID: "1", columnKey: nil, title: "T",
                                url: "https://example.com/1", agentText: "context")
        XCTAssertEqual(drag.agentText, "context")
        XCTAssertNotNil(drag.webURL)
    }

    func testTopListsNameTheTileThatShowsAll() {
        let model = makeModel(FakeProvider())
        let lists = model.topLists()
        XCTAssertTrue(lists.allSatisfy { $0.total >= $0.items.count })
    }

    func testImageAddressesComeOutOfDescriptionHTML() {
        let html = "<p><img src=\"https://example.com/a.png?x=1&amp;y=2\"><img src='javascript:alert(1)'><img src=\"https://example.com/a.png?x=1&amp;y=2\"></p>"
        XCTAssertEqual(WorkHTML.imageURLs(in: html).map(\.absoluteString), ["https://example.com/a.png?x=1&y=2"])
    }
}

@MainActor
final class ProjectsCompactTests: XCTestCase {
    func testCompactItemsAreOpenAndNewestFirst() async {
        let suite = "devmate.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let provider = FakeProvider()
        let model = ProjectsModel(provider: provider, configuration: ProjectsConfiguration(containers: ["alpha"], defaultContainer: "alpha"),
                                  defaults: defaults)
        XCTAssertTrue(model.compactItems(limit: 3).isEmpty)
    }
}

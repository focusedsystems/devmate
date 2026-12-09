import DevMateCore
import XCTest
@testable import DevMateUI

@MainActor
final class BoardGroupingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "devmate.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func item(_ number: Int, state: String = "Todo", priority: Int? = nil, area: String? = nil,
                      people: [String] = [], plan: WorkPlan? = nil) -> WorkItem {
        var value = WorkItem(container: "alpha", number: number, title: "Item \(number)",
                             people: people.map { WorkPerson(id: $0) }, plan: plan, url: "https://example.com/\(number)")
        value.stateName = state
        value.priority = priority
        value.area = area
        return value
    }

    private func card(_ item: WorkItem, column: String = "todo") -> WorkBoardCard {
        WorkBoardCard(id: "c\(item.number)", title: item.title, columnID: column, itemID: item.id, item: item)
    }

    private func lanes(_ grouping: BoardGrouping, _ items: [WorkItem], stateOrder: [String] = []) -> [BoardLane] {
        grouping.lanes(for: items.map { card($0) }, item: { $0.item }, stateOrder: stateOrder)
    }

    // MARK: Configuration

    func testAnAppSeesColumnsAloneUnlessItAsksForMore() {
        let configuration = ProjectsConfiguration(containers: ["alpha"])
        XCTAssertEqual(configuration.boardGroupings, [.columns])
        let model = ProjectsModel(provider: FakeProvider(), configuration: configuration, defaults: defaults)
        model.boardID = "7"
        XCTAssertFalse(model.offersBoardGrouping)
        XCTAssertEqual(model.boardGrouping, .columns)
    }

    func testTheBuiltInsCoverTheCommonFields() {
        XCTAssertEqual(BoardGrouping.builtIn.map(\.title),
                       ["Columns", "State", "Area", "Iteration", "Type", "Priority", "Assigned"])
        XCTAssertEqual(BoardGrouping.kind.source, .field(WorkFieldKey.kind))
        XCTAssertEqual(BoardGrouping.assigned.source, .people)
    }

    func testTheChoiceIsSavedPerBoard() {
        var configuration = ProjectsConfiguration(containers: ["alpha"])
        configuration.boardGroupings = BoardGrouping.builtIn
        let model = ProjectsModel(provider: FakeProvider(), configuration: configuration, defaults: defaults)
        model.boardID = "7"
        XCTAssertTrue(model.offersBoardGrouping)
        model.setBoardGrouping(.priority)
        model.boardID = "8"
        XCTAssertEqual(model.boardGrouping, .columns)
        let again = ProjectsModel(provider: FakeProvider(), configuration: configuration, defaults: defaults)
        again.boardID = "7"
        XCTAssertEqual(again.boardGrouping, .priority)
        XCTAssertEqual(defaults.string(forKey: "projects.boardGroup.7"), "priority")
    }

    func testASavedGroupingTheAppNoLongerOffersFallsBackToColumns() {
        defaults.set("area", forKey: "projects.boardGroup.7")
        var configuration = ProjectsConfiguration(containers: ["alpha"])
        configuration.boardGroupings = [.columns, .state]
        let model = ProjectsModel(provider: FakeProvider(), configuration: configuration, defaults: defaults)
        model.boardID = "7"
        XCTAssertEqual(model.boardGrouping, .columns)
    }

    // MARK: Lanes

    func testPriorityLanesAreNumericAndNoneIsLast() {
        let result = lanes(.priority, [item(1, priority: 10), item(2, priority: 2), item(3), item(4, priority: 2)])
        XCTAssertEqual(result.map(\.name), ["Priority 2", "Priority 10", "None"])
        XCTAssertEqual(result[0].cards.map(\.id), ["c2", "c4"])
        XCTAssertNil(result[2].key)
    }

    func testStateLanesFollowTheOrderGivenThenTheRestAlphabetically() {
        let items = [item(1, state: "Done"), item(2, state: "Zeta"), item(3, state: "Todo"), item(4, state: "Alpha")]
        let result = lanes(.state, items, stateOrder: ["Todo", "Doing", "Done"])
        XCTAssertEqual(result.map(\.name), ["Todo", "Done", "Alpha", "Zeta"])
    }

    func testAreaLanesAreAlphabetical() {
        let result = lanes(.area, [item(1, area: "b"), item(2, area: "a"), item(3)])
        XCTAssertEqual(result.map(\.name), ["a", "b", "None"])
    }

    func testIterationLanesGoByDueDateAndCarryThePlanID() {
        let soon = WorkPlan(id: "path/Soon", title: "Soon", dueOn: Date(timeIntervalSince1970: 1_000))
        let later = WorkPlan(id: "path/Later", title: "Later", dueOn: Date(timeIntervalSince1970: 2_000))
        let result = lanes(.iteration, [item(1, plan: later), item(2, plan: soon), item(3)])
        XCTAssertEqual(result.map(\.name), ["Soon", "Later", "None"])
        XCTAssertEqual(result.map(\.key), ["path/Soon", "path/Later", nil])
    }

    func testAPersonWithTwoAssigneesShowsInBothLanes() {
        let result = lanes(.assigned, [item(1, people: ["ann", "bo"]), item(2), item(3, people: ["bo"])])
        XCTAssertEqual(result.map(\.name), ["ann", "bo", "None"])
        XCTAssertEqual(result[1].cards.map(\.id), ["c1", "c3"])
    }

    func testACardWithNoItemLandsInNone() {
        let plain = WorkBoardCard(id: "draft", title: "Draft", columnID: "todo")
        let result = BoardGrouping.state.lanes(for: [plain], item: { _ in nil })
        XCTAssertEqual(result.map(\.name), ["None"])
    }

    func testLaneIDsNeverCollideWithNone() {
        let result = lanes(.area, [item(1, area: "none"), item(2)])
        XCTAssertEqual(Set(result.map(\.id)).count, 2)
    }

    // MARK: Changes

    func testAFieldDropSetsThatField() {
        let one = item(1, state: "Todo")
        XCTAssertEqual(BoardGrouping.state.change(moving: one, from: "Todo", to: "Doing"),
                       WorkItemChange(setFields: [WorkFieldKey.state: "Doing"]))
        XCTAssertEqual(BoardGrouping.priority.change(moving: item(2, priority: 3), from: "3", to: "1"),
                       WorkItemChange(setFields: [WorkFieldKey.priority: "1"]))
        XCTAssertEqual(BoardGrouping.iteration.change(moving: item(3), from: nil, to: "path/Soon"),
                       WorkItemChange(setFields: [WorkFieldKey.iteration: "path/Soon"]))
    }

    func testDroppingOnNoneClearsTheField() {
        XCTAssertEqual(BoardGrouping.area.change(moving: item(1, area: "a"), from: "a", to: nil),
                       WorkItemChange(setFields: [WorkFieldKey.area: ""]))
        XCTAssertNil(BoardGrouping.state.change(moving: item(2), from: "Todo", to: nil), "an item always has a state")
    }

    func testDroppingWhereTheCardAlreadyIsDoesNothing() {
        XCTAssertNil(BoardGrouping.state.change(moving: item(1), from: "Todo", to: "Todo"))
        XCTAssertNil(BoardGrouping.priority.change(moving: item(2, priority: 3), from: nil, to: "3"))
        XCTAssertNil(BoardGrouping.columns.change(moving: item(3), from: "a", to: "b"))
    }

    func testAnAssignedDropSwapsThePersonAndKeepsTheOthers() {
        let one = item(1, people: ["ann", "bo"])
        XCTAssertEqual(BoardGrouping.assigned.change(moving: one, from: "ann", to: "cy"),
                       WorkItemChange(addPeople: ["cy"], removePeople: ["ann"]))
        XCTAssertEqual(BoardGrouping.assigned.change(moving: item(2), from: nil, to: "cy"),
                       WorkItemChange(addPeople: ["cy"]))
        XCTAssertEqual(BoardGrouping.assigned.change(moving: one, from: "ann", to: nil),
                       WorkItemChange(removePeople: ["ann"]))
        XCTAssertEqual(BoardGrouping.assigned.change(moving: one, from: "ann", to: "bo"),
                       WorkItemChange(removePeople: ["ann"]), "bo is already assigned, so only ann is removed")
    }

    // MARK: On the board

    private func boardModel(_ provider: FakeProvider, grouping: BoardGrouping) -> ProjectsModel {
        provider.extraFeatures = [.fields]
        var configuration = ProjectsConfiguration(containers: ["alpha"])
        configuration.boardGroupings = BoardGrouping.builtIn
        let model = ProjectsModel(provider: provider, configuration: configuration, defaults: defaults)
        let items = [item(1, state: "Todo", priority: 1), item(2, state: "Doing", priority: 2)]
        provider.rows = items
        let board = WorkBoard(id: "7", title: "Plan",
                              columns: [WorkBoardColumn(id: "todo", name: "Todo"), WorkBoardColumn(id: "doing", name: "Doing")],
                              cards: [card(items[0]), card(items[1], column: "doing")])
        provider.board = board
        model.setItemsForTesting(items)
        model.boardID = "7"
        model.setBoardForTesting(board)
        model.setBoardGrouping(grouping)
        return model
    }

    private func until(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out", file: file, line: line)
    }

    func testDroppingOnAStateLaneSendsAChangeAndNotAMove() async {
        let provider = FakeProvider()
        let model = boardModel(provider, grouping: .state)
        XCTAssertEqual(model.boardLanes().map(\.name), ["Todo", "Doing"], "board column order")
        let lane = model.boardLanes().first { $0.key == "Doing" }!
        let drag = WorkCardDrag(boardKey: model.dragBoardKey, cardID: "c1", columnKey: "Todo", title: "t", url: nil)
        XCTAssertTrue(model.drop(drag, onColumn: lane.id))
        XCTAssertEqual(model.boardItem(for: model.displayedBoard!.cards[0])?.stateName, "Doing", "shows as landed")
        await until { provider.changes.count == 1 }
        XCTAssertEqual(provider.changes, [WorkItemChange(setFields: [WorkFieldKey.state: "Doing"])])
        XCTAssertTrue(provider.moves.isEmpty)
        await until { !model.isPending(cardID: "alpha#1") }
        XCTAssertNil(model.moveFailure)
    }

    func testAColumnsDropStillGoesThroughTheProviderMove() async {
        let provider = FakeProvider()
        let model = boardModel(provider, grouping: .columns)
        let drag = WorkCardDrag(boardKey: model.dragBoardKey, cardID: "c1", columnKey: "todo", title: "t", url: nil)
        XCTAssertTrue(model.drop(drag, onColumn: "doing"))
        await until { provider.moves == ["c1->doing"] }
        XCTAssertTrue(provider.changes.isEmpty)
    }

    func testADragFromAnotherGroupingIsRefused() {
        let model = boardModel(FakeProvider(), grouping: .priority)
        let stale = WorkCardDrag(boardKey: "board:7", cardID: "c1", columnKey: "todo", title: "t", url: nil)
        let lane = model.boardLanes().first { $0.key == "2" }!
        XCTAssertFalse(model.drop(stale, onColumn: lane.id))
    }

    func testAProviderWithoutFieldsCannotDropOnAFieldLane() {
        let provider = FakeProvider()
        let model = boardModel(provider, grouping: .priority)
        XCTAssertTrue(model.boardGrouping.canMove(features: model.features))
        XCTAssertFalse(BoardGrouping.priority.canMove(features: [.edit]))
        XCTAssertTrue(BoardGrouping.assigned.canMove(features: [.people]))
    }

    func testAFailedLaneDropPutsTheCardBackAndOffersRetry() async {
        let provider = FakeProvider()
        provider.fail = true
        let model = boardModel(provider, grouping: .priority)
        let lane = model.boardLanes().first { $0.key == "2" }!
        let drag = WorkCardDrag(boardKey: model.dragBoardKey, cardID: "c1", columnKey: "1", title: "t", url: nil)
        XCTAssertTrue(model.drop(drag, onColumn: lane.id))
        await until { model.moveFailure != nil }
        XCTAssertEqual(model.moveFailure?.destination, "Priority 2")
        XCTAssertEqual(model.boardItem(for: model.displayedBoard!.cards[0])?.priority, 1)
        provider.fail = false
        model.retryFailedMove()
        await until { provider.changes.count == 1 }
        XCTAssertEqual(provider.changes, [WorkItemChange(setFields: [WorkFieldKey.priority: "2"])])
    }

    func testMoveToTargetsAreTheLanesAndMarkTheCurrentOne() {
        let model = boardModel(FakeProvider(), grouping: .priority)
        let targets = model.laneMoveTargets(forItemID: "alpha#1")
        XCTAssertEqual(targets.map(\.name), ["Priority 1", "Priority 2"])
        XCTAssertEqual(targets.map(\.isCurrent), [true, false])
    }
}

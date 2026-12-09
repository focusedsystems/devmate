import XCTest
@testable import DevMateCore

final class ProjectsFieldsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func item(_ number: Int, state: String = "Active", kind: String? = "Task", open: Bool = true,
              created: TimeInterval = -40 * 86_400, updated: TimeInterval = -40 * 86_400, due: TimeInterval? = nil,
              tags: [String] = [], column: String? = nil) -> WorkItem {
        WorkItem(container: "alpha", number: number, title: "Item \(number)", isOpen: open, stateName: state,
                 tags: tags.map { WorkTag(name: $0) }, createdAt: now.addingTimeInterval(created),
                 updatedAt: now.addingTimeInterval(updated), kind: kind,
                 dueDate: due.map { now.addingTimeInterval($0) }, boardColumn: column)
    }

    func testTilesCountAndFilterWithTheSameTest() {
        let rows = [
            item(1, state: "New", created: -86_400, updated: -86_400),
            item(2, state: "Active", updated: -2 * 86_400),
            item(3, state: "Active", due: -86_400),
            item(4, state: "Active", tags: ["Blocked"]),
            item(5, state: "Active", column: "Blocked Waiting"),
            item(6, state: "Done", open: false, updated: -86_400),
        ]
        let stats = WorkItemStats(rows, now: now)
        XCTAssertEqual(stats.count(.assignedToMe), 5)
        XCTAssertEqual(stats.count(.inProgress), 4)
        XCTAssertEqual(stats.count(.newThisWeek), 1)
        XCTAssertEqual(stats.count(.updatedThisWeek), 2)
        XCTAssertEqual(stats.count(.blocked), 2)
        XCTAssertEqual(stats.count(.overdue), 1)
        XCTAssertEqual(stats.count(.stale), 3)
        for tile in WorkItemTile.allCases where tile != .assignedToMe {
            XCTAssertEqual(rows.filter { tile.matches($0, now: now) }.count, stats.count(tile), tile.title)
        }
        XCTAssertEqual(WorkItemTile.stale.title, "No Change in 30 Days")
    }

    func testIssuesTileMatchesItemsWithoutATypeAndClosedItemsMatchNothing() {
        XCTAssertTrue(WorkItemTile.issues.matches(item(1, kind: nil), now: now))
        XCTAssertFalse(WorkItemTile.issues.matches(item(2), now: now))
        XCTAssertFalse(WorkItemTile.assignedToMe.matches(item(3, open: false), now: now))
    }

    func testRolledUpCountsUnderTheNearestAncestorOfTheType() {
        var epic = item(1, kind: "Epic")
        epic.title = "Roadmap"
        var story = item(2, kind: "Story")
        story.parentNumber = 1
        var task = item(3)
        task.parentNumber = 2
        var orphan = item(4)
        orphan.parentNumber = nil
        var lost = item(5)
        lost.parentNumber = 99
        let counts = WorkItemStats.rolledUp([task, orphan, lost, story], rollupType: "epic", ancestors: [epic, story])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: counts.map { ($0.label, $0.count) }),
                       ["Roadmap": 2, "Unassigned": 1, "Unavailable": 1])
    }

    func testMultiValueFilters() {
        var a = item(1); a.area = "Web"; a.priority = 1; a.plan = WorkPlan(id: "S1", title: "S1")
        var b = item(2); b.area = "API"; b.priority = 2; b.kind = "Bug"; b.people = [WorkPerson(id: "ann")]
        let c = item(3)
        let rows = [a, b, c]
        func numbers(_ change: (inout IssueQuery) -> Void) -> [Int] {
            var query = IssueQuery()
            change(&query)
            return query.apply(rows).map(\.number)
        }
        XCTAssertEqual(numbers { $0.areas = ["Web", "API"] }, [1, 2])
        XCTAssertEqual(numbers { $0.areas = [IssueQuery.noArea] }, [3])
        XCTAssertEqual(numbers { $0.priorities = [2] }, [2])
        XCTAssertEqual(numbers { $0.kinds = ["Bug"] }, [2])
        XCTAssertEqual(numbers { $0.iterations = ["S1"] }, [1])
        XCTAssertEqual(numbers { $0.iterations = ["S1", IssueQuery.noPlan] }, [1, 2, 3])
        XCTAssertEqual(numbers { $0.people = [IssueQuery.unassigned] }, [1, 3])
        XCTAssertEqual(numbers { $0.people = ["ann", IssueQuery.unassigned] }, [1, 2, 3])
        var query = IssueQuery()
        XCTAssertFalse(query.isFiltered)
        query.kinds = ["Bug"]
        XCTAssertTrue(query.isFiltered)
        XCTAssertEqual(query.multiFilterCount, 1)
        query.includeClosed = true
        XCTAssertEqual(query.state, .all)
    }

    func testSearchReadsBodyTypeStateAndArea() {
        var a = item(1, state: "Resolved", kind: "Bug")
        a.area = "Checkout"
        a.searchText = "crash when the cart is empty"
        XCTAssertEqual(IssueQuery(state: .all, search: "cart").apply([a]).count, 1)
        XCTAssertEqual(IssueQuery(state: .all, search: "resolved").apply([a]).count, 1)
        XCTAssertEqual(IssueQuery(state: .all, search: "bug").apply([a]).count, 1)
        XCTAssertEqual(IssueQuery(state: .all, search: "checkout").apply([a]).count, 1)
        XCTAssertEqual(IssueQuery(state: .all, search: "nothing").apply([a]).count, 0)
    }

    func testAnOldSavedQueryStillDecodes() throws {
        let query = try JSONDecoder().decode(IssueQuery.self, from: Data(#"{"state":"All"}"#.utf8))
        XCTAssertEqual(query.state, .all)
        XCTAssertTrue(query.areas.isEmpty)
    }

    func testNewGroupingsAndTheirChanges() {
        var a = item(1, state: "Active"); a.area = "Web"; a.priority = 2
        var b = item(2, state: "New"); b.area = "API"; b.priority = 1; b.people = [WorkPerson(id: "ann")]
        let c = item(3, state: "Zebra")
        let rows = [a, b, c]
        XCTAssertEqual(IssueGrouping.status.columns(for: rows, stateOrder: ["New", "Active"]).map(\.name),
                       ["New", "Active", "Zebra"])
        XCTAssertEqual(IssueGrouping.priority.columns(for: rows).map(\.name), ["Priority 1", "Priority 2", "None"])
        XCTAssertEqual(IssueGrouping.area.columns(for: rows).map(\.name), ["API", "Web", "None"])
        XCTAssertEqual(IssueGrouping.person.columns(for: rows, unassignedFirst: true).map(\.name), ["Unassigned", "ann"])
        XCTAssertEqual(IssueGrouping.person.columns(for: rows).map(\.name), ["ann", "None"])
        XCTAssertEqual(IssueGrouping.status.change(moving: a, from: "Active", to: "New"),
                       WorkItemChange(setFields: [WorkFieldKey.state: "New"]))
        XCTAssertNil(IssueGrouping.status.change(moving: a, from: "Active", to: "Active"))
        XCTAssertEqual(IssueGrouping.priority.change(moving: a, from: "2", to: "1"),
                       WorkItemChange(setFields: [WorkFieldKey.priority: "1"]))
        XCTAssertEqual(IssueGrouping.priority.change(moving: a, from: "2", to: nil),
                       WorkItemChange(setFields: [WorkFieldKey.priority: ""]))
        XCTAssertEqual(IssueGrouping.area.change(moving: a, from: "Web", to: "API"),
                       WorkItemChange(setFields: [WorkFieldKey.area: "API"]))
        XCTAssertEqual(IssueGrouping.kind.change(moving: a, from: "Task", to: "Bug"),
                       WorkItemChange(setFields: [WorkFieldKey.kind: "Bug"]))
        XCTAssertEqual(IssueGrouping.available(features: [.tags]), [.tag, .container, .state])
        XCTAssertTrue(IssueGrouping.available(features: [.fields]).contains(.status))
        XCTAssertTrue(IssueGrouping.priority.isMovable(features: [.edit, .fields]))
        XCTAssertFalse(IssueGrouping.priority.isMovable(features: [.fields]))
    }

    func testAppliedFieldChangesShowBeforeTheyLand() {
        let metadata = WorkMetadata(plans: [WorkPlan(id: "P\\S2", title: "S2")], closedStates: ["Done"])
        let result = item(1).applying(WorkItemChange(setFields: [
            WorkFieldKey.state: "Done", WorkFieldKey.priority: "3", WorkFieldKey.area: "Web",
            WorkFieldKey.iteration: "P\\S2", WorkFieldKey.dueDate: "2026-03-04", "effortRemaining": "5",
        ], locked: true), metadata: metadata)
        XCTAssertEqual(result.stateName, "Done")
        XCTAssertFalse(result.isOpen)
        XCTAssertEqual(result.priority, 3)
        XCTAssertEqual(result.area, "Web")
        XCTAssertEqual(result.plan?.title, "S2")
        XCTAssertNotNil(result.dueDate)
        XCTAssertEqual(result.fields?["effortRemaining"], "5")
        XCTAssertTrue(result.isLocked)
        let cleared = result.applying(WorkItemChange(setFields: [WorkFieldKey.priority: "", WorkFieldKey.area: ""]))
        XCTAssertNil(cleared.priority)
        XCTAssertNil(cleared.area)
    }

    func testTheTypesOwnStatesChooseCompleteAndReactivate() {
        let metadata = WorkMetadata(kinds: ["Bug", "Task"],
                                    statesByKind: ["Bug": ["New", "Active", "Resolved", "Closed"],
                                                   "Task": ["To Do", "In Progress", "Done", "Removed"]],
                                    closedStates: ["Resolved", "Closed", "Done", "Removed"])
        XCTAssertEqual(metadata.completionState(for: "Bug"), "Closed")
        XCTAssertEqual(metadata.completionState(for: "Task"), "Done")
        XCTAssertEqual(metadata.reactivationState(for: "Bug"), "Active")
        XCTAssertEqual(metadata.reactivationState(for: "Task"), "In Progress")
        XCTAssertNil(WorkMetadata().completionState(for: "Bug"))
    }

    func testRescheduleDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let wednesday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 15))!
        func day(_ date: Date) -> String {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return "\(parts.year!)-\(parts.month!)-\(parts.day!)"
        }
        XCTAssertEqual(day(WorkReschedule.tomorrow.date(from: wednesday, calendar: calendar)), "2026-12-10")
        XCTAssertEqual(day(WorkReschedule.nextMonday.date(from: wednesday, calendar: calendar)), "2026-12-14")
        XCTAssertEqual(day(WorkReschedule.endOfMonth.date(from: wednesday, calendar: calendar)), "2026-12-31")
        let monday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14))!
        XCTAssertEqual(day(WorkReschedule.nextMonday.date(from: monday, calendar: calendar)), "2026-12-21")
    }

    func testDraftFromAnItemCopiesItsFields() {
        var source = item(1, kind: "Bug")
        source.priority = 2
        source.area = "Web"
        source.tags = [WorkTag(name: "a")]
        source.people = [WorkPerson(id: "ann")]
        source.plan = WorkPlan(id: "S1", title: "S1")
        let draft = WorkItemDraft(from: source)
        XCTAssertEqual(draft.title, "Item 1")
        XCTAssertEqual(draft.kind, "Bug")
        XCTAssertEqual(draft.priority, 2)
        XCTAssertEqual(draft.area, "Web")
        XCTAssertEqual(draft.tags, ["a"])
        XCTAssertEqual(draft.people, ["ann"])
        XCTAssertEqual(draft.plan, "S1")
    }

    func testBranchNamesFromAnItem() {
        var source = item(42)
        source.title = "Fix the Login page, again!"
        XCTAssertEqual(WorkBranchRequest.suggestedName(for: source, prefix: "users/"), "users/42-fix-the-login-page-again")
    }

    func testBoardsKeepTruncationAndMappings() {
        let board = WorkBoard(id: "b", title: "B", columns: [WorkBoardColumn(id: "a", name: "A", kind: .incoming)],
                              cards: [], truncated: true, limit: 2000, stateMappings: ["Bug": ["A": "New"]])
        XCTAssertTrue(board.truncated)
        XCTAssertEqual(board.limit, 2000)
        XCTAssertEqual(board.moving("x", to: "a").stateMappings["Bug"]?["A"], "New")
        XCTAssertFalse(WorkBoard(id: "b", title: "B", columns: [], cards: []).truncated)
    }

    func testQueryGroupKeyOverridesTheContainer() {
        let query = WorkQuerySummary(id: "q", title: "Mine", container: "alpha", folder: "Shared/Team")
        XCTAssertEqual(WorkQuerySections.group(of: query, result: nil), "alpha")
        XCTAssertEqual(WorkQuerySections.group(of: query, result: nil, groupKey: { $0.folder }), "Shared/Team")
        XCTAssertEqual(WorkQuerySections.group(of: query, result: nil, groupKey: { _ in nil }), "alpha")
    }

    func testQueryAgentContextCarriesAppLines() {
        let query = WorkQuerySummary(id: "proj|abc", title: "Open bugs", container: "alpha", url: "https://example.com/q")
        let context = DevAgentContext.query(query, resultCount: 4, host: "Example", extra: [("Team", "Core")])
        XCTAssertEqual(context.kind, .query)
        let text = context.text
        XCTAssertTrue(text.contains("### Query: Open bugs"))
        XCTAssertTrue(text.contains("- Query ID: abc"))
        XCTAssertTrue(text.contains("- Rows: 4"))
        XCTAssertTrue(text.contains("- Team: Core"))
    }

    func testPriorityAndDatesSurviveTheCache() throws {
        var source = item(1)
        source.priority = 1
        source.dueDate = now
        source.locked = true
        source.fields = ["reason": "Done"]
        let data = try JSONEncoder().encode(source)
        XCTAssertEqual(try JSONDecoder().decode(WorkItem.self, from: data), source)
        let old = try JSONDecoder().decode(WorkItem.self, from: Data(
            #"{"container":"a","number":1,"title":"T","isOpen":true,"stateName":"Open","tags":[],"people":[],"url":""}"#.utf8))
        XCTAssertNil(old.priority)
    }
}

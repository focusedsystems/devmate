import XCTest
@testable import DevMateCore

final class WorkQueriesTests: XCTestCase {
    private func item(_ number: Int, _ title: String, container: String = "alpha", open: Bool = true,
                      tags: [String] = [], person: String? = nil, state: String? = nil, days: Double = 0) -> WorkItem {
        WorkItem(container: container, number: number, title: title, isOpen: open, stateName: state,
                 tags: tags.map { WorkTag(name: $0) }, people: person.map { [WorkPerson(id: $0)] } ?? [],
                 updatedAt: Date(timeIntervalSince1970: 1_000_000 + days * 86_400))
    }

    // MARK: Results

    func testATreeFollowsItsLinks() {
        let items = [1: item(1, "Root"), 2: item(2, "Child"), 3: item(3, "Grandchild"), 4: item(4, "Other root")]
        let result = WorkQueryResult.tree(links: [(nil, 1), (1, 2), (2, 3), (nil, 4), (4, 2), (nil, 9)], items: items)
        XCTAssertEqual(result.rows.map(\.item.number), [1, 2, 3, 4], "an item reached twice keeps its first place")
        XCTAssertEqual(result.rows.map(\.depth), [0, 1, 2, 0])
        XCTAssertEqual(result.rows.map(\.hasChildren), [true, true, false, false])
    }

    func testAMatchingChildKeepsItsParents() {
        let result = WorkQueryResult(rows: [
            WorkQueryRow(item: item(1, "Epic"), depth: 0, hasChildren: true),
            WorkQueryRow(item: item(2, "Feature"), depth: 1, hasChildren: true),
            WorkQueryRow(item: item(3, "Needle task"), depth: 2),
            WorkQueryRow(item: item(4, "Other feature"), depth: 1),
            WorkQueryRow(item: item(5, "Second epic"), depth: 0),
        ])
        XCTAssertEqual(result.rows { $0.title.contains("Needle") }.map(\.item.number), [1, 2, 3])
        XCTAssertEqual(result.rows { $0.number == 5 }.map(\.item.number), [5])
        XCTAssertTrue(result.rows { _ in false }.isEmpty)
    }

    // MARK: Order

    func testQueryOrderSortsAndBreaksTies() {
        let keys = [WorkQueryOrderKey(name: "Beta", resultCount: 2, lastChanged: .distantPast, position: 1),
                    WorkQueryOrderKey(name: "alpha", resultCount: 2, lastChanged: .distantFuture, position: 2),
                    WorkQueryOrderKey(name: "Gamma", resultCount: 9, lastChanged: .distantPast, position: 0)]
        XCTAssertEqual(WorkQueryOrder.name.sorted(keys, ascending: true) { $0 }.map(\.name), ["alpha", "Beta", "Gamma"])
        XCTAssertEqual(WorkQueryOrder.lastChanged.sorted(keys, ascending: false) { $0 }.map(\.name), ["alpha", "Beta", "Gamma"])
        XCTAssertEqual(WorkQueryOrder.resultCount.sorted(keys, ascending: false) { $0 }.map(\.name), ["Gamma", "alpha", "Beta"])
        XCTAssertEqual(WorkQueryOrder.queryOrder.sorted(keys, ascending: true) { $0 }.map(\.name), ["Gamma", "Beta", "alpha"])
        XCTAssertTrue(WorkQueryOrder.name.defaultAscending)
        XCTAssertFalse(WorkQueryOrder.lastChanged.defaultAscending)
        XCTAssertEqual(WorkQueryOrder.lastChanged.directionTitle(ascending: false), "Newest First")
    }

    func testAHeaderClickCyclesTheRowSort() {
        let first = WorkQueryRowSort.cycled(nil, by: .title)
        XCTAssertEqual(first, WorkQueryRowSort(column: .title, ascending: true))
        XCTAssertEqual(WorkQueryRowSort.cycled(first, by: .title), WorkQueryRowSort(column: .title, ascending: false))
        XCTAssertNil(WorkQueryRowSort.cycled(WorkQueryRowSort(column: .title, ascending: false), by: .title))
        XCTAssertEqual(WorkQueryRowSort.cycled(first, by: .changed), WorkQueryRowSort(column: .changed, ascending: true))
    }

    func testRowSortOrdersByColumn() {
        let rows = [item(3, "b", tags: ["z"], person: "cy", state: "Active", days: 1),
                    item(1, "C", tags: ["a"], person: "ann", state: "New", days: 3),
                    item(2, "a", person: "bo", state: "Closed", days: 2)].map { WorkQueryRow(item: $0) }
        func order(_ column: WorkQueryColumn, _ ascending: Bool = true) -> [Int] {
            WorkQueryRowSort(column: column, ascending: ascending).apply(rows).map(\.item.number)
        }
        XCTAssertEqual(order(.id), [1, 2, 3])
        XCTAssertEqual(order(.title), [2, 3, 1])
        XCTAssertEqual(order(.state), [3, 2, 1])
        XCTAssertEqual(order(.tags), [2, 1, 3])
        XCTAssertEqual(order(.people), [1, 2, 3])
        XCTAssertEqual(order(.changed, false), [1, 2, 3])
    }

    // MARK: Sections

    private let queries = [
        WorkQuerySummary(id: "q1", title: "Active bugs", container: "alpha"),
        WorkQuerySummary(id: "q2", title: "Planning", container: "beta", kind: .tree, folder: "Shared Queries"),
        WorkQuerySummary(id: "q3", title: "Loose ends"),
        WorkQuerySummary(id: "q4", title: "Nothing yet"),
    ]

    private var results: [String: WorkQueryResult] {
        ["q1": WorkQueryResult(items: [item(1, "Crash on launch", days: 5), item(2, "Typo", open: false, days: 1)]),
         "q2": WorkQueryResult(items: [item(3, "Roadmap", container: "beta", days: 9)]),
         "q3": WorkQueryResult(items: [item(4, "Old thing", container: "beta", days: 2),
                                       item(5, "Other", container: "beta", days: 0)])]
    }

    func testQueriesGroupByContainerWithCounts() {
        let sections = WorkQuerySections.build(queries: queries, results: results, filter: IssueQuery(state: .all),
                                               order: .name)
        XCTAssertEqual(sections.map(\.title), ["alpha", "beta", WorkQuerySections.generalTitle],
                       "a query naming no container joins where its results live, and General reads last by name")
        XCTAssertEqual(sections[1].entries.map(\.query.title), ["Loose ends", "Planning"])
        XCTAssertEqual(sections[0].entries.first?.rows.count, 2)
        XCTAssertEqual(sections[2].entries.first?.isLoaded, false)
    }

    func testLastChangedOrdersQueriesAndGroups() {
        let sections = WorkQuerySections.build(queries: queries, results: results, filter: IssueQuery(state: .all))
        XCTAssertEqual(sections.map(\.title), ["beta", "alpha", WorkQuerySections.generalTitle])
        XCTAssertEqual(sections[0].entries.map(\.query.title), ["Planning", "Loose ends"])
    }

    func testFiltersNarrowRowsAndDropEmptyQueries() {
        let open = WorkQuerySections.build(queries: queries, results: results, filter: IssueQuery(state: .open))
        let alpha = open.first { $0.title == "alpha" }
        XCTAssertEqual(alpha?.entries.first?.rows.map(\.item.number), [1])
        XCTAssertNil(open.first { $0.title == WorkQuerySections.generalTitle }, "a query left empty drops out")

        let searched = WorkQuerySections.build(queries: queries, results: results,
                                               filter: IssueQuery(state: .all, search: "roadmap"))
        XCTAssertEqual(searched.flatMap(\.entries).map(\.query.id), ["q2"])
    }

    func testAQueryWhoseNameMatchesShowsEveryRow() {
        let sections = WorkQuerySections.build(queries: queries, results: results,
                                               filter: IssueQuery(state: .all, search: "active bugs"))
        XCTAssertEqual(sections.flatMap(\.entries).map(\.query.id), ["q1"])
        XCTAssertEqual(sections.first?.entries.first?.rows.count, 2)
    }

    // MARK: References and search

    func testAReferenceReadsAnItemID() {
        let item = item(42, "t", container: "Team Project")
        XCTAssertEqual(WorkItemReference(id: item.id), WorkItemReference(container: "Team Project", number: 42))
        XCTAssertEqual(WorkItemReference(id: item.id)?.id, item.id)
        XCTAssertNil(WorkItemReference(id: "no-number"))
        XCTAssertNil(WorkItemReference(id: "#12"))
    }

    func testSearchNamesANumber() {
        XCTAssertEqual(IssueQuery.number(in: "123"), 123)
        XCTAssertEqual(IssueQuery.number(in: "#123"), 123)
        XCTAssertEqual(IssueQuery.number(in: "XY#123"), 123)
        XCTAssertNil(IssueQuery.number(in: "fix 12"))
        XCTAssertNil(IssueQuery.number(in: "#"))
        XCTAssertNil(IssueQuery.number(in: "a-b#12"))
        let items = [item(12, "Twelve"), item(120, "Has 12 in its title")]
        XCTAssertEqual(IssueQuery(state: .all, search: "XY#12").apply(items).map(\.number), [12])
    }

    func testSearchReadsStateAndKind() {
        var bug = item(1, "Crash", state: "Resolved")
        bug.kind = "Bug"
        XCTAssertTrue(IssueQuery(state: .all, search: "resolved").matches(bug))
        XCTAssertTrue(IssueQuery(state: .all, search: "bug").matches(bug))
    }

    func testAQuerySavedBeforeKindsDecodesAsFlat() throws {
        let old = try JSONDecoder().decode(WorkQuerySummary.self, from: Data(#"{"id":"q","title":"Old"}"#.utf8))
        XCTAssertEqual(old.kind, .flat)
        XCTAssertNil(old.container)
        let round = try JSONDecoder().decode(WorkQuerySummary.self, from: JSONEncoder().encode(queries[1]))
        XCTAssertEqual(round, queries[1])
    }

    // MARK: Lightbox columns

    func testLightboxColumnsFollowTheWidth() {
        XCTAssertEqual(LightboxColumns.plan(width: 600).arrangement, .stacked)
        let laptop = LightboxColumns.plan(width: 1100)
        XCTAssertEqual(laptop.arrangement, .readingAndSide)
        XCTAssertEqual(laptop.contentWidth, 1100, accuracy: 1)
        let wide = LightboxColumns.plan(width: 2300)
        XCTAssertEqual(wide.arrangement, .readingDiscussionAndSide)
        XCTAssertLessThanOrEqual(wide.readingTextWidth, LightboxColumns.readingMax)
        XCTAssertLessThanOrEqual(wide.discussionWidth, LightboxColumns.discussionMax)
        XCTAssertEqual(LightboxColumns.plan(width: 2300, hasDiscussion: false).arrangement, .readingAndSide)
        XCTAssertEqual(LightboxColumns.plan(width: .nan).arrangement, .stacked)
    }

    func testLightboxColumnsLeaveNoGutters() {
        for width in [900.0, 1400, 2070, 2600] {
            for hasDiscussion in [true, false] {
                let plan = LightboxColumns.plan(width: width, hasDiscussion: hasDiscussion)
                XCTAssertEqual(plan.margin, 0, "no empty margin on either side at \(width)")
                XCTAssertEqual(plan.contentWidth, width, accuracy: 1, "the columns fill \(width)")
                XCTAssertLessThanOrEqual(plan.readingTextWidth, LightboxColumns.readingMax)
            }
        }
        XCTAssertEqual(LightboxColumns.naturalWidth(hasDiscussion: false),
                       LightboxColumns.readingMax + LightboxColumns.divider + LightboxColumns.sideMax)
        XCTAssertGreaterThan(LightboxColumns.naturalWidth(hasDiscussion: true), LightboxColumns.naturalWidth(hasDiscussion: false))
    }
}

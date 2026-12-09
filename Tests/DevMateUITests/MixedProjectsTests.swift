import DevMateCore
import XCTest
@testable import DevMateUI

/// A small provider with fixed rows and one signed-in id, for the mixed view.
private struct StubProvider: ProjectsProvider {
    var person: String
    var rows: [WorkItem]
    var boardIDs: [String] = []
    var queryIDs: [String] = []
    var reasons: [WorkCloseReason] = []
    var lane: LaneItemProvider?

    var vocabulary: ProjectsVocabulary { .generic }
    var features: ProjectFeatures { [.boards, .queries, .closeReopen] }
    var closeReasons: [WorkCloseReason] { reasons }
    var laneProvider: LaneItemProvider? { lane }

    func currentPerson() async throws -> String? { person }
    func items(in container: String) async throws -> [WorkItem] { rows.filter { $0.container == container } }

    func item(container: String, number: Int) async throws -> WorkItem {
        guard let row = rows.first(where: { $0.container == container && $0.number == number }) else {
            throw ProjectsProviderError("missing")
        }
        return row
    }

    func boards() async throws -> [WorkBoardSummary] { boardIDs.map { WorkBoardSummary(id: $0, title: $0) } }

    func board(id: String) async throws -> WorkBoard {
        guard boardIDs.contains(id) else { throw ProjectsProviderError("no board \(id)") }
        return WorkBoard(id: id, title: id, columns: [], cards: [])
    }

    func savedQueries() async throws -> [WorkQuerySummary] { queryIDs.map { WorkQuerySummary(id: $0, title: $0) } }

    func run(_ query: WorkQuerySummary) async throws -> [WorkItem] {
        guard queryIDs.contains(query.id) else { throw ProjectsProviderError("no query \(query.id)") }
        return rows
    }
}

final class CompositeProjectsProviderTests: XCTestCase {
    private let done = WorkCloseReason(id: "done", title: "Done", resolution: .completed)

    private func composite() -> CompositeProjectsProvider {
        let hub = StubProvider(person: "octo", rows: [
            WorkItem(container: "example/app", number: 1, title: "Hub one", people: [WorkPerson(id: "octo")]),
        ], boardIDs: ["7"], queryIDs: ["saved"], reasons: [done], lane: .gitHub)
        let ops = StubProvider(person: "someone@example.com", rows: [
            WorkItem(container: "Example", number: 2, title: "Ops two", people: [WorkPerson(id: "someone@example.com")]),
            WorkItem(container: "Example", number: 3, title: "Ops three", people: [WorkPerson(id: "other")]),
        ], boardIDs: ["7"], queryIDs: ["saved"])
        return CompositeProjectsProvider(hosts: [
            ProjectsHostSource(name: "GitHub", kind: .github, provider: hub, containers: ["example/app"],
                               lanePolicy: LanePromptPolicy(owner: "example")),
            ProjectsHostSource(name: "DevOps", kind: .azureDevOps, provider: ops, containers: ["Example"]),
        ])
    }

    func testRoutesByContainer() async throws {
        let provider = composite()
        let hub = try await provider.items(in: "example/app")
        let ops = try await provider.items(in: "Example")
        XCTAssertEqual(hub.map(\.number), [1])
        XCTAssertEqual(ops.map(\.number), [2, 3])
        let item = try await provider.item(container: "Example", number: 3)
        XCTAssertEqual(item.title, "Ops three")
    }

    func testPeopleFromEveryHost() async throws {
        let people = try await composite().currentPeople()
        XCTAssertEqual(people, ["octo", "someone@example.com"])
    }

    func testBoardsAndQueriesCarryTheirHost() async throws {
        let provider = composite()
        let boards = try await provider.boards()
        XCTAssertEqual(boards.count, 2, "the same id on two hosts stays two boards")
        XCTAssertNotEqual(boards[0].id, boards[1].id)
        XCTAssertEqual(provider.hostIndex(ofTagged: boards[1].id), 1)
        let board = try await provider.board(id: boards[1].id)
        XCTAssertEqual(board.id, boards[1].id)

        let queries = try await provider.savedQueries()
        XCTAssertEqual(queries.count, 2)
        let rows = try await provider.run(queries[1])
        XCTAssertEqual(rows.map(\.number), [2, 3])
    }

    func testCloseReasonsFollowTheItemsHost() {
        let provider = composite()
        XCTAssertEqual(provider.closeReasons(for: WorkItem(container: "example/app", number: 1, title: "")), [done])
        XCTAssertEqual(provider.closeReasons(for: WorkItem(container: "Example", number: 2, title: "")), [])
    }

    func testAnUntaggedIdIsRefused() async {
        do {
            _ = try await composite().board(id: "7")
            XCTFail("expected a refusal")
        } catch {}
    }
}

@MainActor
final class MixedProjectsModelTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "devmate.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeModel() -> ProjectsModel {
        let provider = CompositeProjectsProviderTests().compositeForModel()
        return ProjectsModel(provider: provider,
                             configuration: ProjectsConfiguration(containers: ["example/app", "Example"]),
                             defaults: defaults)
    }

    private func until(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out", file: file, line: line)
    }

    func testHostChipsNarrowAndCount() async {
        let model = makeModel()
        model.mode = .recent
        model.query = IssueQuery(state: .all)
        model.load()
        await until { model.items.count == 3 }
        XCTAssertTrue(model.showsHostChips)
        XCTAssertEqual(model.itemCount(host: "GitHub"), 1)
        XCTAssertEqual(model.itemCount(host: "DevOps"), 2)
        model.toggleHost("DevOps")
        XCTAssertEqual(Set(model.visible.map(\.number)), [2, 3])
        model.toggleHost("DevOps")
        XCTAssertNil(model.hostFilter)
        XCTAssertEqual(model.visible.count, 3)
    }

    func testMineMatchesEachHostsOwnId() async {
        let model = makeModel()
        model.mode = .mine
        model.query = IssueQuery(state: .all)
        model.load()
        await until { model.items.count == 3 && model.currentPeople.count == 2 }
        XCTAssertEqual(Set(model.visible.map(\.number)), [1, 2])
    }

    func testLanesOpenOnlyWhereTheHostHasAPolicy() {
        let model = makeModel()
        model.onOpenLane = { _ in }
        XCTAssertTrue(model.canOpenLane)
        XCTAssertTrue(model.canOpenLane(on: WorkItem(container: "example/app", number: 1, title: "")))
        XCTAssertFalse(model.canOpenLane(on: WorkItem(container: "Example", number: 2, title: "")))
    }

    func testHostFilterIsKept() {
        let model = makeModel()
        model.toggleHost("GitHub")
        XCTAssertEqual(makeModel().hostFilter, "GitHub")
    }
}

extension CompositeProjectsProviderTests {
    func compositeForModel() -> CompositeProjectsProvider { composite() }
}

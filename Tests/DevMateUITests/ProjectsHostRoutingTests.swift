import DevMateCore
import Foundation
import Synchronization
import XCTest
@testable import DevMateUI

/// The reads each host was asked for, by container.
private final class Calls: Sendable {
    private let reads = Mutex<[String]>([])
    func add(_ container: String) { reads.withLock { $0.append(container) } }
    var all: [String] { reads.withLock { $0 } }
}

/// One host's rows, answering only for rows it has, and noting every read.
private struct RecordingHost: ProjectsProvider {
    let site: String
    let rows: [WorkItem]
    let calls = Calls()

    var vocabulary: ProjectsVocabulary { .generic }
    var features: ProjectFeatures { [.boards, .queries, .assignedItems, .orgWideList] }

    func currentPerson() async throws -> String? { "me" }
    func items(in container: String) async throws -> [WorkItem] { rows.filter { $0.container == container } }

    func item(container: String, number: Int) async throws -> WorkItem {
        calls.add(container)
        guard let row = rows.first(where: { $0.container == container && $0.number == number }) else {
            throw ProjectsProviderError("\(site) has no \(container)#\(number)")
        }
        return row
    }

    func assignedItems() async throws -> [WorkItem] { rows }
    func allItems(options: WorkListOptions) async throws -> WorkListResult { WorkListResult(items: rows) }
    func boards() async throws -> [WorkBoardSummary] { [WorkBoardSummary(id: "b", title: "Board")] }

    func board(id: String) async throws -> WorkBoard {
        WorkBoard(id: id, title: "Board", columns: [],
                  cards: rows.map { WorkBoardCard(id: "\($0.number)", title: $0.title, columnID: "c", item: $0) })
    }

    func savedQueries() async throws -> [WorkQuerySummary] { [WorkQuerySummary(id: "q", title: "Query")] }
    func run(_ query: WorkQuerySummary) async throws -> [WorkItem] { rows }

    func itemReference(for url: URL) -> WorkItemReference? {
        guard url.host == site else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, let number = Int(parts[1]) else { return nil }
        return WorkItemReference(container: parts[0], number: number)
    }
}

final class ProjectsHostRoutingTests: XCTestCase {
    /// An issue host listing one repository, and a work-item host whose list
    /// of projects leaves out the project its assigned item lives in, the
    /// way a registry can.
    private func hosts() -> (RecordingHost, RecordingHost, CompositeProjectsProvider) {
        let issues = RecordingHost(site: "issues.example", rows: [
            WorkItem(container: "app", number: 12, title: "Issue", people: [WorkPerson(id: "me")],
                     url: "https://issues.example/app/12"),
        ])
        let work = RecordingHost(site: "work.example", rows: [
            WorkItem(container: "Planning", number: 6006, title: "Work item", people: [WorkPerson(id: "me")],
                     url: "https://work.example/Planning/6006"),
        ])
        let composite = CompositeProjectsProvider(hosts: [
            ProjectsHostSource(name: "Issues", kind: .github, provider: issues, containers: ["app"]),
            ProjectsHostSource(name: "Work", kind: .azureDevOps, provider: work, containers: ["Example"]),
        ])
        return (issues, work, composite)
    }

    private var workItem: WorkItem { hosts().1.rows[0] }
    private var issue: WorkItem { hosts().0.rows[0] }

    func testAWorkItemNeverReachesTheIssueReader() async throws {
        let (issues, work, provider) = hosts()
        let full = try await provider.fullItem(workItem)
        XCTAssertEqual(full.title, "Work item")
        XCTAssertEqual(work.calls.all, ["Planning"])
        XCTAssertEqual(issues.calls.all, [], "the issue host was asked for a work item")
    }

    func testAnIssueNeverReachesTheWorkItemReader() async throws {
        let (issues, work, provider) = hosts()
        let full = try await provider.fullItem(issue)
        XCTAssertEqual(full.title, "Issue")
        XCTAssertEqual(issues.calls.all, ["app"])
        XCTAssertEqual(work.calls.all, [])
    }

    func testEveryListRemembersWhichHostAnsweredIt() async throws {
        let reads: [(String, (CompositeProjectsProvider) async throws -> Void)] = [
            ("Mine", { _ = try await $0.assignedItems() }),
            ("Recent", { _ = try await $0.allItems(options: WorkListOptions()) }),
            ("Queries", { provider in
                for query in try await provider.savedQueries() { _ = try await provider.run(query) }
            }),
            ("Query results", { provider in
                for query in try await provider.savedQueries() { _ = try await provider.results(of: query) }
            }),
            ("Board", { provider in
                for board in try await provider.boards() { _ = try await provider.board(id: board.id) }
            }),
        ]
        for (name, read) in reads {
            let (issues, work, provider) = hosts()
            try await read(provider)
            _ = try await provider.item(container: "Planning", number: 6006)
            _ = try await provider.item(container: "app", number: 12)
            XCTAssertEqual(work.calls.all, ["Planning"], name)
            XCTAssertEqual(issues.calls.all, ["app"], name)
        }
    }

    func testAnAddressFindsItsHostForSearchAndLinks() async throws {
        let (issues, work, provider) = hosts()
        let reference = try XCTUnwrap(provider.itemReference(for: URL(string: "https://work.example/Planning/6006")!))
        _ = try await provider.item(container: reference.container, number: reference.number)
        XCTAssertEqual(work.calls.all, ["Planning"])
        XCTAssertEqual(issues.calls.all, [])
    }

    func testAnUnclaimedContainerIsRefusedNotGuessed() async {
        let (issues, work, provider) = hosts()
        do {
            _ = try await provider.item(container: "Elsewhere", number: 1)
            XCTFail("an unclaimed container was read")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Elsewhere"))
        }
        XCTAssertEqual(issues.calls.all + work.calls.all, [])
    }

    @MainActor
    func testMineOpensAWorkItemFromItsOwnHost() async throws {
        let suite = "devmate.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (issues, work, provider) = hosts()
        let model = ProjectsModel(provider: provider, configuration: ProjectsConfiguration(containers: ["app", "Example"]),
                                  defaults: defaults)
        model.mode = .mine
        model.load(force: true)
        for _ in 0..<500 where model.mineItems.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.itemCount(host: "Work"), 1, "the work item counts under its own host's chip")
        XCTAssertEqual(model.itemCount(host: "Issues"), 1)
        model.selectedItemID = "Planning#6006"
        for _ in 0..<500 where model.detail == nil && model.detailError == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(model.detailError)
        XCTAssertEqual(model.detail?.title, "Work item")
        XCTAssertFalse(issues.calls.all.contains("Planning"))
        XCTAssertTrue(work.calls.all.contains("Planning"))
    }
}

final class ProjectsWidgetLayoutTests: XCTestCase {
    func testByTypeRowsKeepEachLabelWithItsOwnCount() {
        let counts = [WorkItemStats.Count(label: "Task", count: 144), WorkItemStats.Count(label: "Deliverable", count: 48),
                      WorkItemStats.Count(label: "Workstream", count: 6), WorkItemStats.Count(label: "Initiative", count: 2)]
        let rows = ProjectsBarRow.rows(counts, limit: 8)
        XCTAssertEqual(rows.map(\.label), ["Task", "Deliverable", "Workstream", "Initiative"])
        XCTAssertEqual(rows.map(\.count), [144, 48, 6, 2])
        XCTAssertEqual(rows[0].fraction, 1)
        XCTAssertEqual(rows[1].fraction, 48.0 / 144.0, accuracy: 0.0001)
    }

    func testChartsFillAWideWindowInOneRow() {
        XCTAssertEqual(ProjectsWidgetLayout.rows(cards: 6, width: 2400), [[0, 1, 2, 3, 4, 5]])
    }

    func testChartsReflowIntoEvenRowsAsTheWindowNarrows() {
        XCTAssertEqual(ProjectsWidgetLayout.rows(cards: 6, width: 1300), [[0, 1, 2], [3, 4, 5]])
        XCTAssertEqual(ProjectsWidgetLayout.rows(cards: 6, width: 760), [[0, 1, 2], [3, 4, 5]])
        XCTAssertEqual(ProjectsWidgetLayout.rows(cards: 6, width: 500), [[0, 1], [2, 3], [4, 5]])
        XCTAssertEqual(ProjectsWidgetLayout.rows(cards: 6, width: 200).count, 6)
    }
}

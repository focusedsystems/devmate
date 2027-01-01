import DevMateCore
import Synchronization
import XCTest
@testable import DevMateUI

/// Hands out pages when the test says so, and notes when a read was stopped.
private final class PagingHost: ProjectsProvider {
    private struct State {
        var open: [(scope: WorkListScope, options: WorkListOptions, pages: WorkListPages.Continuation)] = []
        var stopped = 0
    }

    private let state = Mutex(State())
    let features: ProjectFeatures

    init(_ features: ProjectFeatures = [.orgWideList]) { self.features = features }

    var vocabulary: ProjectsVocabulary { .generic }
    func items(in container: String) async throws -> [WorkItem] { [] }
    func item(container: String, number: Int) async throws -> WorkItem { throw ProjectsProviderError("missing") }
    func currentPerson() async throws -> String? { "me" }
    func boards() async throws -> [WorkBoardSummary] { [] }
    func board(id: String) async throws -> WorkBoard { throw ProjectsProviderError("missing") }

    func pages(of scope: WorkListScope, options: WorkListOptions) -> WorkListPages {
        WorkListPages { continuation in
            continuation.onTermination = { [weak self] reason in
                if case .cancelled = reason { self?.state.withLock { $0.stopped += 1 } }
            }
            state.withLock { $0.open.append((scope, options, continuation)) }
        }
    }

    var reads: [WorkListOptions] { state.withLock { $0.open.map(\.options) } }
    var stopped: Int { state.withLock { $0.stopped } }

    func pages(for scope: WorkListScope) -> WorkListPages.Continuation? {
        state.withLock { $0.open.last { $0.scope == scope }?.pages }
    }
}

@MainActor
final class ProjectsPagingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "devmate.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func until(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out", file: file, line: line)
    }

    private func items(_ numbers: ClosedRange<Int>, container: String = "alpha") -> [WorkItem] {
        numbers.map {
            WorkItem(container: container, number: $0, title: "Item \($0)", isOpen: true, stateName: "Active",
                     people: [WorkPerson(id: "me")], updatedAt: Date(timeIntervalSince1970: TimeInterval(10_000 - $0)))
        }
    }

    private func makeModel(_ host: PagingHost, orgWide: Bool = true) -> ProjectsModel {
        var configuration = ProjectsConfiguration(containers: ["alpha", "beta"])
        configuration.orgWideList = orgWide
        return ProjectsModel(provider: host, configuration: configuration, defaults: defaults)
    }

    func testTheFirstPageShowsWhileTheRestIsRead() async {
        let host = PagingHost()
        let model = makeModel(host)
        model.load(force: true)
        await until { host.pages(for: .everything) != nil }
        let pages = host.pages(for: .everything)!
        pages.yield(WorkListPage(items: items(1...200), total: 1200))
        await until { model.items.count == 200 }
        XCTAssertTrue(model.isLoading)
        XCTAssertEqual(model.listProgress, WorkLoadProgress(loaded: 200, total: 1200))
        XCTAssertEqual(model.loadProgress?.text, "loading 200 of \(1200.formatted())…")
        for start in stride(from: 201, to: 1200, by: 200) {
            pages.yield(WorkListPage(items: items(start...(start + 199)), total: 1200))
        }
        pages.finish()
        await until { !model.isLoading }
        XCTAssertEqual(model.items.map(\.number), Array(1...1200))
        XCTAssertNil(model.listProgress)
        XCTAssertNil(model.listTruncationNote)
    }

    func testARefreshKeepsWhatShowsAndDropsWhatIsGoneAtTheEnd() async {
        let host = PagingHost()
        let model = makeModel(host)
        model.items = items(1...50)
        model.load(force: true)
        await until { host.pages(for: .everything) != nil }
        let pages = host.pages(for: .everything)!
        pages.yield(WorkListPage(items: items(40...45), total: 11))
        await until { model.listProgress?.loaded == 6 }
        XCTAssertEqual(model.items.count, 50)
        pages.yield(WorkListPage(items: items(46...50), total: 11))
        pages.finish()
        await until { !model.isLoading }
        XCTAssertEqual(model.items.map(\.number), Array(40...50))
    }

    func testShowingClosedItemsStopsTheReadThatLeavesThemOut() async {
        let host = PagingHost()
        let model = makeModel(host)
        model.load(force: true)
        await until { host.reads.count == 1 }
        let first = host.pages(for: .everything)!
        first.yield(WorkListPage(items: items(1...10), total: 100))
        await until { model.items.count == 10 }
        model.query.tag = "example"
        model.load(force: true)
        XCTAssertEqual(host.reads.count, 1)
        model.query.tag = nil
        model.query.state = .all
        await until { host.reads.count == 2 && host.stopped == 1 }
        XCTAssertEqual(host.reads.last?.includeClosed, true)
        first.yield(WorkListPage(items: items(11...20), total: 100))
        let second = host.pages(for: .everything)!
        second.yield(WorkListPage(items: items(1...5), total: 5))
        second.finish()
        await until { !model.isLoading }
        XCTAssertEqual(model.items.count, 5)
    }

    func testAFailureKeepsWhatWasReadAndSaysSo() async {
        let host = PagingHost()
        let model = makeModel(host)
        model.items = items(1...30)
        model.load(force: true)
        await until { host.pages(for: .everything) != nil }
        let pages = host.pages(for: .everything)!
        pages.yield(WorkListPage(items: items(31...40), total: 90))
        pages.finish(throwing: ProjectsProviderError("offline"))
        await until { !model.isLoading }
        XCTAssertEqual(model.items.count, 40)
        XCTAssertEqual(model.loadErrors, ["offline"])
    }

    func testTheAssignedTileCountsEveryItemAtOnce() async {
        let host = PagingHost([.orgWideList, .assignedItems])
        let model = makeModel(host)
        model.mode = .mine
        model.load(force: true)
        await until { host.pages(for: .assigned) != nil }
        let pages = host.pages(for: .assigned)!
        pages.yield(WorkListPage(items: items(1...200), total: 640))
        await until { model.assignedProgress != nil }
        XCTAssertEqual(model.tileStats.count(.assignedToMe), 640)
        XCTAssertEqual(model.loadProgress, WorkLoadProgress(loaded: 200, total: 640))
        pages.yield(WorkListPage(items: items(201...640), total: 640))
        pages.finish()
        await until { model.assignedProgress == nil }
        XCTAssertEqual(model.tileStats.count(.assignedToMe), 640)
        XCTAssertEqual(model.stateCounts, [WorkItemStats.Count(label: "Active", count: 640)])
    }

    func testAListTheHostCutsShortSaysSo() async {
        let host = PagingHost()
        let model = makeModel(host)
        model.load(force: true)
        await until { host.pages(for: .everything) != nil }
        let pages = host.pages(for: .everything)!
        pages.yield(WorkListPage(items: items(1...20), total: 20, truncated: true))
        pages.finish()
        await until { !model.isLoading }
        XCTAssertEqual(model.listTruncationNote, "the host lists only the first 20")
    }

    func testHostsAreReadTogetherAndTotalled() async throws {
        let one = PagingHost(), two = PagingHost()
        let provider = CompositeProjectsProvider(hosts: [
            ProjectsHostSource(name: "One", provider: one, containers: ["alpha"]),
            ProjectsHostSource(name: "Two", provider: two, containers: ["beta"]),
        ])
        var pages = provider.pages(of: .everything, options: WorkListOptions()).makeAsyncIterator()
        await until { one.pages(for: .everything) != nil && two.pages(for: .everything) != nil }
        one.pages(for: .everything)!.yield(WorkListPage(items: items(1...2), total: 5))
        let first = try await pages.next()
        XCTAssertNil(first?.total)
        two.pages(for: .everything)!.yield(WorkListPage(items: items(1...3, container: "beta"), total: 3))
        let second = try await pages.next()
        XCTAssertEqual(second?.total, 8)
        // One host failing leaves the other to finish, and is still reported.
        two.pages(for: .everything)!.finish(throwing: ProjectsProviderError("offline"))
        one.pages(for: .everything)!.yield(WorkListPage(items: items(3...5), total: 5))
        let third = try await pages.next()
        XCTAssertEqual(third?.items.count, 3)
        one.pages(for: .everything)!.finish()
        do {
            _ = try await pages.next()
            XCTFail("the failure was lost")
        } catch { XCTAssertEqual(error.localizedDescription, "offline") }
    }
}

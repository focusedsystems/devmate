import DevMateCore
@testable import DevMateUI
import XCTest

private struct ItemFailure: LocalizedError {
    var errorDescription: String? { "Nothing there." }
}

private final class LinkProvider: DevelopmentProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _itemRepos: [DevRepo] = []
    let listGate = DispatchSemaphore(value: 0)
    var blockLists = false
    var failAll = false
    var slow: Set<String> = []
    var itemDelay: TimeInterval = 0
    var itemError: Error?

    var kind: RepoProviderKind { .github }
    var capabilities: ProviderCapabilities = [.pullRequests, .commits, .pipelines]
    var itemRepos: [DevRepo] { lock.withLock { _itemRepos } }

    func allowsImage(_ url: URL?) -> Bool { false }

    private func list<T>(_ repo: DevRepo, _ rows: [T]) throws -> [T] {
        if failAll { throw ItemFailure() }
        if blockLists { _ = listGate.wait(timeout: .now() + 10) }
        if slow.contains(repo.name) { Thread.sleep(forTimeInterval: 3) }
        return rows
    }

    func commits(in repo: DevRepo) throws -> [DevCommit] {
        try list(repo, [DevCommit(repoID: repo.id, repo: repo.name, sha: "abc1234", message: "Change", author: nil,
                                  date: nil, url: "https://example.com/c")])
    }

    func runs(in repo: DevRepo) throws -> [DevPipelineRun] { try list(repo, []) }
    func rerun(_ run: DevPipelineRun, in repo: DevRepo, failedOnly: Bool) throws {}
    func cancel(_ run: DevPipelineRun, in repo: DevRepo) throws {}
    func log(of run: DevPipelineRun, in repo: DevRepo) throws -> String { "" }

    func pullRequests(in repo: DevRepo) throws -> [DevPullRequest] {
        try list(repo, [Self.pull(repo, number: 1)])
    }

    static func pull(_ repo: DevRepo, number: Int) -> DevPullRequest {
        DevPullRequest(repoID: repo.id, repo: repo.name, number: number, title: "Linked", author: nil, headBranch: nil,
                       baseBranch: nil, isDraft: false, checks: DevChecks(), review: .none, updatedAt: nil,
                       url: "https://example.com/pull/\(number)")
    }

    func detail(of pull: DevPullRequest, in repo: DevRepo) throws -> DevPullDetail {
        DevPullDetail(body: "", headSHA: "a", baseRef: "main", baseSHA: "b", commits: [], comments: [], diff: "", truncated: false)
    }

    func perform(_ action: DevPullAction, on pull: DevPullRequest, in repo: DevRepo) throws {}
    func risk(of pull: DevPullRequest, in repo: DevRepo) throws -> PullRequestRisk { throw ItemFailure() }
    func checkOut(_ request: SafeLaneRequest, in repo: DevRepo) throws -> URL { throw ItemFailure() }

    func item(at address: DevItemAddress, in repo: DevRepo) throws -> DevLinkedItem {
        lock.withLock { _itemRepos.append(repo) }
        if itemDelay > 0 { Thread.sleep(forTimeInterval: itemDelay) }
        if let itemError { throw itemError }
        switch address.kind {
        case .pull: return .pull(Self.pull(repo, number: Int(address.item) ?? 0))
        case .commit:
            return .commit(DevCommit(repoID: repo.id, repo: repo.name, sha: address.item, message: "Linked", author: nil,
                                     date: nil, url: "https://example.com/c"))
        case .run, .pipeline:
            return .run(DevPipelineRun(repoID: repo.id, repo: repo.name, runID: Int(address.item) ?? 0, title: "Linked",
                                       pipeline: "CI", branch: nil, event: nil, state: .succeeded, isFinished: true,
                                       detail: "", startedAt: nil, updatedAt: nil, url: "https://example.com/r"))
        }
    }
}

/// A provider that does not read single items, as an app's own may not.
private struct PlainProvider: DevelopmentProvider {
    var kind: RepoProviderKind { .github }
    var capabilities: ProviderCapabilities { [.pullRequests, .commits, .pipelines] }
    func allowsImage(_ url: URL?) -> Bool { false }
    func commits(in repo: DevRepo) throws -> [DevCommit] { [] }
    func runs(in repo: DevRepo) throws -> [DevPipelineRun] { [] }
    func rerun(_ run: DevPipelineRun, in repo: DevRepo, failedOnly: Bool) throws {}
    func cancel(_ run: DevPipelineRun, in repo: DevRepo) throws {}
    func log(of run: DevPipelineRun, in repo: DevRepo) throws -> String { "" }
    func pullRequests(in repo: DevRepo) throws -> [DevPullRequest] { [] }
    func detail(of pull: DevPullRequest, in repo: DevRepo) throws -> DevPullDetail { throw ItemFailure() }
    func perform(_ action: DevPullAction, on pull: DevPullRequest, in repo: DevRepo) throws {}
    func risk(of pull: DevPullRequest, in repo: DevRepo) throws -> PullRequestRisk { throw ItemFailure() }
    func checkOut(_ request: SafeLaneRequest, in repo: DevRepo) throws -> URL { throw ItemFailure() }
}

@MainActor
final class LinkedItemTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "devmate-link-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func model(_ provider: any DevelopmentProvider, names: [String] = ["one", "two"],
                       loadDeadline: TimeInterval = 90, linkTimeout: TimeInterval = 25) -> DevelopmentModel {
        let repos = names.map {
            DevRepo(id: "example/\($0)", name: $0, path: root.path, remote: "example/\($0)", provider: .github)
        }
        let source = RegistryRepoSource(
            bundleID: "com.example.devmate-sample",
            fallback: RepoCatalog(sections: [RepoSection(name: "Apps", repos: repos)]),
            directory: root.appendingPathComponent("registry", isDirectory: true),
            lastGoodFile: root.appendingPathComponent("cache/last-good.json")
        )
        return DevelopmentModel(provider: provider, source: source, defaults: defaults, home: root,
                                loadDeadline: loadDeadline, linkTimeout: linkTimeout)
    }

    private func wait(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func pull(_ remote: String = "example/one", _ number: String = "7") -> DevItemAddress {
        DevItemAddress(kind: .pull, remote: remote, item: number)
    }

    func testALinkShowsItsItemBeforeTheListFinishes() async {
        let provider = LinkProvider()
        provider.blockLists = true
        let development = model(provider)
        development.load(.pullRequests, force: true)
        development.openLink(pull())
        await wait { development.link?.phase == .shown }
        XCTAssertEqual(development.link?.phase, .shown)
        XCTAssertTrue(development.pulls.isLoading)
        XCTAssertEqual(development.visiblePulls.first?.number, 7)
        XCTAssertEqual(development.pull?.number, 7)
        XCTAssertEqual(development.segment, .pullRequests)
        provider.listGate.signal()
        provider.listGate.signal()
        await wait { development.pulls.loadedAt != nil }
        XCTAssertEqual(development.visiblePulls.map(\.number).sorted(), [1, 1, 7])
        XCTAssertEqual(development.pull?.number, 7)
    }

    func testAnItemThatTimesOutOffersRetry() async {
        let provider = LinkProvider()
        provider.itemDelay = 1
        let development = model(provider, linkTimeout: 0.2)
        development.openLink(pull())
        XCTAssertEqual(development.link?.phase, .reading)
        await wait { if case .failed? = development.link?.phase { true } else { false } }
        guard case .failed(let message)? = development.link?.phase else { return XCTFail("expected a failure") }
        XCTAssertTrue(message.contains("did not answer"))
        XCTAssertNil(development.pull)
        provider.itemDelay = 0
        development.retryLink()
        await wait { development.link?.phase == .shown }
        XCTAssertEqual(development.pull?.number, 7)
    }

    func testAnItemThatFailsShowsThePlainMessage() async {
        let provider = LinkProvider()
        provider.itemError = ItemFailure()
        let development = model(provider)
        development.openLink(pull())
        await wait { development.link?.phase != .reading }
        XCTAssertEqual(development.link?.phase, .failed("Nothing there."))
        development.dismissLink()
        XCTAssertNil(development.link)
    }

    func testAnItemInARepositoryTheListLacksStillReads() async {
        let provider = LinkProvider()
        let development = model(provider)
        development.openLink(pull("example/elsewhere", "9"))
        await wait { development.link?.phase == .shown }
        XCTAssertEqual(provider.itemRepos.map(\.remote), ["example/elsewhere"])
        XCTAssertEqual(development.visiblePulls.map(\.number), [9])
        XCTAssertEqual(development.pull?.number, 9)
    }

    func testALinkedRepositoryInTheListUsesTheListedOne() async {
        let provider = LinkProvider()
        let development = model(provider)
        development.openLink(pull("Example/One", "7"))
        await wait { development.link?.phase == .shown }
        XCTAssertEqual(provider.itemRepos.map(\.id), ["example/one"])
    }

    func testCommitAndRunLinksOpenTheirOwnSegment() async {
        let provider = LinkProvider()
        let development = model(provider)
        development.openLink(DevItemAddress(kind: .commit, remote: "example/one", item: "abc1234"))
        await wait { development.link?.phase == .shown }
        XCTAssertEqual(development.segment, .commits)
        XCTAssertEqual(development.commit?.sha, "abc1234")
        development.openLink(DevItemAddress(kind: .run, remote: "example/one", item: "42"))
        await wait { development.link?.phase == .shown }
        XCTAssertEqual(development.segment, .pipelines)
        XCTAssertEqual(development.run?.runID, 42)
    }

    func testAProviderThatCannotReadOneItemSaysSo() async {
        let development = model(PlainProvider())
        development.openLink(pull())
        await wait { development.link?.phase != .reading }
        guard case .failed(let message)? = development.link?.phase else { return XCTFail("expected a failure") }
        XCTAssertTrue(message.contains("cannot read a single item"))
    }

    func testWithoutALinkTheListsAreUnchanged() async {
        let development = model(LinkProvider())
        development.load(.pullRequests, force: true)
        await wait { development.pulls.loadedAt != nil }
        XCTAssertNil(development.link)
        XCTAssertEqual(development.visiblePulls.count, 2)
        XCTAssertEqual(development.segments.map(\.title), ["Repos", "Pulls", "Commits", "Pipelines", "Skills"])
    }

    func testAListWhereEveryRepositoryFailedSaysSoAndStops() async {
        let provider = LinkProvider()
        provider.failAll = true
        let development = model(provider)
        development.load(.pullRequests, force: true)
        await wait { development.pulls.loadedAt != nil }
        XCTAssertFalse(development.pulls.isLoading)
        XCTAssertTrue(development.pulls.failedEntirely)
        XCTAssertEqual(development.pulls.errors.count, 2)
    }

    func testARepositoryThatDoesNotFinishIsReportedAndTheRestShow() async {
        let provider = LinkProvider()
        provider.slow = ["two"]
        let development = model(provider, loadDeadline: 0.5)
        let started = Date()
        development.load(.commits, force: true)
        await wait { development.commits.loadedAt != nil }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
        XCTAssertEqual(development.commits.value.map(\.repo), ["one"])
        XCTAssertEqual(development.commits.errors.count, 1)
        XCTAssertTrue(development.commits.errors[0].contains("not read within"))
        XCTAssertFalse(development.commits.failedEntirely)
        XCTAssertFalse(development.commits.isLoading)
    }

    func testRowsShowWhileTheRestOfTheListIsStillBeingRead() async {
        let provider = LinkProvider()
        provider.slow = ["two"]
        let development = model(provider, loadDeadline: 5)
        development.load(.commits, force: true)
        await wait { !development.commits.value.isEmpty }
        XCTAssertTrue(development.commits.isLoading)
        XCTAssertEqual(development.commits.value.map(\.repo), ["one"])
        await wait { development.commits.loadedAt != nil }
        XCTAssertEqual(development.commits.value.count, 2)
    }

    func testAnOldSelectionIsClearedWhileTheLinkLoadsAndNeverShownAsTheLinkedItem() async {
        let provider = LinkProvider()
        let development = model(provider)
        development.load(.pullRequests, force: true)
        await wait { development.pulls.loadedAt != nil }
        development.selectedPull = "example/two#1"
        development.selectedCommit = "example/two@abc1234"
        development.selectedRun = "example/two/9"
        XCTAssertEqual(development.pull?.repo, "two")

        provider.itemDelay = 0.4
        development.openLink(pull())
        XCTAssertEqual(development.link?.phase, .reading)
        XCTAssertNil(development.selectedPull)
        XCTAssertNil(development.selectedCommit)
        XCTAssertNil(development.selectedRun)
        XCTAssertNil(development.pull)

        await wait { development.link?.phase == .shown }
        XCTAssertEqual(development.selectedPull, "example/one#7")
        XCTAssertEqual(development.pull?.number, 7)
        XCTAssertEqual(development.pull?.repo, "one")
    }

    func testAFailedLinkLeavesNoOldItemShown() async {
        let provider = LinkProvider()
        let development = model(provider)
        development.load(.pullRequests, force: true)
        await wait { development.pulls.loadedAt != nil }
        development.selectedPull = "example/two#1"
        provider.itemError = ItemFailure()
        development.openLink(pull())
        await wait { development.link?.phase != .reading }
        XCTAssertEqual(development.link?.phase, .failed("Nothing there."))
        XCTAssertNil(development.selectedPull)
        XCTAssertNil(development.pull)
    }

    func testAListThatFinishesLaterDoesNotBringTheOldSelectionBack() async {
        let provider = LinkProvider()
        let development = model(provider)
        development.load(.pullRequests, force: true)
        await wait { development.pulls.loadedAt != nil }
        development.selectedPull = "example/two#1"

        provider.blockLists = true
        development.load(.pullRequests, force: true)
        development.openLink(pull())
        await wait { development.link?.phase == .shown }
        XCTAssertEqual(development.pull?.number, 7)
        provider.listGate.signal()
        provider.listGate.signal()
        await wait { !development.pulls.isLoading }
        XCTAssertEqual(development.selectedPull, "example/one#7")
        XCTAssertEqual(development.pull?.number, 7)
        XCTAssertEqual(development.pull?.repo, "one")
    }

    func testThePersonCanChooseAnotherRowAfterTheLinkOpens() async {
        let development = model(LinkProvider())
        development.load(.pullRequests, force: true)
        await wait { development.pulls.loadedAt != nil }
        development.openLink(pull())
        await wait { development.link?.phase == .shown }
        XCTAssertEqual(development.pull?.number, 7)

        development.selectedPull = "example/two#1"
        XCTAssertEqual(development.pull?.repo, "two")
        XCTAssertEqual(development.pull?.number, 1)

        development.selectedPull = "example/one#7"
        XCTAssertEqual(development.pull?.number, 7)
    }

    func testDismissingAShownLinkClearsItsDetails() async {
        let development = model(LinkProvider())
        development.openLink(pull("example/elsewhere", "9"))
        await wait { development.link?.phase == .shown }
        development.dismissLink()
        XCTAssertNil(development.selectedPull)
        XCTAssertNil(development.pull)
        XCTAssertTrue(development.visiblePulls.isEmpty)
    }
}

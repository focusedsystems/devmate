import DevMateCore
@testable import DevMateUI
import XCTest

/// A provider with the optional hooks filled in, for the model's newer APIs.
private final class GapsProvider: DevelopmentProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _commitSinces: [Date?] = []
    private var _answered: [Int] = []
    var pulls: [DevPullRequest] = []
    var runList: [DevPipelineRun] = []
    var discoveredPulls: [DevPullRequest]?
    var discoveredRuns: [DevPipelineRun]?
    var refreshedRuns: [DevPipelineRun]?
    var discoveredCommits: [DevCommit]?
    var discoveryFailure: Error?
    var kindValue: RepoProviderKind = .github
    var approvals: [Int: [RunApproval]] = [:]

    var kind: RepoProviderKind { kindValue }
    var capabilities: ProviderCapabilities { [.pullRequests, .commits, .pipelines] }
    var commitSinces: [Date?] { lock.withLock { _commitSinces } }
    func allowsImage(_ url: URL?) -> Bool { false }

    func commits(in repo: DevRepo) throws -> [DevCommit] {
        lock.withLock { _commitSinces.append(nil) }
        return []
    }

    func commits(in repo: DevRepo, since date: Date?) throws -> [DevCommit] {
        lock.withLock { _commitSinces.append(date) }
        return []
    }

    /// A repository whose runs wait until `gate` is signalled.
    var held: String?
    let gate = DispatchSemaphore(value: 0)

    func runs(in repo: DevRepo) throws -> [DevPipelineRun] {
        if repo.id == lock.withLock({ held }) { gate.wait() }
        return runList.filter { $0.repoID == repo.id }
    }
    func rerun(_ run: DevPipelineRun, in repo: DevRepo, failedOnly: Bool) throws {}
    func cancel(_ run: DevPipelineRun, in repo: DevRepo) throws {}
    func log(of run: DevPipelineRun, in repo: DevRepo) throws -> String { "" }
    func pullRequests(in repo: DevRepo) throws -> [DevPullRequest] { pulls.filter { $0.repoID == repo.id } }
    func detail(of pull: DevPullRequest, in repo: DevRepo) throws -> DevPullDetail {
        DevPullDetail(body: "", headSHA: "abc", baseRef: "main", baseSHA: "def", commits: [], comments: [], diff: "", truncated: false)
    }

    func perform(_ action: DevPullAction, on pull: DevPullRequest, in repo: DevRepo) throws {}
    func risk(of pull: DevPullRequest, in repo: DevRepo) throws -> PullRequestRisk {
        throw NSError(domain: "example", code: 1)
    }

    func checkOut(_ request: SafeLaneRequest, in repo: DevRepo) throws -> URL { throw NSError(domain: "example", code: 1) }

    func discoverPulls() async throws -> [DevPullRequest]? {
        if let discoveryFailure { throw discoveryFailure }
        return discoveredPulls
    }
    func discoverRuns() async throws -> [DevPipelineRun]? {
        if let discoveryFailure { throw discoveryFailure }
        return discoveredRuns
    }
    func refreshDiscoveredRuns() async throws -> [DevPipelineRun]? { refreshedRuns }
    func discoverCommits(since date: Date?) async throws -> [DevCommit]? {
        if let discoveryFailure { throw discoveryFailure }
        return discoveredCommits
    }
    func pendingApprovals(for runs: [DevPipelineRun], in repo: DevRepo) async throws -> [Int: [RunApproval]] { approvals }
}

private final class FakeInbox: NotificationsProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var rows: [DevNotification] = []
    var calls: [String] { lock.withLock { _calls } }
    var kind: RepoProviderKind { .github }

    private func note(_ call: String) { lock.withLock { _calls.append(call) } }

    func notifications(includeRead: Bool, limit: Int) async throws -> [DevNotification] {
        note("list:\(includeRead)")
        return includeRead ? rows : rows.filter(\.unread)
    }

    func markRead(_ notification: DevNotification) async throws { note("read:\(notification.id)") }
    func markDone(_ notification: DevNotification) async throws { note("done:\(notification.id)") }
    func unsubscribe(_ notification: DevNotification) async throws { note("unsubscribe:\(notification.id)") }
    func markAllRead() async throws { note("all") }
}

@MainActor
final class DevelopmentGapsModelTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-gaps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "devmate-gaps-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func model(_ provider: GapsProvider, inbox: FakeInbox? = nil, names: [String] = ["one"]) -> DevelopmentModel {
        let repos = names.map {
            DevRepo(id: "example/\($0)", name: $0, path: root.path, remote: "example/\($0)", provider: .github)
        }
        let source = RegistryRepoSource(
            bundleID: "com.example.devmate-gaps",
            fallback: RepoCatalog(sections: [RepoSection(name: "Apps", repos: repos)]),
            directory: root.appendingPathComponent("registry", isDirectory: true),
            lastGoodFile: root.appendingPathComponent("cache/last-good.json")
        )
        return DevelopmentModel(provider: provider, source: source, defaults: defaults, home: root, notifications: inbox)
    }

    private func model(_ providers: [GapsProvider]) -> DevelopmentModel {
        let repos = [DevRepo(id: "example/one", name: "one", path: root.path, remote: "example/one", provider: .github)]
        let source = RegistryRepoSource(
            bundleID: "com.example.devmate-gaps",
            fallback: RepoCatalog(sections: [RepoSection(name: "Apps", repos: repos)]),
            directory: root.appendingPathComponent("registry", isDirectory: true),
            lastGoodFile: root.appendingPathComponent("cache/last-good.json")
        )
        return DevelopmentModel(providers: providers, source: source, defaults: defaults, home: root)
    }

    private struct Unreachable: LocalizedError { var errorDescription: String? { "host unreachable" } }

    private func wait(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    private func pull(_ number: Int, repo: String = "one", id: String? = nil, title: String = "Change", author: String? = "example",
                      updated: TimeInterval = 100, prefix: String = "#") -> DevPullRequest {
        DevPullRequest(repoID: id ?? "example/\(repo)", repo: repo, number: number, title: title, author: author,
                       headBranch: "work", baseBranch: "main", isDraft: false, checks: DevChecks(), review: .none,
                       updatedAt: Date(timeIntervalSince1970: updated), url: "https://example.invalid/example/\(repo)/pull/\(number)",
                       referencePrefix: prefix)
    }

    private func run(_ id: Int, repo: String = "one", state: DevPipelineRun.State = .succeeded, finished: Bool = true,
                     started: TimeInterval = 100, pipeline: String = "CI", definition: Int? = 1,
                     partial: Bool = false) -> DevPipelineRun {
        DevPipelineRun(repoID: "example/\(repo)", repo: repo, runID: id, title: "Run \(id)", pipeline: pipeline, branch: "main",
                       event: nil, state: state, isFinished: finished, detail: "",
                       startedAt: Date(timeIntervalSince1970: started), updatedAt: Date(timeIntervalSince1970: started + 30),
                       url: "https://example.invalid/runs/\(id)", runNumber: "\(id)", definitionID: definition, isPartial: partial)
    }

    // MARK: Search the list

    func testPullSearchTakesHashAndTheHostsOwnPrefix() {
        let github = pull(12)
        let azure = pull(12, prefix: "!")
        for needle in ["12", "#12", "!12"] {
            XCTAssertTrue(DevelopmentModel.matches(github, needle: needle), needle)
            XCTAssertTrue(DevelopmentModel.matches(azure, needle: needle), needle)
        }
        XCTAssertFalse(DevelopmentModel.matches(github, needle: "!13"))
        XCTAssertTrue(DevelopmentModel.matches(github, needle: "chan"))
        XCTAssertTrue(DevelopmentModel.matches(github, needle: "work"))
        XCTAssertFalse(DevelopmentModel.matches(github, needle: "#"))
    }

    func testRunSearchAlsoReadsWhoStartedItAndItsNumber() {
        var row = run(5)
        row.triggeredBy = "Alex Doe"
        XCTAssertTrue(DevelopmentModel.matches(row, needle: "alex"))
        XCTAssertTrue(DevelopmentModel.matches(row, needle: "5"))
        XCTAssertFalse(DevelopmentModel.matches(row, needle: "sam"))
    }

    // MARK: Failed, running, approval

    func testFailedMeansTheLatestRunOfThePipelineFailedOrPartlyFailed() async {
        let provider = GapsProvider()
        provider.runList = [
            run(1, state: .failed, started: 10),
            run(2, state: .succeeded, started: 20),
            run(3, state: .failed, started: 30, pipeline: "Other", definition: 2),
            run(4, state: .needsAction, started: 40, pipeline: "Third", definition: 3, partial: true),
            run(5, state: .failed, started: 15, pipeline: "Third", definition: 3),
        ]
        let development = model(provider)
        development.loadRuns(force: true)
        await wait { development.runs.loadedAt != nil }
        development.runFilter = .failed
        XCTAssertEqual(Set(development.visibleRuns.map(\.runID)), [3, 4])
        XCTAssertEqual(development.runCount(.failed), 2)
        development.runFilter = .succeeded
        XCTAssertEqual(development.visibleRuns.map(\.runID), [2])
    }

    func testApprovalPillCountsOnlyRunsHeldOnAnApproval() async {
        let provider = GapsProvider()
        provider.runList = [run(1, state: .running, finished: false), run(2, state: .running, finished: false, pipeline: "Other", definition: 2),
                            run(3, state: .needsAction, pipeline: "Third", definition: 3)]
        provider.approvals = [1: [RunApproval(id: "a1", kind: .manualValidation), RunApproval(id: "a2", kind: .environment)]]
        let development = model(provider)
        development.loadRuns(force: true)
        await wait { !development.pendingApprovals.isEmpty }
        XCTAssertEqual(development.approvalRunCount, 1)
        XCTAssertEqual(development.runCount(.approval), 1)
        XCTAssertEqual(development.approvals(for: provider.runList[0]).count, 2)
        development.runFilter = .approval
        XCTAssertEqual(development.visibleRuns.map(\.runID), [1])
        XCTAssertFalse(development.isAwaitingApproval(provider.runList[2]))
    }

    func testAnOpenedLinkRunCountsAsWaitingAndOnItsHost() async {
        let provider = GapsProvider()
        provider.approvals = [9: [RunApproval(id: "m1", kind: .manualValidation)]]
        let development = model(provider)
        var linked = run(9, state: .running, finished: false)
        linked.repoID = "link:example/other"
        linked.repo = "other"
        development.show(.run(linked), for: DevItemAddress(kind: .run, remote: "example/other", item: "9"))
        await wait { !development.pendingApprovals.isEmpty }
        XCTAssertEqual(development.approvalRunCount, 1)
        XCTAssertEqual(development.runCount(.approval), 1)
        XCTAssertEqual(development.runCount(host: .github), 1)
        XCTAssertEqual(development.host(ofRepo: "link:example/other"), .github)
    }

    func testAnApprovalFlagFromTheHostCountsToo() {
        var held = run(1, state: .running, finished: false)
        held.awaitingApproval = true
        let development = model(GapsProvider())
        XCTAssertTrue(development.isAwaitingApproval(held))
        held.isFinished = true
        XCTAssertFalse(development.isAwaitingApproval(held))
    }

    func testClearingTheLastApprovalDropsThePill() async {
        let provider = GapsProvider()
        provider.runList = [run(1, state: .running, finished: false)]
        provider.approvals = [1: [RunApproval(id: "a1", kind: .manualValidation)]]
        let development = model(provider)
        development.loadRuns(force: true)
        await wait { !development.pendingApprovals.isEmpty }
        development.runFilter = .approval
        provider.approvals = [:]
        await development.refreshApprovals()
        XCTAssertNil(development.runFilter)
    }

    // MARK: Refreshing in place

    func testARefreshKeepsTheLastRunsAndTheSelectionUntilItFinishes() async {
        let provider = GapsProvider()
        provider.runList = [run(1, repo: "one", started: 20), run(2, repo: "two", started: 10)]
        let development = model(provider, names: ["one", "two"])
        development.loadRuns(force: true)
        await wait { development.runs.loadedAt != nil }
        XCTAssertEqual(development.runs.value.count, 2)
        development.selectedRun = development.runs.value.last?.id
        provider.held = "example/two"
        let refresh = development.loadRuns(force: true)
        // The first repository answers at once; the list must not shrink to it.
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(development.runs.isLoading)
        XCTAssertEqual(development.runs.value.map(\.runID), [1, 2])
        XCTAssertEqual(development.run?.runID, 2)
        provider.gate.signal()
        await refresh?.value
        XCTAssertEqual(development.runs.value.map(\.runID), [1, 2])
        XCTAssertEqual(development.run?.runID, 2)
    }

    // MARK: Mine and Others on commits

    func testMineAndOthersFilterCommitsByTheSignedInAccount() {
        let viewer = DevViewer(names: ["octocat"])
        let mine = DevCommit(repoID: "example/one", repo: "one", sha: "a1", message: "Mine", author: "Octo Cat", date: nil,
                             url: "https://example.invalid/a1", authorLogin: "OctoCat")
        let theirs = DevCommit(repoID: "example/one", repo: "one", sha: "b2", message: "Theirs", author: "Someone",
                               date: nil, url: "https://example.invalid/b2", authorLogin: "someone")
        XCTAssertTrue(mine.isAuthored(by: viewer))
        XCTAssertFalse(theirs.isAuthored(by: viewer))
        XCTAssertFalse(mine.isAuthored(by: nil))
        let development = model(GapsProvider())
        development.commits.value = [mine, theirs]
        development.viewers[.github] = viewer
        XCTAssertEqual(development.mineCommitCount, 1)
        XCTAssertEqual(development.othersCommitCount, 1)
        development.pullsOnlyMine = true
        XCTAssertEqual(development.visibleCommits.map(\.sha), ["a1"])
        development.pullsOnlyOthers = true
        XCTAssertFalse(development.pullsOnlyMine)
        XCTAssertEqual(development.visibleCommits.map(\.sha), ["b2"])
    }

    // MARK: Removing pulls

    func testAMergedPullLeavesTheListAtOnceAndStaysOutWhileTheHostLags() async throws {
        let provider = GapsProvider()
        provider.pulls = [pull(7), pull(8)]
        let development = model(provider)
        development.loadPulls(force: true)
        await wait { development.pulls.loadedAt != nil }
        XCTAssertEqual(development.pulls.value.map(\.number).sorted(), [7, 8])
        development.selectedPull = pull(7).id

        try await development.perform(.merge(.squash, headSHA: "abc", baseRef: "main"), on: pull(7))
        XCTAssertEqual(development.pulls.value.map(\.number), [8])
        XCTAssertNil(development.selectedPull)

        // The host still lists it a moment later; the row stays out.
        try? await Task.sleep(for: .milliseconds(2_300))
        XCTAssertEqual(development.pulls.value.map(\.number), [8])
    }

    func testCommentingKeepsThePullInTheList() async throws {
        let provider = GapsProvider()
        provider.pulls = [pull(7)]
        let development = model(provider)
        development.loadPulls(force: true)
        await wait { development.pulls.loadedAt != nil }
        try await development.perform(.comment("hello"), on: pull(7))
        await wait { !development.pulls.isLoading }
        XCTAssertEqual(development.pulls.value.map(\.number), [7])
    }

    // MARK: Discovery

    func testDiscoveredRowsJoinTheListsAndTheirRepositoryIsKnown() async throws {
        let provider = GapsProvider()
        provider.pulls = [pull(1)]
        provider.discoveredPulls = [pull(9, repo: "elsewhere", id: "link:example/elsewhere"), pull(1)]
        provider.discoveredRuns = [run(50, repo: "elsewhere").withRepoID("link:example/elsewhere")]
        let development = model(provider)
        await development.loadAll(force: true)
        XCTAssertEqual(Set(development.allPulls.map(\.id)), ["example/one#1", "link:example/elsewhere#9"])
        XCTAssertEqual(development.allRuns.map(\.repoID), ["link:example/elsewhere"])
        let standIn = try development.resolve("link:example/elsewhere")
        XCTAssertEqual(standIn.remote, "example/elsewhere")
        XCTAssertEqual(standIn.provider, .github)
        XCTAssertEqual(development.repoEntries(development.allPulls.map(\.repoID)).map(\.repo.id).sorted(),
                       ["example/one", "link:example/elsewhere"])
    }

    func testAFailingDiscoverySourceKeepsTheOtherRowsAndIsNamed() async {
        let github = GapsProvider()
        github.pulls = [pull(1)]
        github.discoveredPulls = [pull(9, repo: "elsewhere", id: "link:example/elsewhere")]
        let azure = GapsProvider()
        azure.kindValue = .azureDevOps
        azure.discoveryFailure = Unreachable()
        let development = model([github, azure])
        await development.loadAll(force: true)
        XCTAssertEqual(Set(development.allPulls.map(\.id)), ["example/one#1", "link:example/elsewhere#9"])
        XCTAssertEqual(development.pulls.errors, ["\(RepoProviderKind.azureDevOps.chipTitle): host unreachable"])
        XCTAssertFalse(development.pulls.failedEntirely)
        XCTAssertEqual(development.runs.errors, development.pulls.errors)
        XCTAssertEqual(development.commits.errors, development.pulls.errors)

        azure.discoveryFailure = nil
        await development.loadAll(force: true)
        XCTAssertTrue(development.pulls.errors.isEmpty)
        XCTAssertTrue(development.runs.errors.isEmpty)
        XCTAssertTrue(development.commits.errors.isEmpty)
    }

    func testAHostWithoutDiscoveryReadsOnlyTheRegistry() async {
        let provider = GapsProvider()
        provider.pulls = [pull(1)]
        let development = model(provider)
        await development.loadAll(force: true)
        XCTAssertEqual(development.allPulls.count, 1)
        XCTAssertTrue(development.pulls.errors.isEmpty)
    }

    func testCommitWindowReadsSinceThatDate() async {
        let provider = GapsProvider()
        let development = model(provider)
        development.commitWindow = 3 * 86_400
        await development.loadAll(force: true)
        let sinces = provider.commitSinces
        XCTAssertEqual(sinces.count, 1)
        let since = try? XCTUnwrap(sinces.first ?? nil)
        XCTAssertEqual(since?.timeIntervalSinceNow ?? 0, -3 * 86_400, accuracy: 5)
    }

    func testNoWindowReadsTheDefaultListing() async {
        let provider = GapsProvider()
        let development = model(provider)
        await development.loadAll(force: true)
        XCTAssertEqual(provider.commitSinces.count, 1)
        XCTAssertNil(provider.commitSinces[0])
    }

    // MARK: Refresh policy

    func testPolicyKeepsRowsAFailedRepositoryDidNotAnswer() async {
        let provider = GapsProvider()
        let now = Date().timeIntervalSince1970
        provider.runList = [run(1, started: now - 200), run(2, started: now - 100)]
        let development = model(provider)
        development.usesPipelineRefreshPolicy = true
        development.loadRuns(force: true)
        await wait { development.runs.loadedAt != nil }
        XCTAssertEqual(development.allRuns.count, 2)
        provider.runList = [run(2, state: .failed, started: now - 100)]
        development.runs.isLoading = false
        development.loadRuns(force: true)
        await wait { development.runs.value.first { $0.runID == 2 }?.state == .failed }
        XCTAssertEqual(Set(development.allRuns.map(\.runID)), [1, 2])
    }

    func testBetweenDiscoveriesTheHostRereadsItsDiscoveredRuns() async {
        let provider = GapsProvider()
        let now = Date().timeIntervalSince1970
        provider.discoveredRuns = [run(5, repo: "elsewhere", state: .running, finished: false, started: now - 60)]
        let development = model(provider)
        development.usesPipelineRefreshPolicy = true
        development.loadRuns(force: true)
        await wait { development.runs.loadedAt != nil }
        XCTAssertEqual(development.allRuns.first { $0.runID == 5 }?.state, .running)
        // The next read is not a discovery, so only the refresh answers.
        provider.discoveredRuns = nil
        provider.refreshedRuns = [run(5, repo: "elsewhere", state: .succeeded, started: now - 60)]
        development.runs.isLoading = false
        development.loadRuns(force: true)
        await wait { development.allRuns.first { $0.runID == 5 }?.state == .succeeded }
        XCTAssertEqual(development.allRuns.filter { $0.runID == 5 }.count, 1)
    }

    func testRefreshIfDueWaitsForTheCadenceAndStaysQuietWhenOff() async {
        let provider = GapsProvider()
        provider.runList = [run(1, state: .running, finished: false)]
        let development = model(provider)
        development.refreshRunsIfDue(visible: true)
        XCTAssertFalse(development.runs.isLoading)
        development.usesPipelineRefreshPolicy = true
        development.refreshRunsIfDue(visible: true)
        XCTAssertTrue(development.runs.isLoading)
        await wait { development.runs.loadedAt != nil }
        development.refreshRunsIfDue(visible: true)
        XCTAssertFalse(development.runs.isLoading)
    }

    // MARK: Search across lists

    func testSearchRulesFollowTheGlobalSearch() {
        let pulls = [pull(27391, title: "Fix the build"), pull(2, title: "Docs", author: "sam")]
        let commits = [DevCommit(repoID: "example/one", repo: "one", sha: "abcdef1234567", message: "Fix the cache\nlong", author: "alex",
                                 date: nil, url: "u")]
        let runs = [run(27391, pipeline: "Deploy"), run(7, pipeline: "Build")]
        func hits(_ query: String, limit: Int = 8) -> [DevSearchHit] {
            DevelopmentModel.searchHits(query: query, pulls: pulls, commits: commits, runs: runs, limit: limit, host: { _ in "GitHub" })
        }
        XCTAssertEqual(hits("#27391").map(\.category), [.pullRequests, .pipelines])
        XCTAssertEqual(hits("!27391").count, 2)
        XCTAssertEqual(hits("fix").map(\.matched), ["Title: Fix the build", "Message: Fix the cache"])
        XCTAssertEqual(hits("abcdef1").map(\.matched), ["SHA: abcdef1234"])
        XCTAssertEqual(hits("sam").map(\.matched), ["Author: sam"])
        XCTAssertEqual(hits("deploy").first?.title, "Deploy 27391")
        XCTAssertEqual(hits("a", limit: 1).filter { $0.category == .pullRequests }.count, 1)
        XCTAssertTrue(hits("nothing like this").isEmpty)
        XCTAssertEqual(hits("#27391").first?.item, .pull(pulls[0]))
        XCTAssertEqual(hits("#27391").first?.subtitle, "#27391 · one · example")
    }

    func testModelSearchIsEmptyForBlankQueriesAndFindsLoadedRows() async {
        let provider = GapsProvider()
        provider.pulls = [pull(3, title: "Tidy")]
        let development = model(provider)
        await development.loadAll(force: true)
        XCTAssertTrue(development.search("  ").isEmpty)
        XCTAssertEqual(development.search("tidy").map(\.title), ["Tidy"])
    }

    // MARK: Activity

    func testRecentActivityIsNewestFirstAndCanHideMine() async {
        var first = pull(1)
        first.recentComments = [DevRecentComment(id: "a", author: "Me", body: "mine", date: Date(timeIntervalSince1970: 50)),
                                DevRecentComment(id: "b", author: "sam", body: "theirs", date: Date(timeIntervalSince1970: 90))]
        var second = pull(2)
        second.recentComments = [DevRecentComment(id: "c", author: "alex", body: "newest", date: Date(timeIntervalSince1970: 120))]
        let provider = GapsProvider()
        provider.pulls = [first, second]
        let development = model(provider)
        await development.loadAll(force: true)
        development.viewers[.github] = DevViewer(names: ["me"])
        XCTAssertEqual(development.recentActivity().map(\.comment.id), ["c", "b", "a"])
        XCTAssertEqual(development.recentActivity(hideMine: true).map(\.comment.id), ["c", "b"])
        XCTAssertEqual(development.recentActivity(limit: 1).count, 1)
    }

    // MARK: Groups

    func testOptionClickStyleToggleCollapsesEveryGroup() async {
        let provider = GapsProvider()
        provider.pulls = [pull(1), pull(2, repo: "two")]
        let development = model(provider, names: ["one", "two"])
        await development.loadAll(force: true)
        development.togglePullGroup("example/one", all: true)
        XCTAssertEqual(development.collapsedPullGroups, ["example/one", "example/two"])
        development.togglePullGroup("example/one", all: true)
        XCTAssertTrue(development.collapsedPullGroups.isEmpty)
        development.togglePullGroup("example/two", all: false)
        XCTAssertEqual(development.collapsedPullGroups, ["example/two"])
    }

    // MARK: Hooks

    func testLightboxAnnouncesItselfBeforeShowing() {
        let development = model(GapsProvider())
        var announced: [DevLightboxItem] = []
        development.onWillPresentLightbox = { item in
            announced.append(item)
        }
        development.openLightbox(.pull(pull(1)))
        development.openLightbox(.pull(pull(2)))
        XCTAssertEqual(announced.count, 2)
        XCTAssertNotNil(development.lightbox)
    }

    func testAppLinkRouterGetsLinksTheModelDoesNotOwn() {
        var routed: [URL] = []
        let slots = DevelopmentSlots(routeLink: { url in
            routed.append(url)
            return url.host == "app.example.invalid"
        })
        let source = RegistryRepoSource(bundleID: "com.example.devmate-gaps",
                                        fallback: RepoCatalog(sections: []),
                                        directory: root.appendingPathComponent("registry", isDirectory: true),
                                        lastGoodFile: root.appendingPathComponent("cache/last-good.json"))
        let development = DevelopmentModel(provider: GapsProvider(), source: source, slots: slots, defaults: defaults, home: root)
        XCTAssertTrue(development.openInLightbox(URL(string: "https://app.example.invalid/x")!))
        XCTAssertFalse(development.openInLightbox(URL(string: "https://other.example.invalid/x")!))
        XCTAssertEqual(routed.count, 2)
    }

    func testCopiedCallbackHearsEveryCopy() {
        let development = model(GapsProvider())
        var heard: [String] = []
        development.onCopied = { heard.append($0) }
        DevWeb.copy("https://example.invalid/pull/1")
        XCTAssertEqual(heard, ["https://example.invalid/pull/1"])
        development.onCopied = nil
        DevWeb.copy("later")
        XCTAssertEqual(heard.count, 1)
    }

    // MARK: Inbox

    func testInboxListsUnreadThenAllAndMarksThings() async {
        let inbox = FakeInbox()
        inbox.rows = [
            DevNotification(id: "1", reason: .mention, unread: true, updatedAt: nil, title: "A", subject: .pullRequest,
                            subjectAPIURL: "https://api.example.invalid/repos/example/one/pulls/4", repository: "example/one",
                            repositoryWebURL: "https://example.invalid/example/one"),
            DevNotification(id: "2", reason: .subscribed, unread: false, updatedAt: nil, title: "B", subject: .issue,
                            subjectAPIURL: nil, repository: "example/one", repositoryWebURL: "https://example.invalid/example/one"),
        ]
        let development = model(GapsProvider(), inbox: inbox)
        development.loadInbox(force: true)
        await wait { development.inboxLoadedAt != nil }
        XCTAssertEqual(development.inbox.map(\.id), ["1"])
        XCTAssertEqual(development.unreadNotificationCount, 1)

        development.setInboxShowsRead(true)
        await wait { development.inbox.count == 2 }
        XCTAssertEqual(development.inbox.map(\.id), ["1", "2"])

        development.markRead(inbox.rows[0])
        await wait { development.unreadNotificationCount == 0 }
        XCTAssertFalse(development.inbox[0].unread)

        development.markDone(inbox.rows[1])
        await wait { development.inbox.count == 1 }
        development.markAllNotificationsRead()
        await wait { inbox.calls.contains("all") }
        XCTAssertEqual(inbox.calls.filter { $0.hasPrefix("list") }, ["list:false", "list:true"])
        XCTAssertTrue(inbox.calls.contains("read:1") && inbox.calls.contains("done:2"))
    }

    func testReadNotificationsLeaveTheUnreadList() async {
        let inbox = FakeInbox()
        inbox.rows = [DevNotification(id: "1", reason: .mention, unread: true, updatedAt: nil, title: "A", subject: .issue,
                                      subjectAPIURL: nil, repository: "example/one", repositoryWebURL: "u")]
        let development = model(GapsProvider(), inbox: inbox)
        development.loadInbox(force: true)
        await wait { development.inboxLoadedAt != nil }
        development.unsubscribe(inbox.rows[0])
        await wait { development.inbox.isEmpty }
        XCTAssertTrue(development.inbox.isEmpty)
        XCTAssertTrue(inbox.calls.contains("unsubscribe:1"))
    }

    func testNotificationOpensTheKnownPullInTheList() async {
        let inbox = FakeInbox()
        let provider = GapsProvider()
        provider.pulls = [pull(4)]
        let development = model(provider, inbox: inbox)
        await development.loadAll(force: true)
        let note = DevNotification(id: "1", reason: .mention, unread: false, updatedAt: nil, title: "A", subject: .pullRequest,
                                   subjectAPIURL: "https://api.example.invalid/repos/example/one/pulls/4", repository: "example/one",
                                   repositoryWebURL: "https://example.invalid/example/one")
        XCTAssertEqual(development.pull(for: note)?.number, 4)
        development.open(note)
        XCTAssertEqual(development.segment, .pullRequests)
        XCTAssertEqual(development.selectedPull, "example/one#4")
    }

    func testBackgroundRefreshReadsTheListsWithoutTheTabOpen() async {
        let provider = GapsProvider()
        provider.pulls = [pull(1)]
        let development = model(provider)
        development.startBackgroundRefresh(every: 60, whileInactive: true)
        await wait { development.pulls.loadedAt != nil && development.commits.loadedAt != nil }
        development.stopBackgroundRefresh()
        XCTAssertEqual(development.allPulls.count, 1)
    }
}

private extension DevPipelineRun {
    func withRepoID(_ id: String) -> DevPipelineRun {
        var copy = self
        copy.repoID = id
        return copy
    }
}

// MARK: - Graph filters and skill folders

extension DevelopmentGapsModelTests {
    func testAGraphClickNarrowsTheListAndAGainClearsIt() {
        let development = model(GapsProvider(), names: ["one", "two"])
        development.pulls = DevLoaded(value: [pull(1, repo: "one"), pull(2, repo: "two"), pull(3, repo: "two")])
        let filter = DevChartFilter(.repository, value: "two")
        development.segment = .pullRequests
        development.toggleChartFilter(filter, in: .pullRequests)
        XCTAssertEqual(development.chartFilter, filter)
        XCTAssertEqual(development.visiblePulls.map(\.number).sorted(), [2, 3])
        XCTAssertEqual(development.chartPulls.count, 3, "the graphs keep charting every bucket")

        development.toggleChartFilter(filter, in: .pullRequests)
        XCTAssertNil(development.chartFilter)
        XCTAssertEqual(development.visiblePulls.count, 3)
    }

    func testAnotherBucketReplacesTheFilterAndEachSegmentKeepsItsOwn() {
        let development = model(GapsProvider(), names: ["one", "two"])
        development.pulls = DevLoaded(value: [pull(1, repo: "one"), pull(2, repo: "two")])
        development.segment = .pullRequests
        development.toggleChartFilter(DevChartFilter(.repository, value: "two"), in: .pullRequests)
        development.toggleChartFilter(DevChartFilter(.repository, value: "one"), in: .pullRequests)
        XCTAssertEqual(development.visiblePulls.map(\.number), [1])
        development.toggleChartFilter(DevChartFilter(.outcome, value: "Failed"), in: .pipelines)
        XCTAssertEqual(development.chartFilters[.pullRequests]?.value, "one")
        development.segment = .pipelines
        XCTAssertEqual(development.chartFilter?.dimension, .outcome)
        development.clearChartFilter(in: .pipelines)
        XCTAssertNil(development.chartFilter)
        XCTAssertNotNil(development.chartFilters[.pullRequests])
    }

    func testSettingSkillFoldersRereadsSkills() async throws {
        let development = model(GapsProvider())
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let skill = shared.appendingPathComponent("skills/tidy", isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try "---\nname: tidy\ndescription: Tidies\n---\n".write(to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        development.segment = .skills
        development.setExtraSkillFolders([SkillCatalog.ExtraFolder(source: "Shared", folder: shared)])
        await wait { development.skills.value.contains { $0.source == "Shared" } }
        XCTAssertTrue(development.skills.value.contains { $0.name == "tidy" && $0.source == "Shared" })
    }

    func testSkillFolderEditingAddsEachFolderOnceAndRemoves() {
        let a = root.appendingPathComponent("a", isDirectory: true)
        let b = root.appendingPathComponent("b", isDirectory: true)
        let file = root.appendingPathComponent("note.txt")
        let isFolder: (URL) -> Bool = { $0.lastPathComponent != "note.txt" }
        var folders = SkillFolderEditing.adding([a, b, a, file], to: [], isFolder: isFolder)
        XCTAssertEqual(folders.map(\.source), ["a", "b"])
        folders = SkillFolderEditing.adding([a], to: folders, isFolder: isFolder)
        XCTAssertEqual(folders.count, 2)
        folders = SkillFolderEditing.removing([a.standardizedFileURL.path], from: folders)
        XCTAssertEqual(folders.map(\.source), ["b"])
    }

    func testSkillFolderStoreKeepsTheListUnderTheAppsKey() {
        let store = SkillFolderStore(key: "skillFolders", suiteName: suite)
        XCTAssertEqual(store.load(), [])
        let folders = [SkillCatalog.ExtraFolder(source: "Shared", folder: root)]
        store.save(folders)
        XCTAssertEqual(SkillFolderStore(key: "skillFolders", suiteName: suite).load(), folders)
        XCTAssertEqual(SkillFolderStore(key: "other", suiteName: suite).load(), [])
    }
}

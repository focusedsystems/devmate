import DevMateCore
@testable import DevMateUI
import XCTest

/// A host that lists one pull request and one run per repository, opened by
/// the author its repository's name ends with.
private final class HostProvider: DevelopmentProvider, @unchecked Sendable {
    let kind: RepoProviderKind
    var capabilities: ProviderCapabilities = [.pullRequests, .commits, .pipelines]

    init(_ kind: RepoProviderKind) { self.kind = kind }

    func allowsImage(_ url: URL?) -> Bool { false }
    func viewer() throws -> DevViewer? { DevViewer(names: ["me"]) }

    func commits(in repo: DevRepo) throws -> [DevCommit] {
        [DevCommit(repoID: repo.id, repo: repo.name, sha: "abc1234", message: "Change", author: "me", date: Date(),
                   url: "https://example.com/c")]
    }

    func runs(in repo: DevRepo) throws -> [DevPipelineRun] {
        let state: DevPipelineRun.State = repo.name.hasPrefix("a") ? .failed : .succeeded
        return [DevPipelineRun(repoID: repo.id, repo: repo.name, runID: 1, title: "Build", pipeline: "CI", branch: "main",
                               event: "push", state: state, isFinished: true, detail: "", startedAt: Date(),
                               updatedAt: Date(), url: "https://example.com/r")]
    }

    func rerun(_ run: DevPipelineRun, in repo: DevRepo, failedOnly: Bool) throws {}
    func cancel(_ run: DevPipelineRun, in repo: DevRepo) throws {}
    func log(of run: DevPipelineRun, in repo: DevRepo) throws -> String { "" }

    func pullRequests(in repo: DevRepo) throws -> [DevPullRequest] {
        let author = repo.name.hasSuffix("mine") ? "me" : "someone"
        return [DevPullRequest(repoID: repo.id, repo: repo.name, number: 1, title: "Change", author: author,
                               headBranch: "work", baseBranch: "main", isDraft: false, checks: DevChecks(), review: .none,
                               updatedAt: Date(), url: "https://example.com/p")]
    }

    func detail(of pull: DevPullRequest, in repo: DevRepo) throws -> DevPullDetail {
        DevPullDetail(body: "", headSHA: "a", baseRef: "main", baseSHA: "b", commits: [], comments: [], diff: "", truncated: false)
    }

    func perform(_ action: DevPullAction, on pull: DevPullRequest, in repo: DevRepo) throws {}

    func risk(of pull: DevPullRequest, in repo: DevRepo) throws -> PullRequestRisk {
        throw CancellationError()
    }

    func checkOut(_ request: SafeLaneRequest, in repo: DevRepo) throws -> URL { URL(fileURLWithPath: repo.path) }
}

@MainActor
final class MultiHostTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-hosts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "devmate-hosts-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func model() -> DevelopmentModel {
        let repos = [
            DevRepo(id: "gh-mine", name: "a-mine", path: root.path, remote: "example/a-mine", provider: .github),
            DevRepo(id: "gh-other", name: "b-other", path: root.path, remote: "example/b-other", provider: .github),
            DevRepo(id: "az-other", name: "c-other", path: root.path, remote: "Example/c-other", provider: .azureDevOps),
        ]
        let source = RegistryRepoSource(
            bundleID: "com.example.devmate-hosts",
            fallback: RepoCatalog(sections: [RepoSection(name: "Apps", repos: repos)]),
            directory: root.appendingPathComponent("registry", isDirectory: true),
            lastGoodFile: root.appendingPathComponent("cache/last-good.json")
        )
        return DevelopmentModel(providers: [HostProvider(.github), HostProvider(.azureDevOps)], source: source,
                                defaults: defaults, home: root)
    }

    private func wait(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testListsMixEveryHostAndAChipShowsOne() async {
        let development = model()
        XCTAssertEqual(development.hosts, [.github, .azureDevOps])
        development.loadRuns(force: true)
        development.loadPulls(force: true)
        await wait { development.runs.loadedAt != nil && development.pulls.loadedAt != nil }
        XCTAssertEqual(development.visibleRuns.count, 3)
        XCTAssertEqual(development.runCount(host: .github), 2)
        XCTAssertEqual(development.runCount(host: .azureDevOps), 1)
        XCTAssertEqual(development.pullCount(host: .azureDevOps), 1)

        development.repoFilter = "gh-mine"
        development.toggleHost(.azureDevOps)
        XCTAssertNil(development.repoFilter, "a repository belongs to one host, so a host chip clears it")
        XCTAssertEqual(development.visibleRuns.map(\.repoID), ["az-other"])
        XCTAssertEqual(development.visiblePulls.map(\.repoID), ["az-other"])
        development.toggleHost(.azureDevOps)
        XCTAssertNil(development.hostFilter)
        XCTAssertEqual(development.visiblePulls.count, 3)
    }

    func testStatePillsCountWithinTheChosenHost() async {
        let development = model()
        development.loadRuns(force: true)
        await wait { development.runs.loadedAt != nil }
        XCTAssertEqual(development.runCount(.failed), 1)
        XCTAssertEqual(development.runCount(.succeeded), 2)
        development.toggleRunFilter(.failed)
        XCTAssertEqual(development.visibleRuns.map(\.repoID), ["gh-mine"])
        XCTAssertEqual(development.runCount(.succeeded), 2, "counts stay put while a pill is on")
        development.toggleRunFilter(.failed)
        XCTAssertNil(development.runFilter)
    }

    func testMineAndOthersAreOppositesAndExclusive() async {
        let development = model()
        development.loadPulls(force: true)
        await wait { development.pulls.loadedAt != nil && development.viewers.count == 2 }
        XCTAssertEqual(development.minePullCount, 1)
        XCTAssertEqual(development.othersPullCount, 2)

        development.pullsOnlyOthers = true
        XCTAssertEqual(Set(development.visiblePulls.map(\.repoID)), ["gh-other", "az-other"])
        development.pullsOnlyMine = true
        XCTAssertFalse(development.pullsOnlyOthers)
        XCTAssertEqual(development.visiblePulls.map(\.repoID), ["gh-mine"])
        development.pullsOnlyOthers = true
        XCTAssertFalse(development.pullsOnlyMine)
        XCTAssertTrue(defaults.bool(forKey: "devmate.development.pullsOnlyOthers"))
        XCTAssertFalse(defaults.bool(forKey: "devmate.development.pullsOnlyMine"))
    }

    func testHostChoiceIsRemembered() {
        let development = model()
        development.toggleHost(.azureDevOps)
        XCTAssertEqual(model().hostFilter, .azureDevOps)
    }

    func testLightboxKeepsATrailAndShowInListSelects() async {
        let development = model()
        development.loadPulls(force: true)
        await wait { development.pulls.loadedAt != nil }
        let first = development.pulls.value[0]
        let second = development.pulls.value[1]
        development.toggleHost(.azureDevOps)
        development.openLightbox(.pull(first))
        development.openLightbox(.pull(second))
        XCTAssertEqual(development.lightbox?.entries.count, 2)
        development.lightboxBack()
        XCTAssertEqual(development.lightbox?.current, .pull(first))
        development.showInList(.pull(first))
        XCTAssertNil(development.lightbox)
        XCTAssertEqual(development.segment, .pullRequests)
        XCTAssertEqual(development.selectedPull, first.id)
        XCTAssertTrue(development.visiblePulls.contains { $0.id == first.id }, "filters that hide it are cleared")
    }

    func testCommitsGroupUnderTheirRepositoryWithinTheChosenHost() async {
        let development = model()
        development.loadCommits(force: true)
        await wait { development.commits.loadedAt != nil }
        XCTAssertEqual(Set(development.visibleCommitGroups.map(\.repoID)), ["gh-mine", "gh-other", "az-other"])
        development.toggleHost(.github)
        XCTAssertEqual(Set(development.visibleCommitGroups.map(\.repoID)), ["gh-mine", "gh-other"])
        XCTAssertEqual(development.commitCount(host: .azureDevOps), 1)
    }

    func testACommitOpensInTheLightboxAndInItsList() async {
        let development = model()
        development.loadCommits(force: true)
        await wait { development.commits.loadedAt != nil }
        let commit = development.commits.value[0]
        development.openLightbox(.commit(commit))
        XCTAssertEqual(development.lightboxTitle(.commit(commit)), "\(commit.repo) abc1234")
        development.showInList(.commit(commit))
        XCTAssertEqual(development.segment, .commits)
        XCTAssertEqual(development.selectedCommit, commit.id)
    }

    func testAnAddressWithAnOrganisationIsOnAzureDevOps() {
        let address = DevItemAddress(kind: .pull, remote: "Example/c-other", item: "1", organization: "https://example.invalid/org")
        XCTAssertEqual(DevelopmentModel.host(of: address, among: [.github, .azureDevOps]), .azureDevOps)
        let plain = DevItemAddress(kind: .pull, remote: "example/a-mine", item: "1")
        XCTAssertEqual(DevelopmentModel.host(of: plain, among: [.github, .azureDevOps]), .github)
    }
}

final class LightboxHistoryTests: XCTestCase {
    func testFollowingALinkDropsWhatWasAhead() {
        var history = LightboxHistory("a")
        history.push("b")
        history.push("c")
        history.back()
        history.back()
        XCTAssertTrue(history.canGoForward)
        history.push("d")
        XCTAssertEqual(history.entries, ["a", "d"])
        history.push("d")
        XCTAssertEqual(history.entries.count, 2, "a link to the place shown changes nothing")
        history.go(to: 0)
        XCTAssertEqual(history.current, "a")
        history.replaceCurrent(with: "z")
        XCTAssertEqual(history.entries, ["z", "d"])
    }
}

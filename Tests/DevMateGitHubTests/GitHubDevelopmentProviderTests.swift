import DevMateCore
@testable import DevMateGitHub
import XCTest

final class GitHubDevelopmentProviderTests: XCTestCase {
    private func repo(remote: String?) -> DevRepo {
        DevRepo(id: "example/widget", name: "widget", path: "/tmp/widget", remote: remote, provider: .github)
    }

    func testACommitsDiffIsAskedForByItsExactHash() {
        XCTAssertEqual(GitHubDevelopmentProvider.commitDiffArguments(slug: "example/widget", sha: "abc1234"),
                       ["api", "-H", "Accept: application/vnd.github.diff", "repos/example/widget/commits/abc1234"])
    }

    func testAddressComesFromTheRemote() {
        let cases: [(String?, String, String)] = [
            ("example/app", "example", "app"),
            ("https://github.com/example/app.git", "example", "app"),
            ("git@example.com:example/app.git", "example", "app"),
            (nil, "fallback", "widget"),
        ]
        for (remote, owner, name) in cases {
            let address = GitHubDevelopmentProvider.address(of: repo(remote: remote), defaultOwner: "fallback")
            XCTAssertEqual(address.owner, owner)
            XCTAssertEqual(address.name, name)
        }
    }

    func testMergeIsPinnedToTheHeadAndNeverAdmin() {
        for method in DevMergeMethod.allCases {
            let arguments = GitHubDevelopmentProvider.arguments(for: .merge(method, headSHA: "abc123", baseRef: "main"), number: 7,
                                                                slug: "example/app")
            XCTAssertEqual(Array(arguments.suffix(2)), ["--match-head-commit", "abc123"])
            XCTAssertFalse(arguments.contains("--admin"))
            XCTAssertFalse(arguments.contains("--auto"))
        }
    }

    func testMergedHeadsIgnoreOtherBases() throws {
        let json = #"[{"headRefOid":"a","baseRefName":"main"},{"headRefOid":"b","baseRefName":"release"}]"#
        let rows = try GitHubJSON.decoder.decode([GitHubCLI.MergedPull].self, from: Data(json.utf8))
        XCTAssertEqual(GitHubCLI.heads(rows, base: "main"), ["a"])
    }

    func testTextStaysOneArgument() {
        let hostile = "--admin; rm -rf /"
        let arguments = GitHubDevelopmentProvider.arguments(for: .comment(hostile), number: 7, slug: "example/app")
        XCTAssertEqual(Array(arguments.suffix(2)), ["--body", hostile])
    }

    func testDetailDecodesAndMarksAMissingDiffTruncated() throws {
        let json = """
        {"body":"Why","headRefOid":"abc","commits":[{"oid":"abc","messageHeadline":"Subject","messageBody":"Body",
        "authors":[{"name":"Example Person","login":"example"}],"committedDate":"2026-01-02T03:04:05Z"}],
        "comments":[{"id":"c1","author":{"login":"example"},"body":"Looks fine","createdAt":"2026-01-02T03:04:05Z",
        "url":"https://example.com/c1"}]}
        """
        let view = try GitHubJSON.decoder.decode(GitHubDevelopmentProvider.PullView.self, from: Data(json.utf8))
        let detail = GitHubDevelopmentProvider.detail(view, diff: nil, baseRef: "main", baseSHA: "def", repo: repo(remote: "example/app"), url: "https://example.com/pull/7")
        XCTAssertEqual(detail.headSHA, "abc")
        XCTAssertEqual(detail.commits.first?.message, "Subject\n\nBody")
        XCTAssertEqual(detail.comments.first?.author, "example")
        XCTAssertTrue(detail.truncated)
    }

    func testRunStateMapsToTheNeutralState() {
        let run = WorkflowRun(repo: "app", databaseId: 1, displayTitle: "Build", workflowName: "ci", status: "completed",
                              conclusion: "failure", url: "https://example.com/run/1")
        let neutral = GitHubDevelopmentProvider.run(run, repo: repo(remote: "example/app"))
        XCTAssertEqual(neutral.state, .failed)
        XCTAssertTrue(neutral.isFinished)
    }

    // MARK: Pinned to the commit on screen

    private let shown = String(repeating: "a", count: 40)
    private let moved = String(repeating: "b", count: 40)
    private let baseSHA = String(repeating: "c", count: 40)
    private let advanced = String(repeating: "d", count: 40)

    /// A stand-in `gh` that logs its arguments and answers from files.
    private func fakeGH(head: String, baseRef: String = "main", baseSHA: String? = nil,
                        history: String = "ahead") throws -> (provider: GitHubDevelopmentProvider, log: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-gh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("log")
        FileManager.default.createFile(atPath: log.path, contents: Data())
        let view = #"{"body":"Why","headRefOid":"\#(shown)","commits":[],"comments":[]}"#
        let script = """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(log.path)'
        case "$1 $2" in
          "pr view") printf '%s' '\(view)' ;;
          "api -H") printf 'compared diff' ;;
          "api repos/example/app/compare/"*) printf '%s\\n' '\(history)' ;;
          "api repos/example/app/pulls/7") printf '%s\\t%s\\t%s\\n' '\(head)' '\(baseRef)' '\(baseSHA ?? self.baseSHA)' ;;
        esac
        exit 0
        """
        let executable = folder.appendingPathComponent("gh")
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (GitHubDevelopmentProvider(defaultOwner: "example", executable: executable.path), log)
    }

    private func pull() -> DevPullRequest {
        DevPullRequest(repoID: "example/widget", repo: "widget", number: 7, title: "Change", author: "example",
                       headBranch: "work", baseBranch: "main", isDraft: false, checks: DevChecks(), review: .none,
                       updatedAt: nil, url: "https://example.com/pull/7")
    }

    private func log(_ file: URL) throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }

    private var pinnedActions: [DevPullAction] {
        [.approve(headSHA: shown, baseRef: "main"),
         .requestChanges("Please fix", headSHA: shown, baseRef: "main"),
         .merge(.squash, headSHA: shown, baseRef: "main")]
    }

    func testReviewIsSubmittedForTheCommitShown() throws {
        let (provider, file) = try fakeGH(head: shown)
        try provider.perform(.approve(headSHA: shown, baseRef: "main"), on: pull(), in: repo(remote: "example/app"))
        let text = try log(file)
        XCTAssertTrue(text.contains("repos/example/app/pulls/7/reviews"))
        XCTAssertTrue(text.contains("event=APPROVE"))
        XCTAssertTrue(text.contains("commit_id=\(shown)"))
    }

    func testActionsAreRefusedWhenTheHeadMoved() throws {
        let (provider, file) = try fakeGH(head: moved)
        for action in pinnedActions {
            XCTAssertThrowsError(try provider.perform(action, on: pull(), in: repo(remote: "example/app")))
        }
        let text = try log(file)
        XCTAssertFalse(text.contains("/reviews"))
        XCTAssertFalse(text.contains("pr merge"))
    }

    func testActionsAreRefusedWhenTheBaseBranchChanged() throws {
        let (provider, file) = try fakeGH(head: shown, baseRef: "release")
        for action in pinnedActions {
            XCTAssertThrowsError(try provider.perform(action, on: pull(), in: repo(remote: "example/app")))
        }
        let text = try log(file)
        XCTAssertFalse(text.contains("/reviews"))
        XCTAssertFalse(text.contains("pr merge"))
    }

    func testABaseBranchWithALookalikeNameIsRefused() throws {
        let composed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"
        XCTAssertEqual(composed, decomposed)
        let (provider, file) = try fakeGH(head: shown, baseRef: decomposed)
        let action = DevPullAction.approve(headSHA: shown, baseRef: composed)
        XCTAssertThrowsError(try provider.perform(action, on: pull(), in: repo(remote: "example/app")))
        XCTAssertFalse(try log(file).contains("/reviews"))
    }

    func testABaseBranchThatOnlyAdvancedIsNotRefused() throws {
        let (provider, file) = try fakeGH(head: shown, baseSHA: advanced)
        for action in pinnedActions {
            XCTAssertNoThrow(try provider.perform(action, on: pull(), in: repo(remote: "example/app")))
        }
        XCTAssertTrue(try log(file).contains("pr merge"))
    }

    func testActionsAreRefusedWhenTheBaseBranchWasRewritten() throws {
        for history in ["diverged", "behind"] {
            let (provider, file) = try fakeGH(head: shown, history: history)
            let actions: [DevPullAction] = [.approve(headSHA: shown, baseRef: "main", baseSHA: baseSHA),
                                            .requestChanges("Please fix", headSHA: shown, baseRef: "main", baseSHA: baseSHA),
                                            .merge(.squash, headSHA: shown, baseRef: "main", baseSHA: baseSHA)]
            for action in actions {
                XCTAssertThrowsError(try provider.perform(action, on: pull(), in: repo(remote: "example/app")))
            }
            let text = try log(file)
            XCTAssertFalse(text.contains("/reviews"))
            XCTAssertFalse(text.contains("pr merge"))
        }
    }

    func testABaseBranchThatStillHoldsTheShownCommitIsNotRefused() throws {
        let (provider, file) = try fakeGH(head: shown)
        try provider.perform(.approve(headSHA: shown, baseRef: "main", baseSHA: baseSHA), on: pull(),
                             in: repo(remote: "example/app"))
        XCTAssertTrue(try log(file).contains("repos/example/app/compare/\(baseSHA)...main"))
    }

    func testDiffIsFetchedBetweenTheTwoExactCommits() throws {
        let (provider, file) = try fakeGH(head: shown)
        let detail = try provider.detail(of: pull(), in: repo(remote: "example/app"))
        XCTAssertEqual(detail.headSHA, shown)
        XCTAssertEqual(detail.baseRef, "main")
        XCTAssertEqual(detail.baseSHA, baseSHA)
        XCTAssertEqual(detail.diff, "compared diff")
        let text = try log(file)
        XCTAssertTrue(text.contains("repos/example/app/compare/\(baseSHA)...\(shown)"))
        XCTAssertTrue(text.contains("Accept: application/vnd.github.diff"))
        XCTAssertFalse(text.contains("pr diff"))
    }

    func testDetailIsRefusedWhenItsCommitsAreOfAnotherHead() throws {
        let (provider, file) = try fakeGH(head: moved)
        XCTAssertThrowsError(try provider.detail(of: pull(), in: repo(remote: "example/app")))
        XCTAssertFalse(try log(file).contains("/compare/"))
    }

    func testStateParsingRejectsAnythingButExactCommits() {
        XCTAssertEqual(GitHubDevelopmentProvider.parseState("\(shown)\tmain\t\(baseSHA)\n")?.baseRef, "main")
        XCTAssertNil(GitHubDevelopmentProvider.parseState("short\tmain\t\(baseSHA)"))
        XCTAssertNil(GitHubDevelopmentProvider.parseState("\(shown)\t\t\(baseSHA)"))
        XCTAssertNil(GitHubDevelopmentProvider.parseState("\(shown)\tmain"))
    }

    func testAnItemFromAnotherRepositoryIsRefused() throws {
        let (provider, file) = try fakeGH(head: shown)
        let other = DevRepo(id: "other/widget", name: "widget", path: "/tmp/widget", remote: "other/widget",
                            provider: .github)
        XCTAssertThrowsError(try provider.perform(.close, on: pull(), in: other))
        XCTAssertTrue(try log(file).isEmpty)
    }
}

final class GitHubDevelopmentGapsTests: XCTestCase {
    private let repo = DevRepo(id: "example/widget", name: "widget", path: "/tmp/widget", remote: "example/widget", provider: .github)

    func testPullFieldsFillFromTheList() throws {
        let json = """
        {"number":5,"title":"Change","author":{"login":"example"},"headRefName":"work","baseRefName":"main","isDraft":false,
        "url":"https://example.invalid/example/widget/pull/5","createdAt":"2026-01-02T03:04:05Z","updatedAt":"2026-01-03T03:04:05Z",
        "state":"OPEN","mergeable":"CONFLICTING","reviewDecision":"CHANGES_REQUESTED",
        "reviewRequests":[{"login":"pat"}],
        "latestReviews":[{"author":{"login":"alex"},"state":"APPROVED"},{"author":{"login":"sam"},"state":"CHANGES_REQUESTED"},{"author":{"login":"old"},"state":"DISMISSED"}],
        "comments":[{"id":"1","author":{"login":"sam"},"body":"one","createdAt":"2026-01-02T05:00:00Z","url":"u1"},
                    {"id":"2","author":{"login":"alex"},"body":"two","createdAt":"2026-01-03T05:00:00Z","url":"u2"}]}
        """
        let decoded = try GitHubJSON.decoder.decode(GitHubPullRequest.self, from: Data(json.utf8))
        let pull = GitHubDevelopmentProvider.pull(decoded, repo: repo)
        XCTAssertTrue(pull.hasConflicts)
        XCTAssertEqual(pull.state, .open)
        XCTAssertEqual(pull.commentCount, 2)
        XCTAssertEqual(pull.recentComments.map(\.id), ["2", "1"])
        XCTAssertNotNil(pull.createdAt)
        XCTAssertEqual(pull.reviewerDetails.map(\.name), ["alex", "sam", "pat"])
        XCTAssertEqual(pull.reviewerDetails.map(\.vote), [.approved, .rejected, .noVote])
        XCTAssertEqual(pull.reference, "#5")
    }

    func testMergedAndClosedPullsKeepTheirState() throws {
        func state(_ value: String, draft: Bool) throws -> DevPullState {
            let json = #"{"number":1,"title":"t","url":"u","state":"\#(value)","isDraft":\#(draft)}"#
            return GitHubDevelopmentProvider.pull(try GitHubJSON.decoder.decode(GitHubPullRequest.self, from: Data(json.utf8)),
                                                  repo: repo).state
        }
        XCTAssertEqual(try state("MERGED", draft: false), .merged)
        XCTAssertEqual(try state("CLOSED", draft: true), .closed)
        XCTAssertEqual(try state("OPEN", draft: true), .draft)
    }

    func testChecksListNamesStateAndLink() {
        func check(_ entry: CheckRollupEntry) -> DevPullCheck { GitHubDevelopmentProvider.check(entry) }
        XCTAssertEqual(check(CheckRollupEntry(name: "build", status: "COMPLETED", conclusion: "SUCCESS", detailsUrl: "https://example.invalid/b")).state, .success)
        XCTAssertEqual(check(CheckRollupEntry(name: "build", status: "COMPLETED", conclusion: "TIMED_OUT")).state, .failure)
        XCTAssertEqual(check(CheckRollupEntry(name: "build", status: "IN_PROGRESS")).state, .pending)
        XCTAssertEqual(check(CheckRollupEntry(name: "build", status: "COMPLETED", conclusion: "SKIPPED")).state, .skipped)
        XCTAssertEqual(check(CheckRollupEntry(name: "build", status: "COMPLETED", conclusion: "NEUTRAL")).state, .neutral)
        let status = check(CheckRollupEntry(context: "ci/legacy", state: "ERROR", targetUrl: "https://example.invalid/t"))
        XCTAssertEqual(status.name, "ci/legacy")
        XCTAssertEqual(status.state, .failure)
        XCTAssertEqual(status.detailsURL, "https://example.invalid/t")
    }

    func testRunsCarryTheirNumberCommitAndWorkflow() throws {
        let json = """
        {"databaseId":9,"displayTitle":"Build","workflowName":"CI","status":"completed","conclusion":"failure","url":"u",
        "number":14,"headSha":"abcdef","workflowDatabaseId":77}
        """
        let run = GitHubDevelopmentProvider.run(try GitHubJSON.decoder.decode(WorkflowRun.self, from: Data(json.utf8)), repo: repo)
        XCTAssertEqual(run.runNumber, "14")
        XCTAssertEqual(run.commitSHA, "abcdef")
        XCTAssertEqual(run.definitionID, 77)
        XCTAssertEqual(run.pipelineKey, "example/widget/77")
    }

    func testMergeMethodsExcludeTheOneGitHubCannotTake() {
        let provider = GitHubDevelopmentProvider(defaultOwner: "example", executable: nil)
        XCTAssertFalse(provider.mergeMethods.contains(.pullRequestSettings))
        XCTAssertThrowsError(try provider.perform(.merge(.pullRequestSettings, headSHA: "abc", baseRef: "main"),
                                                  on: GitHubDevelopmentProvider.pull(
                                                    GitHubPullRequest(repo: "widget", number: 1, title: "t", url: "u"), repo: repo),
                                                  in: repo))
    }

    func testNotificationsMapAndGuardTheirPaths() throws {
        let json = """
        [{"id":"123","unread":true,"reason":"review_requested","updated_at":"2026-01-02T03:04:05Z",
        "subject":{"title":"Change","url":"https://api.example.invalid/repos/example/widget/pulls/12","type":"PullRequest"},
        "repository":{"full_name":"example/widget","html_url":"https://example.invalid/example/widget"}}]
        """
        let threads = try GitHubJSON.decoder.decode([GitHubNotificationsProvider.Thread].self, from: Data(json.utf8))
        let note = GitHubNotificationsProvider.map(threads[0])
        XCTAssertEqual(note.id, "123")
        XCTAssertTrue(note.unread)
        XCTAssertEqual(note.reason, .reviewRequested)
        XCTAssertEqual(note.subject, .pullRequest)
        XCTAssertEqual(note.subjectNumber, 12)
        XCTAssertEqual(note.webURL, "https://example.invalid/example/widget/pull/12")
        XCTAssertNotNil(note.updatedAt)
        XCTAssertEqual(GitHubNotificationsProvider.listArguments(includeRead: true, pageSize: 50, page: 2),
                       ["api", "notifications?all=true&participating=false&per_page=50&page=2"])
        XCTAssertEqual(try GitHubNotificationsProvider.threadPath("123"), "notifications/threads/123")
        XCTAssertThrowsError(try GitHubNotificationsProvider.threadPath("123/../../user"))
        XCTAssertThrowsError(try GitHubNotificationsProvider.threadPath(""))
    }
}

import DevMateCore
@testable import DevMateGitHub
import XCTest

/// Reads one item through a stand-in `gh`: a script that prints canned answers
/// and records the arguments it was given.
final class GitHubLinkItemTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-gh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        printf '%s\\n' "$*" >> "$(dirname "$0")/calls.log"
        case "$*" in
        "pr view"*) printf '%s\\n' '{"number":7,"title":"Add widget","author":{"login":"example"},"headRefName":"work","baseRefName":"main","isDraft":true,"reviewDecision":"APPROVED","url":"https://example.com/example/app/pull/7","updatedAt":"2026-01-02T03:04:05Z"}' ;;
        "api repos/example/app/commits/"*) printf '%s\\n' '{"sha":"abcdef1234567890abcdef1234567890abcdef12","html_url":"https://example.com/example/app/commit/abcdef1","commit":{"message":"Fix widget\\n\\nMore","author":{"name":"Example User","date":"2026-01-02T03:04:05Z"}},"author":{"login":"example"}}' ;;
        "run view"*) printf '%s\\n' '{"databaseId":42,"displayTitle":"Build","workflowName":"CI","headBranch":"main","event":"push","status":"completed","conclusion":"success","createdAt":"2026-01-02T03:04:05Z","url":"https://example.com/example/app/actions/runs/42"}' ;;
        *) printf 'unexpected: %s\\n' "$*" >&2; exit 1 ;;
        esac
        """
        let path = folder.appendingPathComponent("stub")
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var provider: GitHubDevelopmentProvider {
        GitHubDevelopmentProvider(defaultOwner: "fallback", executable: folder.appendingPathComponent("stub").path)
    }

    private var calls: String {
        (try? String(contentsOf: folder.appendingPathComponent("calls.log"), encoding: .utf8)) ?? ""
    }

    private let repo = DevRepo(id: "example/app", name: "app", path: "/tmp/app", remote: "example/app", provider: .github)

    func testAPullRequestIsReadByNumberWithoutListing() throws {
        let item = try provider.item(at: DevItemAddress(kind: .pull, remote: "example/app", item: "7"), in: repo)
        guard case .pull(let pull) = item else { return XCTFail("expected a pull request") }
        XCTAssertEqual(pull.number, 7)
        XCTAssertEqual(pull.repoID, "example/app")
        XCTAssertTrue(pull.isDraft)
        XCTAssertEqual(pull.review, .approved)
        XCTAssertTrue(calls.hasPrefix("pr view 7 -R example/app --json "))
        XCTAssertFalse(calls.contains("pr list"))
    }

    func testACommitIsReadByHash() throws {
        let item = try provider.item(at: DevItemAddress(kind: .commit, remote: "example/app", item: "abcdef1"), in: repo)
        guard case .commit(let commit) = item else { return XCTFail("expected a commit") }
        XCTAssertEqual(commit.shortSHA, "abcdef1")
        XCTAssertEqual(commit.subject, "Fix widget")
        XCTAssertEqual(commit.author, "Example User")
        XCTAssertEqual(calls.trimmingCharacters(in: .whitespacesAndNewlines), "api repos/example/app/commits/abcdef1")
    }

    func testARunIsReadById() throws {
        let item = try provider.item(at: DevItemAddress(kind: .run, remote: "example/app", item: "42"), in: repo)
        guard case .run(let run) = item else { return XCTFail("expected a run") }
        XCTAssertEqual(run.runID, 42)
        XCTAssertEqual(run.state, .succeeded)
        XCTAssertTrue(calls.hasPrefix("run view 42 -R example/app --json "))
    }

    func testABadNumberOrHashNeverReachesTheCommand() {
        XCTAssertThrowsError(try provider.item(at: DevItemAddress(kind: .pull, remote: "example/app", item: "x"), in: repo))
        XCTAssertThrowsError(try provider.item(at: DevItemAddress(kind: .commit, remote: "example/app", item: "../x"), in: repo))
        XCTAssertEqual(calls, "")
    }

    func testARepositoryOutsideTheListUsesTheLinkedOwner() throws {
        let other = DevRepo(id: "link:other/tool", name: "tool", path: "", remote: "other/tool", provider: .github)
        _ = try provider.item(at: DevItemAddress(kind: .pull, remote: "other/tool", item: "7"), in: other)
        XCTAssertTrue(calls.hasPrefix("pr view 7 -R other/tool "))
    }
}

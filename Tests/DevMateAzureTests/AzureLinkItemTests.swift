import DevMateCore
import Foundation
import XCTest
@testable import DevMateAzure

/// Reads one item through a stand-in command: a script that prints canned
/// answers and records the arguments it was given.
final class AzureLinkItemTests: XCTestCase {
    private var folder: URL!
    private let repo = DevRepo(id: "Widgets/widget", name: "widget", path: "/tmp/widget", remote: "Widgets/widget",
                               provider: .azureDevOps)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-az-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        printf '%s\\n' "$*" >> "$(dirname "$0")/calls.log"
        case "$*" in
        *"/pullrequests/7?"*) printf '%s\\n' '{"pullRequestId":7,"title":"Add widget","status":"completed","createdBy":{"displayName":"Example User"},"sourceRefName":"refs/heads/work","targetRefName":"refs/heads/main","isDraft":false,"creationDate":"2026-01-02T03:04:05Z"}' ;;
        *"/commits/abcdef1234567890abcdef1234567890abcdef12?"*) printf '%s\\n' '{"commitId":"abcdef1234567890abcdef1234567890abcdef12","comment":"Fix widget","author":{"name":"Example User","date":"2026-01-02T03:04:05Z"}}' ;;
        *"/build/builds/42?"*) printf '%s\\n' '{"id":42,"buildNumber":"20260102.1","status":"completed","result":"succeeded","definition":{"id":1,"name":"CI"},"sourceBranch":"refs/heads/main","reason":"manual","repository":{"name":"widget"}}' ;;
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

    private var provider: AzureDevelopmentProvider {
        AzureDevelopmentProvider(cli: AzureCLI(organization: "https://devops.example.com/example",
                                               executable: folder.appendingPathComponent("stub").path))
    }

    private var calls: String {
        (try? String(contentsOf: folder.appendingPathComponent("calls.log"), encoding: .utf8)) ?? ""
    }

    func testAPullRequestIsReadByIdWithoutListing() throws {
        let item = try provider.item(at: DevItemAddress(kind: .pull, remote: "Widgets/widget", item: "7",
                                                        organization: "https://devops.example.com/example"), in: repo)
        guard case .pull(let pull) = item else { return XCTFail("expected a pull request") }
        XCTAssertEqual(pull.number, 7)
        XCTAssertEqual(pull.url, "https://devops.example.com/example/Widgets/_git/widget/pullrequest/7")
        XCTAssertTrue(calls.contains("/Widgets/_apis/git/repositories/widget/pullrequests/7?api-version=7.1"))
        XCTAssertFalse(calls.contains("searchCriteria"))
    }

    func testACommitIsReadByHash() throws {
        let sha = "abcdef1234567890abcdef1234567890abcdef12"
        let item = try provider.item(at: DevItemAddress(kind: .commit, remote: "Widgets/widget", item: sha), in: repo)
        guard case .commit(let commit) = item else { return XCTFail("expected a commit") }
        XCTAssertEqual(commit.sha, sha)
        XCTAssertEqual(commit.author, "Example User")
    }

    func testABuildIsReadByIdUnderTheLinkedProject() throws {
        let project = DevRepo(id: "link:Widgets/", name: "Widgets", path: "", remote: "Widgets/", provider: .azureDevOps)
        let item = try provider.item(at: DevItemAddress(kind: .run, remote: "Widgets/", item: "42"), in: project)
        guard case .run(let run) = item else { return XCTFail("expected a run") }
        XCTAssertEqual(run.runID, 42)
        XCTAssertEqual(run.repo, "widget")
        XCTAssertEqual(run.state, .succeeded)
        XCTAssertTrue(calls.contains("/Widgets/_apis/build/builds/42?api-version=7.1"))
    }

    func testALinkInAnotherOrganizationIsRefusedBeforeAnyCall() {
        XCTAssertThrowsError(try provider.item(at: DevItemAddress(kind: .pull, remote: "Widgets/widget", item: "7",
                                                                  organization: "https://devops.example.com/other"),
                                               in: repo))
        XCTAssertEqual(calls, "")
    }

    func testTheSameOrganizationMatchesWhateverItsCaseOrSlash() {
        XCTAssertTrue(AzureDevelopmentProvider.sameOrganization("https://DevOps.example.com/Example/",
                                                                "https://devops.example.com/example"))
        XCTAssertFalse(AzureDevelopmentProvider.sameOrganization("https://devops.example.com/a",
                                                                 "https://devops.example.com/b"))
    }
}

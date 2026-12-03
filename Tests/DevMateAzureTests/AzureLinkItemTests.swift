import DevMateCore
import Foundation
import Testing
@testable import DevMateAzure

/// Reads one item through a stand-in command: a script that prints canned
/// answers and records the arguments it was given.
@Suite struct AzureLinkItemTests {
    let folder: URL
    let repo = DevRepo(id: "Widgets/widget", name: "widget", path: "/tmp/widget", remote: "Widgets/widget",
                       provider: .azureDevOps)

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-az-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        echo "$*" >> "$(dirname "$0")/calls.log"
        case "$*" in
        *"/pullrequests/7?"*) echo '{"pullRequestId":7,"title":"Add widget","status":"completed","createdBy":{"displayName":"Example User"},"sourceRefName":"refs/heads/work","targetRefName":"refs/heads/main","isDraft":false,"creationDate":"2026-01-02T03:04:05Z"}' ;;
        *"/commits/abcdef1234567890abcdef1234567890abcdef12?"*) echo '{"commitId":"abcdef1234567890abcdef1234567890abcdef12","comment":"Fix widget","author":{"name":"Example User","date":"2026-01-02T03:04:05Z"}}' ;;
        *"/build/builds/42?"*) echo '{"id":42,"buildNumber":"20260102.1","status":"completed","result":"succeeded","definition":{"id":1,"name":"CI"},"sourceBranch":"refs/heads/main","reason":"manual","repository":{"name":"widget"}}' ;;
        *) echo "unexpected: $*" >&2; exit 1 ;;
        esac
        """
        let path = folder.appendingPathComponent("stub")
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }

    var provider: AzureDevelopmentProvider {
        AzureDevelopmentProvider(cli: AzureCLI(organization: "https://devops.example.com/example",
                                               executable: folder.appendingPathComponent("stub").path))
    }

    var calls: String { (try? String(contentsOf: folder.appendingPathComponent("calls.log"), encoding: .utf8)) ?? "" }

    @Test func aPullRequestIsReadByIdWithoutListing() throws {
        let item = try provider.item(at: DevItemAddress(kind: .pull, remote: "Widgets/widget", item: "7",
                                                        organization: "https://devops.example.com/example"), in: repo)
        guard case .pull(let pull) = item else { Issue.record("expected a pull request"); return }
        #expect(pull.number == 7)
        #expect(pull.url == "https://devops.example.com/example/Widgets/_git/widget/pullrequest/7")
        #expect(calls.contains("/Widgets/_apis/git/repositories/widget/pullrequests/7?api-version=7.1"))
        #expect(!calls.contains("searchCriteria"))
    }

    @Test func aCommitIsReadByHash() throws {
        let sha = "abcdef1234567890abcdef1234567890abcdef12"
        let item = try provider.item(at: DevItemAddress(kind: .commit, remote: "Widgets/widget", item: sha), in: repo)
        guard case .commit(let commit) = item else { Issue.record("expected a commit"); return }
        #expect(commit.sha == sha)
        #expect(commit.author == "Example User")
    }

    @Test func aBuildIsReadByIdUnderTheLinkedProject() throws {
        let project = DevRepo(id: "link:Widgets/", name: "Widgets", path: "", remote: "Widgets/", provider: .azureDevOps)
        let item = try provider.item(at: DevItemAddress(kind: .run, remote: "Widgets/", item: "42"), in: project)
        guard case .run(let run) = item else { Issue.record("expected a run"); return }
        #expect(run.runID == 42)
        #expect(run.repo == "widget")
        #expect(run.state == .succeeded)
        #expect(calls.contains("/Widgets/_apis/build/builds/42?api-version=7.1"))
    }

    @Test func aLinkInAnotherOrganizationIsRefusedBeforeAnyCall() {
        #expect(throws: AzureCLIError.self) {
            try provider.item(at: DevItemAddress(kind: .pull, remote: "Widgets/widget", item: "7",
                                                 organization: "https://devops.example.com/other"), in: repo)
        }
        #expect(calls == "")
    }

    @Test func theSameOrganizationMatchesWhateverItsCaseOrSlash() {
        #expect(AzureDevelopmentProvider.sameOrganization("https://DevOps.example.com/Example/", "https://devops.example.com/example"))
        #expect(!AzureDevelopmentProvider.sameOrganization("https://devops.example.com/a", "https://devops.example.com/b"))
    }
}

import DevMateCore
import Foundation
import Testing

struct PullActivityTests {
    private func system(_ body: String, at seconds: TimeInterval) -> DevPullComment {
        DevPullComment(id: UUID().uuidString, author: "Azure DevOps", body: body,
                       date: Date(timeIntervalSince1970: seconds), url: nil, isSystem: true)
    }

    @Test func refUpdateTextIsRecognised() {
        #expect(PullActivity.isRefUpdateText("The reference refs/heads/feature/example was updated."))
        #expect(PullActivity.isRefUpdateText("<p>The reference refs/heads/main was updated.</p>"))
        #expect(PullActivity.isRefUpdateText("The reference refs/heads/x was updated"))
        #expect(!PullActivity.isRefUpdateText("Example User voted 10"))
        #expect(!PullActivity.isRefUpdateText("See: The reference refs/heads/x was updated. Then more."))
    }

    @Test func onlySystemCommentsAreEverPushNotes() {
        #expect(PullActivity.isPushNote(commentType: "system", text: "updated the source branch", threadType: "RefUpdate"))
        #expect(PullActivity.isPushNote(commentType: "System", text: "The reference refs/heads/x was updated.", threadType: nil))
        #expect(!PullActivity.isPushNote(commentType: "text", text: "Please rename this.", threadType: "RefUpdate"))
        #expect(!PullActivity.isPushNote(commentType: "text", text: "The reference refs/heads/x was updated.", threadType: nil))
        #expect(!PullActivity.isPushNote(commentType: nil, text: "hi", threadType: "RefUpdate"))
    }

    @Test func hiddenThreadTypesIgnoreCase() {
        #expect(PullActivity.isHiddenThreadType("RefUpdate"))
        #expect(PullActivity.isHiddenThreadType("refupdate"))
        #expect(!PullActivity.isHiddenThreadType("VoteUpdate"))
        #expect(!PullActivity.isHiddenThreadType(nil))
    }

    @Test func entriesDropPushNotesAndFoldRepeats() {
        let comments = (0..<30).map { system("The reference refs/heads/feature/example was updated.", at: Double($0)) }
            + [system("Example User voted 10", at: 100),
               system("Policy status updated", at: 50),
               system("Policy status updated", at: 120),
               DevPullComment(id: "c", author: "Example User", body: "Looks good", date: nil, url: nil)]
        let entries = PullActivity.entries(comments)
        #expect(entries.map(\.text) == ["Policy status updated", "Example User voted 10"])
        #expect(entries.map(\.count) == [2, 1])
        #expect(entries[0].date == Date(timeIntervalSince1970: 120))
        #expect(PullActivity.conversation(comments).map(\.body) == ["Looks good"])
    }

    @Test func involvesMatchesAuthorOrReviewerIgnoringCase() {
        let pull = DevPullRequest(repoID: "r", repo: "r", number: 1, title: "t", author: "Example User", headBranch: nil,
                                  baseBranch: nil, isDraft: false, checks: DevChecks(), review: .none, updatedAt: nil,
                                  url: "u", reviewers: ["octocat"])
        #expect(pull.involves(DevViewer(names: ["example user"])))
        #expect(pull.involves(DevViewer(names: ["OctoCat"])))
        #expect(!pull.involves(DevViewer(names: ["someone"])))
        #expect(!pull.involves(nil))
    }

    @Test func pullsCachedBeforeReviewersStillDecode() throws {
        let json = #"{"repoID":"r","repo":"r","number":1,"title":"t","isDraft":false,"checks":{"passed":0,"failed":0,"pending":0,"skipped":0},"review":"No review","url":"u"}"#
        let pull = try JSONDecoder().decode(DevPullRequest.self, from: Data(json.utf8))
        #expect(pull.reviewers == nil)
    }
}

import DevMateCore
@testable import DevMateUI
import XCTest

final class DevelopmentViewHelpersTests: XCTestCase {
    private func pull(created: TimeInterval?, updated: TimeInterval?) -> DevPullRequest {
        DevPullRequest(repoID: "example/app", repo: "app", number: 1, title: "t", author: nil, headBranch: nil, baseBranch: nil,
                       isDraft: false, checks: DevChecks(), review: .none, updatedAt: updated.map { Date(timeIntervalSinceNow: -$0) },
                       url: "u", createdAt: created.map { Date(timeIntervalSinceNow: -$0) })
    }

    func testAgeLabelNamesCreatedUntilThereIsLaterActivity() {
        XCTAssertTrue(DevPullAge.label(for: pull(created: 7_200, updated: 7_200)).hasPrefix("Created"))
        XCTAssertTrue(DevPullAge.label(for: pull(created: 7_200, updated: 60)).hasPrefix("Updated"))
        XCTAssertTrue(DevPullAge.label(for: pull(created: nil, updated: 60)).isEmpty == false)
    }

    func testVoteColoursAndWords() {
        XCTAssertEqual(DevReviewerBubbles.color(.approved), .green)
        XCTAssertEqual(DevReviewerBubbles.color(.rejected), .orange)
        XCTAssertEqual(DevReviewerBubbles.color(.noVote), .gray)
        XCTAssertEqual(DevReviewVote.waitingForAuthor.title, "Waiting for author")
    }

    func testCheckSymbolsCoverEveryState() {
        for state in [DevPullCheck.State.pending, .success, .failure, .neutral, .skipped] {
            XCTAssertFalse(DevPullDetailView.symbol(state).isEmpty)
        }
        XCTAssertEqual(DevPullDetailView.color(.failure), .red)
    }
}

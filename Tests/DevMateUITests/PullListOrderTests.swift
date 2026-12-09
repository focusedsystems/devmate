import DevMateCore
import DevMateGit
@testable import DevMateUI
import XCTest

final class PullListOrderTests: XCTestCase {
    private func pull(_ number: Int, repo: String, updated: TimeInterval?) -> DevPullRequest {
        DevPullRequest(repoID: repo, repo: repo, number: number, title: "#\(number)", author: nil, headBranch: nil,
                       baseBranch: nil, isDraft: false, checks: DevChecks(), review: .none,
                       updatedAt: updated.map { Date(timeIntervalSince1970: $0) }, url: "u\(number)")
    }

    func testSortsByLastChangeEitherWay() {
        let rows = [pull(1, repo: "a", updated: 10), pull(2, repo: "a", updated: 30), pull(3, repo: "b", updated: 20)]
        XCTAssertEqual(DevelopmentModel.sortedPulls(rows, oldestFirst: false).map(\.number), [2, 3, 1])
        XCTAssertEqual(DevelopmentModel.sortedPulls(rows, oldestFirst: true).map(\.number), [1, 3, 2])
    }

    func testGroupsMostRecentlyActiveRepositoryFirstKeepingOrderWithin() {
        let rows = [pull(1, repo: "b", updated: 50), pull(2, repo: "a", updated: 40), pull(3, repo: "a", updated: 30)]
        let groups = DevelopmentModel.groupedPulls(rows)
        XCTAssertEqual(groups.map(\.repoID), ["b", "a"])
        XCTAssertEqual(groups[1].pulls.map(\.number), [2, 3])
        XCTAssertEqual(DevelopmentModel.groupedPulls(rows, oldestFirst: true).map(\.repoID), ["a", "b"])
    }

    func testGroupsByRegistryIdSoTwoOwnersStayApart() {
        func row(_ number: Int, id: String) -> DevPullRequest {
            DevPullRequest(repoID: id, repo: "app", number: number, title: "t", author: nil, headBranch: nil, baseBranch: nil,
                           isDraft: false, checks: DevChecks(), review: .none, updatedAt: Date(timeIntervalSince1970: Double(number)),
                           url: "u")
        }
        let groups = DevelopmentModel.groupedPulls([row(1, id: "first/app"), row(2, id: "second/app")])
        XCTAssertEqual(groups.map(\.repoID), ["second/app", "first/app"])
    }

    func testCreatedAtCountsAsActivityWhenNothingElseHappened() {
        var opened = pull(1, repo: "a", updated: nil)
        opened.createdAt = Date(timeIntervalSince1970: 99)
        XCTAssertEqual(opened.lastActivity, Date(timeIntervalSince1970: 99))
        let rows = [pull(2, repo: "a", updated: 50), opened]
        XCTAssertEqual(DevelopmentModel.sortedPulls(rows, oldestFirst: false).map(\.number), [1, 2])
    }

    func testSplitDiffEmphasisesOnlyTheChangedWords() {
        let patch = DiffParser.parse("""
        diff --git a/f b/f
        --- a/f
        +++ b/f
        @@ -1 +1 @@
        -let colour = red
        +let colour = blue
        """)
        let lines = patch.files[0].hunks[0].lines
        let emphasis = DevPullDiffHunk.intralineEmphasis(lines)
        XCTAssertEqual(emphasis[lines[0].id], 13..<16)
        XCTAssertEqual(emphasis[lines[1].id], 13..<17)
    }
}

import DevMateCore
import DevMateGit
@testable import DevMateUI
import Foundation
import XCTest

@MainActor
final class ChangesInspectorStateTests: XCTestCase {
    private struct Stub: ChangesSource {
        var result: Result<BranchChanges, RemoteChangesError>
        var place: ChangesPlace = .remote("studio-mac")
        func changes(scope: ChangeScope) async throws -> BranchChanges { try result.get() }
        func diff(of file: ChangedFile, in changes: BranchChanges) async throws -> String { "" }
        func watchedFolders() async -> [String] { [] }
    }

    func testACleanCheckoutIsOneQuietState() {
        let clean = BranchChanges(scope: .allChanges, root: "/r", branch: "main", base: "origin/main", behind: 12)
        XCTAssertTrue(ChangesInspectorView.isQuiet(clean))
        XCTAssertEqual(ChangesInspectorView.quietText(clean), "This branch adds nothing to origin/main, which has 12 newer commits.")
        var detached = clean
        detached.branch = nil
        detached.behind = 1
        XCTAssertEqual(ChangesInspectorView.quietText(detached), "This checkout adds nothing to origin/main, which has 1 newer commit.")
        detached.behind = 0
        XCTAssertEqual(ChangesInspectorView.quietText(detached), "This checkout matches origin/main.")
        var committed = clean
        committed.commits = GitOutputParser.log("a\u{1f}a\u{1f}n\u{1f}e\u{1f}2026-01-01T00:00:00Z\u{1f}Subject\u{1e}")
        XCTAssertFalse(ChangesInspectorView.isQuiet(committed), "commits with no net change still show")
        committed.scope = .uncommitted
        XCTAssertTrue(ChangesInspectorView.isQuiet(committed))
        var flooded = clean
        flooded.omittedNewFiles = 500
        XCTAssertFalse(ChangesInspectorView.isQuiet(flooded))
    }

    func testSummaryHeadlineLeavesOutZeroCommitsAndShortensWhenNarrow() {
        let changes = BranchChanges(scope: .allChanges, root: "/r", files: [ChangedFile(path: "a", status: .modified, insertions: 3, deletions: 1)])
        let view = ChangeSummaryView(changes: changes)
        XCTAssertEqual(view.headline(full: true), "1 file changed \u{00B7} +3 \u{2212}1")
        XCTAssertEqual(view.headline(full: false), "1 file")
    }

    func testCommitsShowWheneverNoFileIsChosen() {
        func commits(_ subject: String) -> [RepoCommit] {
            GitOutputParser.log("a\u{1f}a\u{1f}n\u{1f}e\u{1f}2026-01-01T00:00:00Z\u{1f}\(subject)\u{1e}")
        }
        var changes = BranchChanges(scope: .allChanges, root: "/r", commits: commits("Mine"), recentCommits: commits("Latest"))
        XCTAssertEqual(ChangeSummaryView(changes: changes).commits.map(\.subject), ["Mine"], "the branch's own come first")
        changes.scope = .uncommitted
        XCTAssertEqual(ChangeSummaryView(changes: changes).commits.map(\.subject), ["Latest"])
        changes.scope = .allChanges
        changes.commits = []
        XCTAssertEqual(ChangeSummaryView(changes: changes).commits.map(\.subject), ["Latest"])
        XCTAssertEqual(ChangeSummaryView(changes: changes).headline(full: true), "Recent commits")
    }

    func testAnUnreachableMacIsItsOwnStateAndTryAgainReadsAgain() async throws {
        let model = ChangesInspectorModel(source: Stub(result: .failure(.unreachable(host: "studio-mac", detail: "timed out"))))
        XCTAssertEqual(model.place, .remote("studio-mac"))
        model.start()
        try await waitUntil { model.phase != .loading }
        XCTAssertEqual(model.phase, .unreachable(host: "studio-mac", detail: "timed out"))
        model.use(Stub(result: .success(BranchChanges(scope: .allChanges, root: "/r"))))
        model.retry()
        try await waitUntil { if case .ready = model.phase { true } else { false } }
        model.stop()
    }

    func testARemoteCheckoutNeverReadsThisMac() {
        let source = ChangesCheckout.remote(RemoteCheckout(alias: "studio-mac", folder: "/Users/example/repo")).source()
        XCTAssertTrue(source is RemoteChangesSource)
        XCTAssertEqual(source.place, .remote("studio-mac"))
        XCTAssertEqual(ChangesCheckout.thisMac(folder: "/r").source().place, .thisMac)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }
}

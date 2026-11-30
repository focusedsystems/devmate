import DevMateCore
import DevMateGit
@testable import DevMateUI
import XCTest

@MainActor
final class WorktreesModelTests: XCTestCase {
    private var root: URL!
    private var clone: URL!
    private var repo: DevRepo!

    override func setUp() async throws {
        let temporary = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        root = URL(fileURLWithPath: String(cString: temporary)).appendingPathComponent("devmate-worktrees-\(UUID().uuidString)")
        clone = root.appendingPathComponent("widget")
        try FileManager.default.createDirectory(at: clone, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try git("config", "user.email", "person@example.com")
        try git("config", "user.name", "Example Person")
        try git("commit", "-q", "--allow-empty", "-m", "First")
        try git("update-ref", "refs/remotes/origin/main", "HEAD")
        try git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
        repo = DevRepo(id: "example/widget", name: "widget", path: clone.path, remote: "example/widget", provider: .github)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func git(_ arguments: String...) throws {
        let result = ProcessRunner.run("/usr/bin/git", ["-C", clone.path] + arguments, timeout: 30)
        guard let result, result.status == 0 else {
            throw RepoError.gitFailed(command: arguments.joined(separator: " "), message: result?.error ?? "did not run")
        }
    }

    private func model(_ inUse: FoldersInUse = .known([])) -> WorktreesModel {
        let model = WorktreesModel { _, _ in .known([]) }
        model.inUse = { inUse }
        model.references = { .known([]) }
        model.attach(repo, clone: GitWorkingCopy(path: clone.path))
        return model
    }

    func testAddListsTheWorktreeAndItsBranch() async {
        let model = model()
        let path = root.appendingPathComponent("topic").path
        let problem = await model.add(at: path, branch: "topic", startPoint: "origin/HEAD")
        XCTAssertNil(problem)
        XCTAssertEqual(model.worktrees.map(\.path), [path])
        XCTAssertEqual(model.branches, ["topic"])
        XCTAssertEqual(model.selection, path)

        let again = await model.add(at: path, branch: "topic", startPoint: "origin/HEAD")
        XCTAssertNotNil(again)
        XCTAssertFalse(model.isBusy)
    }

    func testChoosingAFinishedWorktreeAsksThenRemovesIt() async {
        let model = model()
        let path = root.appendingPathComponent("topic").path
        _ = await model.add(at: path, branch: "topic", startPoint: "origin/HEAD")

        await model.checkAll()
        XCTAssertEqual(model.checks[path]?.outcome, .keep, "Clean Up must leave a new worktree")
        XCTAssertTrue(model.removable.isEmpty)

        await model.requestRemoval(of: path)
        XCTAssertEqual(model.pendingRemoval.map(\.path), [path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "Nothing goes before it is confirmed")
        await model.remove(model.pendingRemoval, chosen: true)
        XCTAssertTrue(model.worktrees.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAWorktreeThatCannotBeCheckedShowsWhyAndStays() async {
        let model = model(.unavailable("no answer"))
        let path = root.appendingPathComponent("topic").path
        _ = await model.add(at: path, branch: "topic", startPoint: "origin/HEAD")
        await model.requestRemoval(of: path)
        XCTAssertTrue(model.pendingRemoval.isEmpty)
        XCTAssertEqual(model.reviewing?.path, path)
        XCTAssertEqual(model.reviewing?.outcome, .review)
    }

    func testAFailedListingIsNotShownAsNone() async {
        let model = model()
        model.attach(repo, clone: GitWorkingCopy(path: root.path))
        await model.refresh()
        XCTAssertNotNil(model.listProblem)
    }
}

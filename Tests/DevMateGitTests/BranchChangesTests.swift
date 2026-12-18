import DevMateCore
@testable import DevMateGit
import Foundation
import XCTest

final class BranchChangesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("devmate-changes-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try shell("git", "init", "-q", "-b", "main")
        try shell("git", "config", "user.email", "person@example.com")
        try shell("git", "config", "user.name", "Example Person")
        try write("keep.txt", "one\ntwo\n")
        try write("old.txt", "alpha\nbeta\ngamma\ndelta\n")
        try write("gone.txt", "bye\n")
        try shell("git", "add", ".")
        try shell("git", "commit", "-q", "-m", "Start")
        try shell("git", "checkout", "-q", "-b", "feature")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func write(_ name: String, _ text: String) throws {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @discardableResult
    private func shell(_ arguments: String...) throws -> String {
        let result = ProcessRunner.run("/usr/bin/env", arguments, directory: folder, timeout: 30)
        guard let result, result.status == 0 else {
            throw RepoError.gitFailed(command: arguments.joined(separator: " "), message: result?.error ?? "did not run")
        }
        return result.output
    }

    func testParsesNameStatusAndNumstatWithRenames() {
        let names = "M\0a.txt\0R090\0old name.txt\0new name.txt\0D\0gone.txt\0A\0src/new.swift\0"
        let files = ChangeParser.nameStatus(names)
        XCTAssertEqual(files.map(\.status), [.modified, .renamed, .deleted, .added])
        XCTAssertEqual(files[1].oldPath, "old name.txt")
        XCTAssertEqual(files[1].path, "new name.txt")
        let numbers = "3\t1\ta.txt\0" + "2\t0\t\0old name.txt\0new name.txt\0" + "-\t-\tlogo.png\0"
        let counts = ChangeParser.numstat(numbers)
        XCTAssertEqual(counts["a.txt"]?.insertions, 3)
        XCTAssertEqual(counts["new name.txt"]?.insertions, 2)
        XCTAssertNil(counts["logo.png"]?.insertions)
    }

    func testAllChangesIncludeCommittedUncommittedAndNewFiles() async throws {
        try write("keep.txt", "one\ntwo\nthree\n")
        try shell("git", "commit", "-q", "-am", "Add a line")
        try write("old.txt", "alpha\nbeta\ngamma\ndelta\nepsilon\n")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("gone.txt"))
        try write("Sources/Feature/New.swift", "let a = 1\nlet b = 2\n")

        let copy = GitWorkingCopy(path: folder.path)
        let all = try await copy.branchChanges(scope: .allChanges, base: "main")
        XCTAssertEqual(all.branch, "feature")
        XCTAssertEqual(all.base, "main")
        XCTAssertEqual(all.ahead, 1)
        XCTAssertEqual(all.behind, 0)
        XCTAssertEqual(all.commits.map(\.subject), ["Add a line"])
        let byPath = Dictionary(uniqueKeysWithValues: all.files.map { ($0.path, $0) })
        XCTAssertEqual(byPath["keep.txt"]?.status, .modified)
        XCTAssertEqual(byPath["keep.txt"]?.insertions, 1)
        XCTAssertEqual(byPath["old.txt"]?.insertions, 1)
        XCTAssertEqual(byPath["gone.txt"]?.status, .deleted)
        XCTAssertEqual(byPath["Sources/Feature/New.swift"]?.status, .untracked)
        XCTAssertEqual(byPath["Sources/Feature/New.swift"]?.insertions, 2)

        let uncommitted = try await copy.branchChanges(scope: .uncommitted, base: "main")
        XCTAssertNil(uncommitted.files.first { $0.path == "keep.txt" })
        XCTAssertEqual(uncommitted.files.count, 3)
    }

    func testANestedWorkTreeIsNeverListedAsAFile() async throws {
        try write("plain.txt", "one\n")
        let nested = folder.appendingPathComponent("tools/vendored")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        _ = ProcessRunner.run("/usr/bin/env", ["git", "init", "-q"], directory: nested, timeout: 30)
        try write("tools/vendored/inside.txt", "inside\n")
        try shell("git", "worktree", "add", "-q", ".worktrees/side", "-b", "side")

        let changes = try await GitWorkingCopy(path: folder.path).branchChanges(scope: .uncommitted, base: "main")
        XCTAssertEqual(changes.files.map(\.path), ["plain.txt"], "nested work trees are skipped, not shown as binary files")
        XCTAssertEqual(changes.omittedNewFiles, 0)
    }

    func testDiffOfOneFile() async throws {
        try write("keep.txt", "one\ntwo\nthree\n")
        let copy = GitWorkingCopy(path: folder.path)
        let changes = try await copy.branchChanges(scope: .allChanges, base: "main")
        let file = try XCTUnwrap(changes.files.first)
        let patch = DiffParser.parse(try await copy.diff(of: file, in: changes))
        XCTAssertEqual(patch.files.first?.insertions, 1)
    }

    func testRunsFromASubfolderAndReadsAWorktree() async throws {
        try write("Sources/Feature/New.swift", "let a = 1\n")
        let sub = GitWorkingCopy(path: folder.appendingPathComponent("Sources").path)
        let changes = try await sub.branchChanges(scope: .allChanges, base: "main")
        XCTAssertEqual(changes.files.map(\.path), ["Sources/Feature/New.swift"])
        let patch = try await sub.diff(of: changes.files[0], in: changes)
        XCTAssertTrue(patch.contains("+let a = 1"))

        try shell("git", "worktree", "add", "-q", ".worktrees/topic", "-b", "topic")
        let tree = GitWorkingCopy(path: folder.appendingPathComponent(".worktrees/topic").path)
        let reflog = await tree.reflogPath()
        XCTAssertTrue(reflog?.hasSuffix("/worktrees/topic/logs/HEAD") ?? false, "got \(reflog ?? "nil")")
    }

    func testNotARepositoryThrows() async {
        let loose = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-loose-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: loose, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: loose) }
        do { _ = try await GitWorkingCopy(path: loose.path).branchChanges(scope: .allChanges); XCTFail("read a non-repository") } catch {}
    }

    func testTreeGroupsFoldersAndJoinsSingleFolderChains() {
        let files = [
            ChangedFile(path: "README.md", status: .modified, insertions: 1, deletions: 1),
            ChangedFile(path: "Sources/Feature/A.swift", status: .added, insertions: 10, deletions: 0),
            ChangedFile(path: "Sources/Feature/B.swift", status: .modified, insertions: 2, deletions: 3),
            ChangedFile(path: "docs/guide/one.md", status: .added, insertions: 4, deletions: 0),
        ]
        let tree = ChangeTree.build(files)
        XCTAssertEqual(tree.map(\.name), ["docs/guide/one.md", "Sources/Feature", "README.md"])
        XCTAssertNil(tree[0].children, "a folder with one child has no row of its own")
        XCTAssertEqual(tree[1].insertions, 12)
        XCTAssertEqual(tree[1].fileCount, 2)
        XCTAssertEqual(ChangeTree.fileOrder(tree), ["docs/guide/one.md", "Sources/Feature/A.swift", "Sources/Feature/B.swift", "README.md"])
    }
}

extension BranchChangesTests {
    func testNamesTheRepositoryAndLinkedWorktree() async throws {
        try shell("git", "worktree", "add", "-q", ".worktrees/topic", "-b", "topic")
        let main = try await GitWorkingCopy(path: folder.path).branchChanges(scope: .allChanges, base: "main")
        XCTAssertEqual(main.repoName, folder.lastPathComponent)
        XCTAssertNil(main.worktreeName)
        let linked = try await GitWorkingCopy(path: folder.appendingPathComponent(".worktrees/topic").path)
            .branchChanges(scope: .allChanges, base: "main")
        XCTAssertEqual(linked.repoName, folder.lastPathComponent)
        XCTAssertEqual(linked.worktreeName, "topic")
        XCTAssertEqual(linked.branch, "topic")
    }
}

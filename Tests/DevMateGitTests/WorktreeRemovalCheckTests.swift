import DevMateCore
@testable import DevMateGit
import Foundation
import XCTest

final class WorktreeRemovalCheckTests: XCTestCase {
    private var base: URL!
    private var repo: URL!
    private var clone: GitWorkingCopy!
    private let later = WorktreeRemovalCheck.Options(now: Date().addingTimeInterval(30 * 86_400))

    override func setUpWithError() throws {
        base = URL(fileURLWithPath: WorktreeRemovalCheck.realPath(FileManager.default.temporaryDirectory.path))
            .appendingPathComponent("devmate-worktree-\(UUID().uuidString)")
        repo = base.appendingPathComponent("clone")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try git(base, "init", "-q", "--bare", "-b", "main", "remote.git")
        try git(base, "clone", "-q", "remote.git", "clone")
        try git(repo, "switch", "-q", "-C", "main")
        try git(repo, "config", "user.email", "person@example.com")
        try git(repo, "config", "user.name", "Example Person")
        try write(repo, ".gitignore", ".env\n.build/\nPackage.resolved\n")
        try write(repo, "a.txt", "one\n")
        try git(repo, "add", ".")
        try git(repo, "commit", "-q", "-m", "First")
        try git(repo, "push", "-q", "-u", "origin", "main")
        try git(repo, "remote", "set-head", "origin", "main")
        clone = GitWorkingCopy(path: repo.path)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func write(_ folder: URL, _ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    @discardableResult
    private func git(_ folder: URL, _ arguments: String...) throws -> String {
        let result = ProcessRunner.run("/usr/bin/git", ["-C", folder.path] + arguments,
                                       environment: ["GIT_CEILING_DIRECTORIES": base.deletingLastPathComponent().path], timeout: 30)
        guard let result, result.status == 0 else {
            throw RepoError.gitFailed(command: arguments.joined(separator: " "), message: result?.error ?? "did not run")
        }
        return result.output.trimmed
    }

    private func addWorktree(_ name: String, commit: Bool = false) throws -> URL {
        let folder = base.appendingPathComponent(name)
        try git(repo, "worktree", "add", "-q", "--no-track", "-b", name, folder.path, "origin/main")
        if commit {
            try write(folder, "a.txt", "\(name)\n")
            try git(folder, "commit", "-q", "-am", name)
        }
        return folder
    }

    private func check(_ folder: URL, merged: MergedHeads = .known([]), inUse: FoldersInUse = .known([]),
                       references: FolderReferences = .known([]),
                       options: WorktreeRemovalCheck.Options? = nil) async throws -> WorktreeRemovalCheck {
        let all = try await WorktreeRemovalCheck.inspectAll(clone: clone, merged: merged, inUse: inUse,
                                                              references: references, options: options ?? later)
        return try XCTUnwrap(all.first { $0.path == folder.path })
    }

    private func reasons(_ check: WorktreeRemovalCheck) -> [WorktreeRemovalCheck.Reason] { check.keep.map(\.reason) }

    func testNeverPushedCommitIsKept() async throws {
        let result = try await check(addWorktree("never-pushed", commit: true))
        XCTAssertEqual(reasons(result), [.notMerged])
        XCTAssertFalse(result.isRemovable)
    }

    func testNewWorktreeIsKeptDuringTheQuietPeriod() async throws {
        let result = try await check(addWorktree("just-started"), options: .init())
        XCTAssertEqual(reasons(result), [.recentlyUsed])
    }

    func testFailedLookupIsUnknownNotMerged() async throws {
        let folder = try addWorktree("open-pr", commit: true)
        try git(folder, "push", "-q", "origin", "open-pr")
        try git(repo, "remote", "set-url", "origin", base.appendingPathComponent("gone.git").path)
        let result = try await check(folder, merged: .unavailable("signed out"))
        XCTAssertEqual(reasons(result), [.unknown])
        XCTAssertFalse(result.isRemovable)
    }

    func testUnknownDefaultBranchIsKept() async throws {
        let folder = try addWorktree("work")
        try git(repo, "remote", "set-head", "origin", "--delete")
        let result = try await check(folder)
        XCTAssertEqual(reasons(result), [.unknown])
    }

    func testSquashMergedHeadIsRemovableAndOnlyAtThatCommit() async throws {
        let folder = try addWorktree("squashed", commit: true)
        let head = try git(folder, "rev-parse", "HEAD")
        let result = try await check(folder, merged: .known([head]))
        XCTAssertEqual(result.proof, .mergedPullRequest)
        XCTAssertTrue(result.isRemovable, "\(result.keep)")

        try write(folder, "a.txt", "after the merge\n")
        try git(folder, "commit", "-q", "-am", "More")
        let after = try await check(folder, merged: .known([head]))
        XCTAssertEqual(reasons(after), [.notMerged])
    }

    func testFilesGitDoesNotHoldKeepIt() async throws {
        let folder = try addWorktree("files")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".build"), withIntermediateDirectories: true)
        try write(folder, ".build/out", "x")
        try write(folder, "Package.resolved", "{}")
        let built = try await check(folder)
        XCTAssertTrue(built.isRemovable, "\(built.keep)")

        try write(folder, ".env", "x")
        let ignored = try await check(folder)
        XCTAssertEqual(reasons(ignored), [.ignoredFiles])
        try FileManager.default.removeItem(at: folder.appendingPathComponent(".env"))

        try write(folder, "new.txt", "x")
        let untracked = try await check(folder)
        XCTAssertEqual(reasons(untracked), [.uncommitted])
    }

    func testHiddenChangesKeepIt() async throws {
        for flag in ["--assume-unchanged", "--skip-worktree"] {
            let folder = try addWorktree("hidden" + flag)
            try git(folder, "update-index", flag, "a.txt")
            try write(folder, "a.txt", "hidden\n")
            let result = try await check(folder)
            XCTAssertEqual(reasons(result), [.hiddenChanges])
        }
    }

    func testLockedAndUnfinishedOperationsKeepIt() async throws {
        let folder = try addWorktree("locked")
        try git(repo, "worktree", "lock", folder.path)
        let gitFolder = URL(fileURLWithPath: try git(folder, "rev-parse", "--absolute-git-dir"))
        try write(gitFolder, "BISECT_LOG", "")
        let result = try await check(folder)
        XCTAssertEqual(reasons(result), [.locked, .operationInProgress])
    }

    func testUseAnywhereInsideKeepsItAndAFailedCheckDoesToo() async throws {
        let folder = try addWorktree("used")
        let inside = try await check(folder, inUse: .known([folder.path + "/Sources"]))
        XCTAssertEqual(reasons(inside), [.inUse])
        let sibling = try await check(folder, inUse: .known([folder.path + "-other"]))
        XCTAssertTrue(sibling.isRemovable, "\(sibling.keep)")
        let failed = try await check(folder, inUse: .unavailable("no answer"))
        XCTAssertEqual(reasons(failed), [.unknown])
    }

    func testDetachedCommitLeftBehindKeepsIt() async throws {
        let folder = base.appendingPathComponent("detached")
        try git(repo, "worktree", "add", "-q", "--detach", folder.path, "origin/main")
        try write(folder, "a.txt", "left behind\n")
        try git(folder, "commit", "-q", "-am", "Left behind")
        try git(folder, "checkout", "-q", "--detach", "origin/main")
        let result = try await check(folder)
        XCTAssertEqual(reasons(result), [.detachedOnDefault, .commitsOnlyHere])
    }

    func testMainWorktreeIsNotListed() async throws {
        let folder = try addWorktree("linked")
        let fromLinked = try await WorktreeRemovalCheck.inspectAll(clone: GitWorkingCopy(path: folder.path), merged: .known([]),
                                                                  inUse: .known([]), references: .known([]), options: later)
        XCTAssertEqual(fromLinked.map(\.path), [folder.path])
    }

    func testListingFailureThrows() async throws {
        do {
            _ = try await WorktreeRemovalCheck.inspectAll(clone: GitWorkingCopy(path: base.path), merged: .known([]), inUse: .known([]))
            XCTFail("A failed listing looked empty")
        } catch {}
    }

    func testRemoveKeepsTheBranchAndChecksAgain() async throws {
        let folder = try addWorktree("done", commit: true)
        let head = try git(folder, "rev-parse", "HEAD")
        let reviewed = try await check(folder, merged: .known([head]))

        for busy in [FoldersInUse.known([folder.path]), .unavailable("no answer")] {
            do {
                try await WorktreeRemovalCheck.remove(reviewed, clone: clone, merged: .known([head]), references: .known([]),
                                                      options: later) { busy }
                XCTFail("Removed while in use")
            } catch {}
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        }

        try await WorktreeRemovalCheck.remove(reviewed, clone: clone, merged: .known([head]), references: .known([]),
                                                      options: later) { .known([]) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(try git(repo, "rev-parse", "refs/heads/done"), head)
    }

    func testRemoveStopsWhenTheCommitMoved() async throws {
        let folder = try addWorktree("moved")
        let reviewed = try await check(folder)
        try write(folder, "a.txt", "new work\n")
        try git(folder, "commit", "-q", "-am", "New work")
        let head = try git(folder, "rev-parse", "HEAD")
        do {
            try await WorktreeRemovalCheck.remove(reviewed, clone: clone, merged: .known([head]), references: .known([]),
                                                      options: later) { .known([]) }
            XCTFail("Removed a worktree that moved")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDoubtGoesToReviewAndUseIsKept() async throws {
        let done = try addWorktree("finished")
        let finished = try await check(done)
        XCTAssertEqual(finished.outcome, .remove)
        let failed = try await check(done, inUse: .unavailable("no answer"))
        XCTAssertEqual(failed.outcome, .review)
        let used = try await check(done, inUse: .known([done.path]))
        XCTAssertEqual(used.outcome, .keep)
        let recent = try await check(done, options: .init())
        XCTAssertEqual(recent.outcome, .keep)

        let unmerged = try await check(addWorktree("unmerged", commit: true))
        XCTAssertEqual(unmerged.outcome, .review)
        let unknown = try await check(addWorktree("unknown", commit: true), merged: .unavailable("signed out"))
        XCTAssertEqual(unknown.outcome, .review)
        try write(done, ".env", "x")
        let ignored = try await check(done)
        XCTAssertEqual(ignored.outcome, .review)
        let both = try await check(done, inUse: .known([done.path]))
        XCTAssertEqual(both.mainFinding?.reason, .inUse)
    }

    func testAddSetsNoUpstreamAndMoveRefusesAWorktreeInUse() async throws {
        let first = base.appendingPathComponent("first").path
        let second = base.appendingPathComponent("second").path
        try await clone.addWorktree(at: first, newBranch: "topic", startPoint: "origin/main")
        XCTAssertEqual(try git(repo, "for-each-ref", "--format=%(upstream)", "refs/heads/topic"), "")

        for busy in [FoldersInUse.known([first + "/Sources"]), .unavailable("no answer")] {
            do {
                try await clone.moveWorktree(from: first, to: second, inUse: busy)
                XCTFail("Moved while in use")
            } catch {}
        }
        try await clone.moveWorktree(from: first, to: second, inUse: .known([]))
        let paths = try await clone.listWorktrees().map(\.path)
        XCTAssertEqual(paths, [repo.path, second])

        for (branch, start) in [("-x", "main"), ("a..b", "main"), ("fine", "--detach")] {
            do {
                try await clone.addWorktree(at: first, newBranch: branch, startPoint: start)
                XCTFail("Accepted \(branch) from \(start)")
            } catch {}
        }
    }

    func testAFolderAJobNamesIsKeptHoweverThePathIsWritten() async throws {
        let folder = try addWorktree("runner")
        let key = folder.path.split(separator: "/").suffix(2).joined(separator: "/")
        for text in [folder.path, "exec \"$HOME/\(key)/run.sh\"", "r=$REPO/\(key); git -C \"$r\" fetch", "\(key)-old \(key)"] {
            let result = try await check(folder, references: .known([text]))
            XCTAssertEqual(reasons(result), [.referenced], text)
            XCTAssertEqual(result.outcome, .keep)
        }
        let other = try await check(folder, references: .known([folder.path + "-old/run.sh"]))
        XCTAssertEqual(other.outcome, .remove)
        let failed = try await check(folder, references: .unavailable("no access"))
        XCTAssertEqual(failed.outcome, .review)

        let reviewed = try await check(folder)
        do {
            try await WorktreeRemovalCheck.remove(reviewed, clone: clone, merged: .known([]), references: .known([folder.path]),
                                                  options: later) { .known([]) }
            XCTFail("Removed a folder a job names")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testADetachedCheckoutOfTheDefaultBranchIsForReview() async throws {
        let folder = base.appendingPathComponent("runtime")
        try git(repo, "worktree", "add", "-q", "--detach", folder.path, "origin/main")
        let result = try await check(folder)
        XCTAssertEqual(reasons(result), [.detachedOnDefault])
        XCTAssertEqual(result.outcome, .review)
    }

    func testReferencesComeFromJobsTheirScriptsAndLinks() throws {
        let jobs = base.appendingPathComponent("jobs"), links = base.appendingPathComponent("links")
        for folder in [jobs, links] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try write(base, "start.sh", "cd \"$REPO/.worktrees/from-script\"\n")
        let job: [String: Any] = ["ProgramArguments": ["/bin/sh", base.path + "/start.sh"],
                                  "EnvironmentVariables": ["ROOT": "~/widget/.worktrees/from-job"]]
        try PropertyListSerialization.data(fromPropertyList: job, format: .binary, options: 0)
            .write(to: jobs.appendingPathComponent("job.plist"))
        try FileManager.default.createSymbolicLink(atPath: links.path + "/tool",
                                                   withDestinationPath: "/tmp/widget/.worktrees/from-link/tool")
        guard case .known(let texts) = FolderReferences.read(jobs: [jobs.path, base.path + "/absent"], links: [links.path]) else {
            return XCTFail("Could not read the references")
        }
        for name in ["from-script", "from-job", "from-link"] {
            XCTAssertTrue(FolderReferences.name("/tmp/widget/.worktrees/" + name, in: texts), name)
        }
        XCTAssertFalse(FolderReferences.name("/tmp/widget/.worktrees/other", in: texts))

        try write(jobs, "broken.plist", "not a property list")
        guard case .unavailable = FolderReferences.read(jobs: [jobs.path], links: []) else {
            return XCTFail("An unreadable job was skipped")
        }
    }

    func testABranchDeletedUnderAWorktreeIsForReview() async throws {
        let folder = try addWorktree("orphan")
        // git refuses `branch -D` for a checked-out branch, but an older
        // cleanup deleted the ref directly.
        try git(repo, "update-ref", "-d", "refs/heads/orphan")
        let result = try await check(folder, merged: .known([]))
        XCTAssertEqual(reasons(result), [.branchMissing])
        XCTAssertEqual(result.outcome, .review)
        XCTAssertNil(result.head)
        XCTAssertFalse(result.keep.contains { $0.detail.contains("0000") }, "\(result.keep)")
    }

    func testCommonBuildCachesDoNotKeepIt() async throws {
        let folder = try addWorktree("caches")
        try write(repo, ".git/info/exclude", ".ruff_cache/\n.next/\ndist/\ntsconfig.tsbuildinfo\n.hugo_build.lock\n.envrc\n")
        for name in [".ruff_cache", ".next", "dist"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
            try write(folder, name + "/out", "x")
        }
        try write(folder, "tsconfig.tsbuildinfo", "{}")
        try write(folder, ".hugo_build.lock", "")
        let built = try await check(folder)
        XCTAssertTrue(built.isRemovable, "\(built.keep)")

        try write(folder, ".envrc", "x")
        let other = try await check(folder)
        XCTAssertEqual(reasons(other), [.ignoredFiles])
    }

    func testAJobsLogIsNotReadAsOneOfItsScripts() throws {
        let jobs = base.appendingPathComponent("log-jobs")
        try FileManager.default.createDirectory(at: jobs, withIntermediateDirectories: true)
        try write(base, "run.sh", "echo run\n")
        try write(base, "job.log", "cleaned /tmp/widget/.worktrees/mentioned\n")
        let job: [String: Any] = ["ProgramArguments": ["/bin/sh", base.path + "/run.sh"],
                                  "StandardOutPath": base.path + "/job.log"]
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
            .write(to: jobs.appendingPathComponent("job.plist"))
        guard case .known(let texts) = FolderReferences.read(jobs: [jobs.path], links: []) else {
            return XCTFail("Could not read the references")
        }
        XCTAssertFalse(FolderReferences.name("/tmp/widget/.worktrees/mentioned", in: texts))
    }

    func testANameMustStartAtAnEdge() {
        let texts = ["exec \"$HOME/Developer/Setup/.worktrees/nightly-runner/run\""]
        XCTAssertTrue(FolderReferences.name("/x/Setup/.worktrees/nightly-runner", in: texts))
        XCTAssertFalse(FolderReferences.name("/x/Setup/.claude/worktrees/nightly-runner", in: texts))
        XCTAssertFalse(FolderReferences.name("/x/Setup/.worktrees/runner", in: texts))
        XCTAssertTrue(FolderReferences.name("/x/a/worktrees/b", in: ["worktrees/b x worktrees/b"]))
    }

    func testOnlyThisClonesWorktreeFoldersCanBeOpened() async throws {
        let folder = try addWorktree("real")
        let opened = await clone.verifiedWorktreeFolder(folder.path)
        XCTAssertEqual(opened?.path, folder.path)
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let resolved = await clone.verifiedWorktreeFolder(link.path)
        XCTAssertEqual(resolved?.path, folder.path)

        let script = base.appendingPathComponent("run.command")
        try write(base, "run.command", "true\n")
        let scriptLink = base.appendingPathComponent("script-link")
        try FileManager.default.createSymbolicLink(at: scriptLink, withDestinationURL: script)
        let app = try addWorktree("Example.app")
        let other = base.appendingPathComponent("other")
        try git(base, "clone", "-q", "remote.git", "other")
        let inside = folder.appendingPathComponent("inside")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        for path in [script, scriptLink, app, other, inside, base.appendingPathComponent("absent")] {
            let refused = await clone.verifiedWorktreeFolder(path.path)
            XCTAssertNil(refused, path.lastPathComponent)
        }
        try git(repo, "worktree", "lock", folder.path)
        try FileManager.default.removeItem(at: folder)
        try write(base, "real", "true\n")
        let replaced = await clone.verifiedWorktreeFolder(folder.path)
        XCTAssertNil(replaced)
    }

    func testProcessListMustIncludeThisProcess() async throws {
        XCTAssertEqual(FoldersInUse.parse("p42\nfcwd\nn/tmp/a\nnlocalhost:80\n", requiring: 42), .known(["/tmp/a"]))
        XCTAssertEqual(FoldersInUse.parse("p42\nn/tmp/a\n", requiring: 7), .unavailable("lsof gave an incomplete answer"))
        guard case .known(let paths) = await FoldersInUse.fromProcesses() else { return XCTFail("lsof did not answer") }
        XCTAssertFalse(paths.isEmpty)
    }
}

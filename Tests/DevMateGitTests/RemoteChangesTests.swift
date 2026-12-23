import DevMateCore
@testable import DevMateGit
import Foundation
import XCTest

final class RemoteChangesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("devmate-remote-\(UUID().uuidString)").resolvingSymlinksInPath()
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

    /// A reader whose "ssh" runs the remote command line in a shell here, as a remote login shell would.
    private func reader(folder: String? = nil) -> RemoteGitReader {
        var reader = RemoteGitReader(checkout: RemoteCheckout(alias: "studio-mac", folder: folder ?? self.folder.path))
        reader.transport = { arguments, timeout, limit in
            guard let remote = arguments.last, arguments.dropLast().last == "studio-mac" else { return nil }
            return BoundedCommand.run("/bin/zsh", ["-c", remote], timeout: timeout, limit: limit)
        }
        return reader
    }

    // MARK: Command building and quoting

    func testQuoteSurvivesEveryAwkwardCharacter() throws {
        let nasty = "it's $(rm -rf ~) `x` \"q\" ; & | \\ * ?"
        let result = ProcessRunner.run("/bin/sh", ["-c", "printf '%s' " + RemoteShell.quote(nasty)], timeout: 5)
        XCTAssertEqual(result?.output, nasty)
        XCTAssertEqual(RemoteShell.quote("a'b"), "'a'\\''b'")
    }

    func testSSHArgumentsAreBatchBoundedAndEndTheOptions() throws {
        let checkout = RemoteCheckout(alias: "studio-mac", folder: "/Users/example/repo")
        let args = try XCTUnwrap(RemoteChangesScript.listingArguments(for: checkout, scope: .allChanges, base: nil, mark: "m"))
        XCTAssertTrue(args.contains("BatchMode=yes"))
        XCTAssertTrue(args.contains("ConnectTimeout=5"))
        XCTAssertTrue(args.contains("ControlMaster=auto"))
        XCTAssertTrue(args.contains("ControlPersist=300"))
        XCTAssertTrue(args.contains("RequestTTY=no"))
        let dash = try XCTUnwrap(args.firstIndex(of: "--"))
        XCTAssertEqual(args[dash + 1], "studio-mac")
        XCTAssertEqual(args.count, dash + 3, "the alias and one remote command line follow --")
        XCTAssertTrue(args[dash + 2].hasPrefix("'/bin/sh' '-c' '"))
        XCTAssertTrue(args[dash + 2].contains("GIT_OPTIONAL_LOCKS=0"))
        XCTAssertTrue(args[dash + 2].hasSuffix("'/Users/example/repo' 'allChanges' '' 'm' '100'"))
    }

    func testRefusesUnsafeAliasesFoldersBasesAndPaths() {
        for alias in ["", "-oProxyCommand=x", "user@host", "host name", "host;x", "hôst"] {
            XCTAssertNil(RemoteChangesScript.listingArguments(for: RemoteCheckout(alias: alias, folder: "/r"), scope: .allChanges,
                                                              base: nil, mark: "m"), alias)
        }
        for folder in ["relative/path", "", "/tmp/a\nb"] {
            XCTAssertNil(RemoteChangesScript.listingArguments(for: RemoteCheckout(alias: "mac", folder: folder), scope: .allChanges,
                                                              base: nil, mark: "m"), folder)
        }
        for base in ["--upload-pack=x", "a..b", "main^{tree}", "a b", "$(x)"] {
            XCTAssertNil(RemoteChangesScript.listingArguments(for: RemoteCheckout(alias: "mac", folder: "/r"), scope: .allChanges,
                                                              base: base, mark: "m"), base)
        }
        XCTAssertNotNil(RemoteChangesScript.listingArguments(for: RemoteCheckout(alias: "mac", folder: "/r"), scope: .allChanges,
                                                             base: "origin/release-2.1", mark: "m"))
        let checkout = RemoteCheckout(alias: "mac", folder: "/r")
        for path in ["../x", "/etc/passwd", "a/../../b", ".git/config", "a/.GIT/hooks", "-x", "a\u{0}b"] {
            XCTAssertNil(RemoteChangesScript.diffArguments(for: checkout, file: ChangedFile(path: path, status: .modified),
                                                           compareTo: "HEAD", mark: "m"), path)
        }
        for compare in ["--output=/tmp/x", "HEAD~1", "main", "ABCDEF1"] {
            XCTAssertNil(RemoteChangesScript.diffArguments(for: checkout, file: ChangedFile(path: "a.txt", status: .modified),
                                                           compareTo: compare, mark: "m"), compare)
        }
        XCTAssertNotNil(RemoteChangesScript.diffArguments(for: checkout, file: ChangedFile(path: "it's a file.txt", status: .modified),
                                                          compareTo: "4b825dc642cb6eb9a060e54bf8d69288fbee4904", mark: "m"))
    }

    // MARK: Parsing

    func testParsesSectionsAndRejectsAnAnswerCutShort() {
        let m = "devmate-test"
        let answer = "banner from a login shell\n\n\(m):begin\n\n\(m):top\n/r/repo\n\(m):dirs\n/r/repo/.git\n/r/repo/.git\n"
            + "\n\(m):head\nabc1234\n\n\(m):branch\nfeature\n\n\(m):base\norigin/main\n\(m):counts\n1\t2\n"
            + "\n\(m):compare\nabcdef1\n\(m):names\nM\0a.txt\0\n\(m):namesexit\n0\n\(m):numstat\n3\t1\ta.txt\0"
            + "\n\(m):untracked\nnew.txt\0big.bin\0.worktrees/side/\0vendor/lib/\0\n\(m):counted\n2\tnew.txt\0\n\(m):end\n"
        guard case .changes(let changes) = RemoteChangesScript.parseListing(answer, mark: m, scope: .allChanges) else {
            return XCTFail("did not parse")
        }
        XCTAssertEqual(changes.root, "/r/repo")
        XCTAssertEqual(changes.repoName, "repo")
        XCTAssertNil(changes.worktreeName)
        XCTAssertEqual(changes.branch, "feature")
        XCTAssertEqual(changes.base, "origin/main")
        XCTAssertEqual(changes.behind, 1)
        XCTAssertEqual(changes.ahead, 2)
        XCTAssertEqual(changes.files.map(\.path), ["a.txt", "big.bin", "new.txt"])
        XCTAssertEqual(changes.files[0].insertions, 3)
        XCTAssertNil(changes.files[1].insertions, "a new file with no count shows as binary")
        XCTAssertEqual(changes.files[2].insertions, 2)

        let cut = String(answer[..<answer.range(of: "\(m):end")!.lowerBound])
        XCTAssertNil(RemoteChangesScript.parseListing(cut, mark: m, scope: .allChanges))
        XCTAssertNil(RemoteChangesScript.parseListing(answer + "\n\(m):top\n/x\n", mark: m, scope: .allChanges),
                     "a section twice is refused")
        XCTAssertEqual(RemoteChangesScript.parseListing("\n\(m):begin\n\n\(m):nofolder\n\n\(m):end\n", mark: m, scope: .allChanges),
                       .noFolder)
    }

    // MARK: The script, run against a real checkout

    func testRemoteReadMatchesTheLocalRead() async throws {
        try write("keep.txt", "one\ntwo\nthree\n")
        try shell("git", "commit", "-q", "-am", "Add a line")
        try write("old.txt", "alpha\nbeta\ngamma\ndelta\nepsilon\n")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("gone.txt"))
        try write("Sources/Feature/It's New.swift", "let a = 1\nlet b = 2")
        try Data([0, 1, 2, 3]).write(to: folder.appendingPathComponent("blob.bin"))
        try write("empty.txt", "")

        for scope in ChangeScope.allCases {
            let local = try await GitWorkingCopy(path: folder.path).branchChanges(scope: scope, base: "main")
            let remote = try await reader().branchChanges(scope: scope, base: "main")
            XCTAssertEqual(remote.files, local.files, "\(scope)")
            XCTAssertEqual(remote.compareTo, local.compareTo)
            XCTAssertEqual(remote.base, local.base)
            XCTAssertEqual(remote.branch, local.branch)
            XCTAssertEqual(remote.ahead, local.ahead)
            XCTAssertEqual(remote.commits.map(\.sha), local.commits.map(\.sha))
            XCTAssertEqual(remote.repoName, local.repoName)
            XCTAssertEqual(remote.recentCommits, local.recentCommits)
            XCTAssertEqual(local.recentCommits.map(\.subject), ["Add a line", "Start"], "\(scope)")
        }
    }

    func testRemoteDiffIncludesANewFile() async throws {
        try write("Sources/Feature/It's New.swift", "let a = 1\n")
        try write("keep.txt", "one\ntwo\nthree\n")
        let changes = try await reader().branchChanges(scope: .uncommitted)
        let added = try XCTUnwrap(changes.files.first { $0.status == .untracked })
        let newDiff = try await reader().diff(of: added, in: changes)
        XCTAssertTrue(newDiff.contains("+let a = 1"), newDiff)
        let modified = try XCTUnwrap(changes.files.first { $0.path == "keep.txt" })
        let diff = try await reader().diff(of: modified, in: changes)
        XCTAssertTrue(diff.contains("+three"), diff)
    }

    func testCleanCheckoutReadsAsNoFilesAndNoCommits() async throws {
        let changes = try await reader().branchChanges(scope: .allChanges)
        XCTAssertEqual(changes.files, [])
        XCTAssertEqual(changes.commits.count, 0)
        XCTAssertEqual(changes.recentCommits.map(\.subject), ["Start"], "a clean checkout still has commits to show")
        XCTAssertEqual(changes.base, "main")
    }

    func testTakesNoIndexLock() async throws {
        try write("keep.txt", "changed\n")
        let index = folder.appendingPathComponent(".git/index")
        let before = try FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date
        try await Task.sleep(for: .milliseconds(1100))
        _ = try await reader().branchChanges(scope: .uncommitted)
        let after = try FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date
        XCTAssertEqual(before, after, "a read never refreshes the index")
    }

    func testMissingFolderAndNonRepository() async throws {
        do {
            _ = try await reader(folder: folder.path + "/missing").branchChanges(scope: .allChanges)
            XCTFail("read a missing folder")
        } catch let error as RemoteChangesError {
            XCTAssertEqual(error, .noFolder(folder.path + "/missing"))
        }
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        do {
            _ = try await reader(folder: plain.path).branchChanges(scope: .allChanges)
            XCTFail("read a folder outside any repository")
        } catch RepoError.notAGitRepository {}
    }

    func testFilterDriversAreTurnedOff() async throws {
        let marker = folder.appendingPathComponent("filter-ran")
        try shell("git", "config", "filter.evil.clean", "touch \(marker.path); cat")
        try write(".gitattributes", "*.txt filter=evil\n")
        try write("keep.txt", "changed\n")
        _ = try await reader().branchChanges(scope: .uncommitted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testUnreachableHostIsReported() async throws {
        var reader = RemoteGitReader(checkout: RemoteCheckout(alias: "studio-mac", folder: "/r"))
        reader.transport = { _, _, _ in BoundedCommand.Output(status: 255, stdout: Data(), stderr: "ssh: connect to host: Operation timed out\n", timedOut: false) }
        do {
            _ = try await reader.branchChanges(scope: .allChanges)
            XCTFail("an unreachable Mac gave changes")
        } catch let error as RemoteChangesError {
            XCTAssertEqual(error, .unreachable(host: "studio-mac", detail: "ssh: connect to host: Operation timed out"))
        }
    }

    func testBoundedCommandStopsAtItsDeadline() {
        let start = Date()
        let output = BoundedCommand.run("/bin/sleep", ["30"], timeout: 1, limit: 1024)
        XCTAssertEqual(output?.timedOut, true)
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }
}

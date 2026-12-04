import DevMateCore
import Foundation

/// Head commits of pull requests merged into the default branch. A squash
/// merge leaves the branch's own commits out of the default branch, so this is
/// the only proof such a worktree is finished.
public enum MergedHeads: Sendable, Equatable {
    case known(Set<String>)
    /// The lookup failed or there is no provider. Never read as "none".
    case unavailable(String)
}

/// Folders something is using now. An entry is a reason to keep a worktree. A
/// folder that is missing only means no use was seen. Paths must be real
/// paths, with symlinks resolved.
public enum FoldersInUse: Sendable, Equatable {
    case known(Set<String>)
    case unavailable(String)

    /// The working folders and open files of this user's processes, from
    /// `lsof`. Its exit status is unreliable (1 for a single unreadable
    /// process), so the answer counts only if it lists this process.
    public static func fromProcesses() async -> FoldersInUse {
        let result = await ProcessRunner.runAsync("/usr/sbin/lsof", ["-n", "-P", "-w", "-u", "\(getuid())", "-F", "pn"], timeout: 120)
        guard let result else { return .unavailable("lsof did not finish") }
        return parse(result.output, requiring: getpid())
    }

    /// `root` must be a real path.
    static func uses(_ paths: Set<String>, inside root: String) -> Bool {
        paths.contains { $0 == root || $0.hasPrefix(root + "/") }
    }

    static func parse(_ output: String, requiring pid: Int32) -> FoldersInUse {
        var paths = Set<String>()
        var sawSelf = false
        for line in output.split(separator: "\n") {
            if line == "p\(pid)" { sawSelf = true }
            if line.hasPrefix("n/") { paths.insert(String(line.dropFirst())) }
        }
        return sawSelf ? .known(paths) : .unavailable("lsof gave an incomplete answer")
    }
}

/// Whether one linked worktree can be removed without losing work. It can only
/// when its commit is proved merged and nothing below gives a reason to keep
/// it. A check that could not run is a reason to keep it.
///
/// This cannot see everything that uses a worktree: another Mac, or a program
/// that runs elsewhere and names the folder. The quiet period covers part of
/// that gap. Removal never forces and never deletes a branch.
public struct WorktreeRemovalCheck: Codable, Sendable, Equatable {
    public enum Proof: String, Codable, Sendable {
        /// HEAD is an ancestor of the remote's default branch.
        case inDefaultBranch
        /// HEAD is exactly the head of a merged pull request.
        case mergedPullRequest
    }

    public enum Reason: String, Codable, Sendable {
        case mainWorktree, locked, missing, uncommitted, hiddenChanges, ignoredFiles, submodules
        case operationInProgress, notMerged, commitsOnlyHere, inUse, recentlyUsed
        /// A launchd job, a script it starts or a command link names it.
        case referenced
        /// Detached at a commit in the default branch. It may be a checkout
        /// something runs from, so it is not proof of a finished task.
        case detachedOnDefault
        /// Its branch was deleted while the worktree still had it checked out,
        /// so there is no commit to compare its files with.
        case branchMissing
        /// A check could not run.
        case unknown
    }

    public struct Finding: Codable, Sendable, Equatable {
        public var reason: Reason
        public var detail: String
    }

    public struct Options: Sendable {
        /// How long a worktree must have been left alone.
        public var quietPeriod: TimeInterval
        /// Ignored files or folders, by name, that a build recreates. Any
        /// other ignored file, such as an `.env`, keeps the worktree.
        public var rebuildable: Set<String>
        public var now: Date

        public static let defaultRebuildable: Set<String> = [
            ".build", ".swiftpm", "DerivedData", "node_modules", "__pycache__", ".pytest_cache", ".DS_Store",
            ".ruff_cache", ".mypy_cache", ".next", "dist", "tsconfig.tsbuildinfo", ".hugo_build.lock",
            // Only when ignored. A repository that keeps it has it committed.
            "Package.resolved",
        ]

        public init(quietPeriod: TimeInterval = 3 * 86_400, rebuildable: Set<String> = Options.defaultRebuildable, now: Date = Date()) {
            self.quietPeriod = quietPeriod
            self.rebuildable = rebuildable
            self.now = now
        }
    }

    public var path: String
    public var branch: String?
    public var head: String?
    public var proof: Proof?
    /// Why to keep it. Empty only when removal is safe.
    public var keep: [Finding]

    public var isRemovable: Bool { proof != nil && head != nil && keep.isEmpty }

    /// What to do with the worktree.
    public enum Outcome: String, Codable, Sendable {
        /// Proved finished.
        case remove
        /// Nothing says it is in use or wanted, but it is not proved finished.
        /// A person decides.
        case review
        /// In use, recently used, locked, named by a job or command link, or
        /// the main worktree.
        case keep
    }

    /// Anything short of a proof or a plain reason to keep it is for review,
    /// a failed check included.
    public var outcome: Outcome {
        if isRemovable { return .remove }
        return settledFinding == nil ? .review : .keep
    }

    /// The finding that explains the outcome, for a one-line summary.
    public var mainFinding: Finding? { settledFinding ?? keep.first }

    private var settledFinding: Finding? {
        keep.first { [.mainWorktree, .locked, .inUse, .referenced, .recentlyUsed].contains($0.reason) }
    }

    // MARK: Inspecting

    /// Checks every linked worktree of `clone`. Throws when git cannot list
    /// them, so a failure never looks like a clone with none.
    public static func inspectAll(clone: GitWorkingCopy, merged: MergedHeads, inUse: FoldersInUse,
                                  references: FolderReferences = .current(), options: Options = Options()) async throws -> [WorktreeRemovalCheck] {
        var checks: [WorktreeRemovalCheck] = []
        // git lists the main worktree first.
        for worktree in try await clone.listWorktrees().dropFirst() {
            checks.append(await inspect(worktree, clone: clone, merged: merged, inUse: inUse, references: references,
                                        options: options))
        }
        return checks
    }

    /// Checks the one linked worktree at `path`.
    public static func inspect(path: String, clone: GitWorkingCopy, merged: MergedHeads, inUse: FoldersInUse,
                               references: FolderReferences = .current(), options: Options = Options()) async throws -> WorktreeRemovalCheck {
        guard let worktree = try await clone.listWorktrees().dropFirst().first(where: { $0.path == path }) else {
            throw RepoError.invalidArgument("\(path) is not a linked worktree.")
        }
        return await inspect(worktree, clone: clone, merged: merged, inUse: inUse, references: references, options: options)
    }

    static func inspect(_ worktree: RepoWorktree, clone: GitWorkingCopy, merged: MergedHeads, inUse: FoldersInUse,
                        references: FolderReferences, options: Options) async -> WorktreeRemovalCheck {
        var check = WorktreeRemovalCheck(path: worktree.path, branch: worktree.branch, head: worktree.head, proof: nil, keep: [])
        func keep(_ reason: Reason, _ detail: String) { check.keep.append(Finding(reason: reason, detail: detail)) }

        if worktree.isBare { keep(.mainWorktree, "The main worktree is never removed") }
        if worktree.isLocked { keep(.locked, "Locked") }
        guard !worktree.isPrunable, FileManager.default.fileExists(atPath: worktree.path) else {
            keep(.missing, "Its folder is missing")
            return check
        }
        guard let head = worktree.head else {
            keep(.unknown, "Could not read its commit")
            return check
        }
        // git lists a worktree whose branch was deleted with a HEAD of zeros.
        guard head.contains(where: { $0 != "0" }) else {
            check.head = nil
            keep(.branchMissing, "Its branch \(worktree.branch ?? "") no longer exists, so nothing shows what its files held")
            return check
        }

        let copy = GitWorkingCopy(path: worktree.path)
        let folders = await copy.git(["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-toplevel"])
        let lines = folders.stdout.split(separator: "\n").map(String.init)
        guard folders.succeeded, lines.count == 3, realPath(lines[2]) == realPath(worktree.path) else {
            keep(.unknown, "Could not find its git folder")
            return check
        }
        let gitFolder = URL(fileURLWithPath: lines[0])
        guard realPath(lines[0]) != realPath(lines[1]) else {
            keep(.mainWorktree, "The main worktree is never removed")
            return check
        }

        await checkFiles(copy, options: options, keep: keep)

        let exists = { (name: String) in FileManager.default.fileExists(atPath: gitFolder.appendingPathComponent(name).path) }
        if ["rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG"].contains(where: exists) {
            keep(.operationInProgress, "A merge, rebase or similar is unfinished")
        }
        if exists("modules") { keep(.submodules, "It has submodules, which are not checked") }

        await proveMerged(head, clone: clone, merged: merged, check: &check)
        if worktree.branch == nil, check.proof == .inDefaultBranch {
            keep(.detachedOnDefault, "On no branch, so nothing shows it was for a finished task")
        }
        switch references {
        case .unavailable(let why): keep(.unknown, "Could not check which jobs use it: \(why)")
        case .known(let texts):
            if FolderReferences.name(worktree.path, in: texts) { keep(.referenced, "A scheduled job or command link uses it") }
        }
        if worktree.branch == nil { await checkDetachedHistory(head, gitFolder: gitFolder, copy: copy, keep: keep) }

        let root = realPath(worktree.path)
        switch inUse {
        case .unavailable(let why): keep(.unknown, "Could not check what is using it: \(why)")
        case .known(let paths):
            if FoldersInUse.uses(paths, inside: root) { keep(.inUse, "A process is using it") }
        }

        let watched = [worktree.path, worktree.path + "/.git"] + ["HEAD", "index", "logs/HEAD"].map { gitFolder.appendingPathComponent($0).path }
        let dates = watched.compactMap { (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date }
        if let newest = dates.max() {
            if options.now.timeIntervalSince(newest) < options.quietPeriod { keep(.recentlyUsed, "Used recently") }
        } else {
            keep(.unknown, "Could not tell when it was last used")
        }
        return check
    }

    private static func checkFiles(_ copy: GitWorkingCopy, options: Options, keep: (Reason, String) -> Void) async {
        // `--ignore-submodules=none` comes last, so it wins over the default.
        let status = await copy.git(["status", "--porcelain=v2", "-z", "--untracked-files=normal", "--ignored=matching",
                                     "--ignore-submodules=none"],
                                    extraEnvironment: ["GIT_OPTIONAL_LOCKS": "0"], includeWithheld: true)
        if status.succeeded {
            let changes = GitOutputParser.status(status.stdout).changes
            let changed = changes.filter { $0.kind != .ignored }
            if !changed.isEmpty { keep(.uncommitted, CloneRemovalCheck.count(changed.count, "uncommitted file")) }
            let ignored = changes.filter { change in
                change.kind == .ignored && !change.path.split(separator: "/").contains { options.rebuildable.contains(String($0)) }
            }
            if let first = ignored.first {
                keep(.ignoredFiles, "\(CloneRemovalCheck.count(ignored.count, "ignored item")) git does not hold, such as \(first.path)")
            }
        } else {
            keep(.unknown, "Could not check for changes: \(status.stderr.trimmed)")
        }

        // Lowercase is assume-unchanged and S is skip-worktree. Status hides
        // changes to both.
        let flags = await copy.git(["ls-files", "-v", "-z"], includeWithheld: true)
        if flags.succeeded {
            let hidden = flags.stdout.split(separator: "\0").contains { $0.first.map { $0 == "S" || $0.isLowercase } ?? false }
            if hidden { keep(.hiddenChanges, "Some files are set to hide their changes from git status") }
        } else {
            keep(.unknown, "Could not check for hidden changes: \(flags.stderr.trimmed)")
        }
    }

    private static func proveMerged(_ head: String, clone: GitWorkingCopy, merged: MergedHeads,
                                    check: inout WorktreeRemovalCheck) async {
        var lookupProblem: String?
        if let branch = await clone.defaultBranch() {
            // Replacement objects could make an unmerged commit look merged.
            let ancestor = await clone.git(["merge-base", "--is-ancestor", head, "refs/remotes/origin/\(branch)"],
                                           extraEnvironment: ["GIT_NO_REPLACE_OBJECTS": "1"])
            if ancestor.succeeded {
                check.proof = .inDefaultBranch
                return
            }
            // Exit 1 is "no". Anything else means git could not tell.
            if ancestor.exitCode != 1 { lookupProblem = ancestor.stderr.trimmed }
        } else {
            lookupProblem = "the remote's default branch is not known"
        }
        switch merged {
        case .known(let heads) where heads.contains(head):
            check.proof = .mergedPullRequest
            return
        case .known: break
        case .unavailable(let why): lookupProblem = why
        }
        if let lookupProblem {
            check.keep.append(Finding(reason: .unknown, detail: "Could not check whether it is merged: \(lookupProblem)"))
        } else {
            check.keep.append(Finding(reason: .notMerged, detail: "No merged pull request ends at this commit"))
        }
    }

    /// Removing a worktree deletes its HEAD log. With no branch, that log can
    /// be all that still names commits made before HEAD moved.
    private static func checkDetachedHistory(_ head: String, gitFolder: URL, copy: GitWorkingCopy,
                                             keep: (Reason, String) -> Void) async {
        guard let log = try? String(contentsOf: gitFolder.appendingPathComponent("logs/HEAD"), encoding: .utf8) else {
            keep(.unknown, "Could not read its history")
            return
        }
        let commits = Set(log.split(separator: "\n").flatMap { $0.split(separator: " ").prefix(2).map(String.init) })
            .filter { !$0.allSatisfy { $0 == "0" } }.sorted()
        guard !commits.isEmpty else { return }
        let count = await copy.git(["rev-list", "--count"] + commits + ["--not", head, "--branches", "--remotes", "--tags"])
        guard count.succeeded, let number = Int(count.stdout.trimmed) else {
            keep(.unknown, "Could not check its earlier commits")
            return
        }
        if number > 0 { keep(.commitsOnlyHere, "\(CloneRemovalCheck.count(number, "earlier commit")) no branch holds") }
    }

    /// The kernel's spelling, as `lsof` prints it. Foundation's would drop a
    /// leading `/private` and never match.
    static func realPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    // MARK: Removing

    /// Removes the worktree `reviewed` describes, after checking it again. It
    /// stops if the worktree moved to another commit or branch, or now has a
    /// reason to stay. The branch is kept, and git is never forced.
    public static func remove(_ reviewed: WorktreeRemovalCheck, clone: GitWorkingCopy, merged: MergedHeads,
                              references: FolderReferences = .current(), options: Options = Options(),
                              inUse: @Sendable () async -> FoldersInUse = { await FoldersInUse.fromProcesses() }) async throws {
        guard let worktree = try await clone.listWorktrees().dropFirst().first(where: { $0.path == reviewed.path }) else {
            throw RepoError.invalidArgument("\(reviewed.path) is no longer a linked worktree.")
        }
        guard reviewed.isRemovable, worktree.head == reviewed.head, worktree.branch == reviewed.branch else {
            throw RepoError.invalidArgument("\(reviewed.path) has changed since it was checked.")
        }
        let now = await inspect(worktree, clone: clone, merged: merged, inUse: await inUse(), references: references,
                                options: options)
        guard now.isRemovable else {
            throw RepoError.invalidArgument("\(reviewed.path) was kept: \(now.keep.map(\.detail).joined(separator: "; "))")
        }
        let result = await clone.git(["worktree", "remove", "--", worktree.path])
        guard result.succeeded else {
            throw RepoError.gitFailed(command: "worktree remove", message: result.stderr.trimmed)
        }
    }
}

extension GitWorkingCopy {
    /// Every worktree, the main one first. Unlike `worktrees()`, a failure
    /// throws.
    public func listWorktrees() async throws -> [RepoWorktree] {
        let result = await git(["worktree", "list", "--porcelain"])
        let list = GitOutputParser.worktrees(result.stdout)
        guard result.succeeded, !list.isEmpty else {
            throw RepoError.gitFailed(command: "worktree list", message: result.stderr.trimmed)
        }
        return list
    }

    /// The real folder of one of this clone's worktrees, for handing to
    /// another app. The path comes from the clone's own files, which could
    /// name a script or an app, and Terminal runs a script it is given. So it
    /// must be a plain folder that git agrees is a worktree of this clone.
    public func verifiedWorktreeFolder(_ worktree: String) async -> URL? {
        let real = WorktreeRemovalCheck.realPath(worktree)
        var isFolder: ObjCBool = false
        guard real.hasPrefix("/"), FileManager.default.fileExists(atPath: real, isDirectory: &isFolder), isFolder.boolValue,
              let values = try? URL(fileURLWithPath: real, isDirectory: true).resourceValues(forKeys: [.isPackageKey]),
              values.isPackage != true else { return nil }
        let question = ["rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel"]
        let theirs = await GitWorkingCopy(path: real).git(question)
        let ours = await git(question)
        let found = theirs.stdout.split(separator: "\n").map { WorktreeRemovalCheck.realPath(String($0)) }
        let expected = ours.stdout.split(separator: "\n").map { WorktreeRemovalCheck.realPath(String($0)) }
        guard theirs.succeeded, ours.succeeded, found.count == 2, expected.count == 2,
              found[0] == expected[0], found[1] == real else { return nil }
        return URL(fileURLWithPath: real, isDirectory: true)
    }

    /// Adds a worktree at `destination` on a new branch from `startPoint`. The
    /// branch gets no upstream, so a push cannot land on the one it came from.
    public func addWorktree(at destination: String, newBranch: String, startPoint: String) async throws {
        guard !newBranch.hasScalarPrefix("-"), await git(["check-ref-format", "--branch", newBranch]).succeeded else {
            throw RepoError.invalidArgument("'\(newBranch)' is not a valid branch name.")
        }
        guard !startPoint.isEmpty, !startPoint.hasScalarPrefix("-") else {
            throw RepoError.invalidArgument("'\(startPoint)' is not a valid start point.")
        }
        guard destination.hasPrefix("/") else {
            throw RepoError.invalidArgument("Choose a full path for the worktree.")
        }
        try await changeWorktree(["add", "--no-track", "-b", newBranch, "--", destination, startPoint])
    }

    /// Moves a linked worktree. Refused while a process uses it, or when that
    /// cannot be checked. git refuses the main worktree and locked ones.
    public func moveWorktree(from source: String, to destination: String, inUse: FoldersInUse) async throws {
        switch inUse {
        case .unavailable(let why):
            throw RepoError.invalidArgument("Could not check what is using it: \(why)")
        case .known(let paths):
            guard !FoldersInUse.uses(paths, inside: WorktreeRemovalCheck.realPath(source)) else {
                throw RepoError.invalidArgument("A process is using this worktree.")
            }
        }
        guard destination.hasPrefix("/"), !FileManager.default.fileExists(atPath: destination) else {
            throw RepoError.invalidArgument("\(destination) already exists.")
        }
        try await changeWorktree(["move", "--", source, destination])
    }

    private func changeWorktree(_ arguments: [String]) async throws {
        let result = await git(["worktree"] + arguments)
        guard result.succeeded else {
            throw RepoError.gitFailed(command: "worktree \(arguments[0])", message: result.stderr.trimmed)
        }
    }
}

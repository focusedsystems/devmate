import DevMateCore
import Foundation

/// What a branch's changes are measured from.
public enum ChangeScope: String, Sendable, CaseIterable, Identifiable {
    /// Everything a pull request would carry: the merge base with the base
    /// branch through the working tree, uncommitted work included.
    case allChanges
    /// Only what is not committed yet.
    case uncommitted

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .allChanges: "All Changes"
        case .uncommitted: "Uncommitted"
        }
    }
}

public enum ChangeStatus: String, Sendable, Hashable {
    case added, modified, deleted, renamed, copied, typeChanged, untracked, conflicted

    /// The one letter the outline shows.
    public var letter: String {
        switch self {
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .typeChanged: "T"
        case .untracked: "?"
        case .conflicted: "U"
        }
    }

    public var title: String {
        switch self {
        case .added: "Added"
        case .modified: "Modified"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .copied: "Copied"
        case .typeChanged: "Type changed"
        case .untracked: "New, not yet added"
        case .conflicted: "Conflicted"
        }
    }
}

/// One file in a branch's changes.
public struct ChangedFile: Sendable, Hashable, Identifiable {
    public var path: String
    /// The name before a rename or copy.
    public var oldPath: String?
    public var status: ChangeStatus
    /// Nil for a binary file, which has no line counts.
    public var insertions: Int?
    public var deletions: Int?

    public var id: String { path }
    public var isBinary: Bool { insertions == nil && deletions == nil }

    public init(path: String, oldPath: String? = nil, status: ChangeStatus, insertions: Int? = nil, deletions: Int? = nil) {
        self.path = path
        self.oldPath = oldPath
        self.status = status
        self.insertions = insertions
        self.deletions = deletions
    }
}

/// A checkout's branch measured against its base branch.
public struct BranchChanges: Sendable, Equatable {
    public var scope: ChangeScope
    /// The checkout's top folder.
    public var root: String
    /// Nil for a detached HEAD.
    public var branch: String?
    public var headShort: String?
    /// The ref the branch is measured against, such as `origin/main`.
    public var base: String?
    /// What the diffs start from: the merge base, or HEAD for uncommitted work.
    public var compareTo: String?
    public var ahead: Int
    public var behind: Int
    public var files: [ChangedFile]
    /// New files past the cap, left out so a build folder cannot flood the list.
    public var omittedNewFiles: Int
    public var commits: [RepoCommit]
    /// The checkout's latest commits, the branch's own or not, to show where
    /// the branch has none of its own.
    public var recentCommits: [RepoCommit]
    /// The repository's folder name, the same for every worktree of it.
    public var repoName: String
    /// The worktree's own name when this checkout is a linked worktree, which is its folder name.
    public var worktreeName: String?

    public var insertions: Int { files.reduce(0) { $0 + ($1.insertions ?? 0) } }
    public var deletions: Int { files.reduce(0) { $0 + ($1.deletions ?? 0) } }
    /// The checkout's folder name, which for a worktree is the worktree's name.
    public var folderName: String { (root as NSString).lastPathComponent }

    public init(scope: ChangeScope, root: String, branch: String? = nil, headShort: String? = nil, base: String? = nil,
                compareTo: String? = nil, ahead: Int = 0, behind: Int = 0, files: [ChangedFile] = [],
                omittedNewFiles: Int = 0, commits: [RepoCommit] = [], recentCommits: [RepoCommit] = [],
                repoName: String? = nil, worktreeName: String? = nil) {
        self.repoName = repoName ?? (root as NSString).lastPathComponent
        self.worktreeName = worktreeName
        self.scope = scope
        self.root = root
        self.branch = branch
        self.headShort = headShort
        self.base = base
        self.compareTo = compareTo
        self.ahead = ahead
        self.behind = behind
        self.files = files
        self.omittedNewFiles = omittedNewFiles
        self.commits = commits
        self.recentCommits = recentCommits
    }
}

/// Reads git's machine output for changed files. Pure, so it is tested without a repository.
public enum ChangeParser {
    /// `git diff --name-status -z` output.
    public static func nameStatus(_ output: String) -> [ChangedFile] {
        let fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var files: [ChangedFile] = []
        var index = 0
        while index < fields.count {
            let code = fields[index]
            index += 1
            guard let first = code.first else { continue }
            if first == "R" || first == "C" {
                guard index + 1 < fields.count else { break }
                files.append(ChangedFile(path: fields[index + 1], oldPath: fields[index], status: first == "R" ? .renamed : .copied))
                index += 2
            } else {
                guard index < fields.count else { break }
                let status: ChangeStatus
                switch first {
                case "A": status = .added
                case "D": status = .deleted
                case "T": status = .typeChanged
                case "U": status = .conflicted
                default: status = .modified
                }
                files.append(ChangedFile(path: fields[index], status: status))
                index += 1
            }
        }
        return files
    }

    /// `git ls-files --others -z` output as new files, less those already
    /// listed. Git names a folder that is a work tree of its own (a nested
    /// repository, a linked worktree or a submodule not yet added) once, with
    /// a trailing slash; it is not a file of this checkout, so it is left out.
    public static func newFiles(_ output: String, known: Set<String> = []) -> [String] {
        GitOutputParser.paths(output).filter { !$0.hasSuffix("/") && !known.contains($0) }
    }

    /// `git diff --numstat -z` output as line counts by path; nil counts mean binary.
    public static func numstat(_ output: String) -> [String: (insertions: Int?, deletions: Int?)] {
        let fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var counts: [String: (insertions: Int?, deletions: Int?)] = [:]
        var index = 0
        while index < fields.count {
            let parts = fields[index].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            index += 1
            guard parts.count == 3 else { continue }
            var path = String(parts[2])
            if path.isEmpty {
                // A rename: the old and new names follow as their own fields.
                guard index + 1 < fields.count else { break }
                path = fields[index + 1]
                index += 2
            }
            counts[path] = (Int(parts[0]), Int(parts[1]))
        }
        return counts
    }
}

extension GitWorkingCopy {
    /// New files listed beyond this are counted, not shown.
    static let newFileCap = 400
    /// A new file larger than this has no line count.
    static let newFileCountLimit = 512 * 1024
    /// How many of the checkout's latest commits are read.
    static let recentCommitLimit = 30
    /// Git's empty tree, for a checkout with no commit yet.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    private static let readEnvironment = ["GIT_OPTIONAL_LOCKS": "0"]

    /// The branch measured against `base` (the default branch's remote copy
    /// when nil), as a pull request would see it. Reads only, and takes no
    /// index lock, so it can run while an agent is using git.
    public func branchChanges(scope: ChangeScope, base requested: String? = nil, commitLimit: Int = 100) async throws -> BranchChanges {
        let top = await git(["rev-parse", "--show-toplevel"], extraEnvironment: Self.readEnvironment)
        guard top.succeeded else {
            if top.stderr.contains("not a git repository") { throw RepoError.notAGitRepository(path) }
            throw RepoError.gitFailed(command: "rev-parse", message: top.stderr.trimmed)
        }
        let root = top.stdout.trimmed
        // Names come back relative to the top folder, so measure from there.
        if URL(fileURLWithPath: root).resolvingSymlinksInPath().path != URL(fileURLWithPath: path).resolvingSymlinksInPath().path {
            return try await GitWorkingCopy(path: root, withheld: withheld)
                .branchChanges(scope: scope, base: requested, commitLimit: commitLimit)
        }
        var result = BranchChanges(scope: scope, root: root)
        let gitDir = await git(["rev-parse", "--path-format=absolute", "--absolute-git-dir", "--git-common-dir"],
                               extraEnvironment: Self.readEnvironment)
        let dirs = gitDir.stdout.split(separator: "\n").map(String.init)
        if gitDir.succeeded, dirs.count == 2 {
            let common = URL(fileURLWithPath: dirs[1]).standardizedFileURL
            if common.lastPathComponent == ".git" { result.repoName = common.deletingLastPathComponent().lastPathComponent }
            if URL(fileURLWithPath: dirs[0]).resolvingSymlinksInPath().path != common.resolvingSymlinksInPath().path { result.worktreeName = (root as NSString).lastPathComponent }
        }

        let head = await git(["rev-parse", "--verify", "--quiet", "--short", "HEAD"], extraEnvironment: Self.readEnvironment)
        let hasHead = head.succeeded
        result.headShort = hasHead ? head.stdout.trimmed : nil
        let branch = await git(["symbolic-ref", "--quiet", "--short", "HEAD"], extraEnvironment: Self.readEnvironment)
        result.branch = branch.succeeded ? branch.stdout.trimmed : nil

        if hasHead { result.recentCommits = (try? await log(limit: Self.recentCommitLimit, ref: "HEAD")) ?? [] }

        let base = await resolveBase(requested)
        result.base = base
        if hasHead, let base {
            let counts = await git(["rev-list", "--left-right", "--count", "\(base)...HEAD"], extraEnvironment: Self.readEnvironment)
            let parts = counts.stdout.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if counts.succeeded, parts.count == 2 { (result.behind, result.ahead) = (parts[0], parts[1]) }
            if scope == .allChanges {
                result.commits = (try? await log(limit: commitLimit, ref: "\(base)..HEAD")) ?? []
            }
        }

        let compare: String
        if !hasHead {
            compare = Self.emptyTree
        } else if scope == .allChanges, let base,
                  case let mergeBase = await git(["merge-base", base, "HEAD"], extraEnvironment: Self.readEnvironment),
                  mergeBase.succeeded, !mergeBase.stdout.trimmed.isEmpty {
            compare = mergeBase.stdout.trimmed
        } else {
            compare = "HEAD"
        }
        result.compareTo = compare

        async let names = git(["diff", "--name-status", "-z", "-M", compare], extraEnvironment: Self.readEnvironment)
        async let numbers = git(["diff", "--numstat", "-z", "-M", compare], extraEnvironment: Self.readEnvironment)
        async let others = git(["ls-files", "--others", "--exclude-standard", "-z"], extraEnvironment: Self.readEnvironment)
        let (nameOutput, numberOutput, otherOutput) = await (names, numbers, others)
        guard nameOutput.succeeded else {
            throw RepoError.gitFailed(command: "diff", message: nameOutput.stderr.trimmed)
        }
        let counts = ChangeParser.numstat(numberOutput.stdout)
        var files = ChangeParser.nameStatus(nameOutput.stdout).map { file -> ChangedFile in
            var file = file
            if let found = counts[file.path] { (file.insertions, file.deletions) = found }
            return file
        }
        let known = Set(files.map(\.path))
        let untracked = ChangeParser.newFiles(otherOutput.stdout, known: known)
        for path in untracked.prefix(Self.newFileCap) {
            let lines = newFileLineCount(path)
            files.append(ChangedFile(path: path, status: .untracked, insertions: lines, deletions: lines.map { _ in 0 }))
        }
        result.omittedNewFiles = max(0, untracked.count - Self.newFileCap)
        result.files = files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return result
    }

    /// The unified diff of one changed file from where `changes` measures.
    public func diff(of file: ChangedFile, in changes: BranchChanges) async throws -> String {
        if URL(fileURLWithPath: changes.root).resolvingSymlinksInPath().path != URL(fileURLWithPath: path).resolvingSymlinksInPath().path {
            return try await GitWorkingCopy(path: changes.root, withheld: withheld).diff(of: file, in: changes)
        }
        let safe = try confined([file.path])
        if file.status == .untracked {
            let result = await git(["diff", "--no-color", "--no-index", "--", "/dev/null"] + safe)
            return result.stdout
        }
        let paths = try confined([file.path] + (file.oldPath.map { [$0] } ?? []))
        let result = await git(["diff", "--no-color", "-M", changes.compareTo ?? "HEAD", "--"] + paths,
                               extraEnvironment: Self.readEnvironment)
        guard result.succeeded else { throw RepoError.gitFailed(command: "diff", message: result.stderr.trimmed) }
        return result.stdout
    }

    /// Where HEAD's reflog lives, which every commit and checkout appends to:
    /// a worktree keeps it outside its own folder.
    public func reflogPath() async -> String? {
        let result = await git(["rev-parse", "--absolute-git-dir"], extraEnvironment: Self.readEnvironment)
        guard result.succeeded else { return nil }
        return result.stdout.trimmed + "/logs/HEAD"
    }

    private func resolveBase(_ requested: String?) async -> String? {
        var candidates: [String] = []
        if let requested, !requested.hasPrefix("-"), !requested.isEmpty { candidates.append(requested) }
        if let name = await defaultBranch() { candidates += ["origin/\(name)", name] }
        candidates += ["origin/main", "origin/master", "main", "master"]
        for candidate in candidates {
            let check = await git(["rev-parse", "--verify", "--quiet", "\(candidate)^{commit}"], extraEnvironment: Self.readEnvironment)
            if check.succeeded { return candidate }
        }
        return nil
    }

    private func newFileLineCount(_ relative: String) -> Int? {
        guard let data = try? readFile(relative), data.count <= Self.newFileCountLimit else { return nil }
        if data.prefix(8000).contains(0) { return nil }
        return data.isEmpty ? 0 : data.reduce(0) { $1 == 10 ? $0 + 1 : $0 } + (data.last == 10 ? 0 : 1)
    }
}

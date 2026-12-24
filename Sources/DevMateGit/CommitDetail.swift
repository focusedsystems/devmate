import DevMateCore
import Foundation

/// Everything a commit records: its message, who wrote and committed it, the
/// names that point at it, and its changes against its first parent.
public struct CommitDetail: Sendable, Equatable {
    public var commit: RepoCommit
    /// The message after its subject.
    public var body: String
    public var committer: String
    public var committedAt: Date?
    public var parents: [String]
    /// Branches and tags at this commit, as `git log --decorate` names them.
    public var refs: [String]
    /// The diff against the first parent, or against nothing for a first commit.
    public var diff: String
    /// The diff was longer than is read, so its end is missing.
    public var isCut = false
    /// Files taken out because this app must not show them.
    public var withheldFiles = 0
    /// The commit's page on its host, when `origin` names a host with one.
    public var webAddress: String?

    public init(commit: RepoCommit, body: String = "", committer: String = "", committedAt: Date? = nil,
                parents: [String] = [], refs: [String] = [], diff: String = "", isCut: Bool = false,
                withheldFiles: Int = 0, webAddress: String? = nil) {
        self.commit = commit
        self.body = body
        self.committer = committer
        self.committedAt = committedAt
        self.parents = parents
        self.refs = refs
        self.diff = diff
        self.isCut = isCut
        self.withheldFiles = withheldFiles
        self.webAddress = webAddress
    }

    /// The most of a diff that is read.
    static let diffByteLimit = 4 * 1024 * 1024

    /// Fields split by US (0x1f), with RS (0x1e) between them and the diff.
    static let format = "%H%x1f%h%x1f%an%x1f%ae%x1f%aI%x1f%s%x1f%cn%x1f%cI%x1f%P%x1f%D%x1f%b%x1e"
    /// Nothing the repository configures is run: no diff or text conversion program, no signature check.
    static let showOptions = ["--no-ext-diff", "--no-textconv", "--no-show-signature", "--no-color", "-M", "--diff-merges=first-parent", "--patch", "--format=\(format)"]

    /// A full or short object name, the only thing a read is given.
    static func isObjectName(_ sha: String) -> Bool {
        (7...64).contains(sha.count) && sha.allSatisfy { $0.isASCII && $0.isHexDigit && ($0.isNumber || $0.isLowercase) }
    }

    /// Reads `git show` in ``format``. Nil when it is out of shape.
    static func parse(_ output: String, withheld: WithheldPaths = .none, origin: String? = nil) -> CommitDetail? {
        guard let end = output.firstIndex(of: "\u{1e}") else { return nil }
        // The message is last and is split off no further.
        let fields = output[..<end].split(separator: "\u{1f}", maxSplits: 10, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 11, let sha = Optional(fields[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              isObjectName(sha) else { return nil }
        let iso = ISO8601DateFormatter()
        let commit = RepoCommit(sha: sha, shortSha: fields[1], author: fields[2], email: fields[3],
                                date: iso.date(from: fields[4]), subject: fields[5])
        var text = String(output[output.index(after: end)...].drop(while: \.isNewline))
        let isCut = text.utf8.count >= diffByteLimit
        if isCut {
            // Whole lines only.
            text = String(decoding: text.utf8.prefix(diffByteLimit), as: UTF8.self)
            if let last = text.lastIndex(of: "\n") { text = String(text[...last]) }
        }
        let shown = WithheldDiff.filter(text, withheld: withheld)
        return CommitDetail(
            commit: commit, body: fields[10].trimmingCharacters(in: .whitespacesAndNewlines), committer: fields[6],
            committedAt: iso.date(from: fields[7]), parents: fields[8].split(separator: " ").map(String.init),
            refs: fields[9].components(separatedBy: ", ").filter { !$0.isEmpty },
            diff: shown.text, isCut: isCut, withheldFiles: shown.removedFiles,
            webAddress: origin.flatMap(RemoteAddress.init(url:))?.commitAddress(sha))
    }
}

extension GitWorkingCopy {
    /// One commit in full. Reads only, and takes no lock.
    public func commitDetail(_ sha: String) async throws -> CommitDetail {
        guard CommitDetail.isObjectName(sha) else { throw RepoError.gitFailed(command: "show", message: "Not a commit: \(sha)") }
        if !withheld.isEmpty, let top = await topLevel(), top != path {
            // What is withheld is named from the top of the checkout.
            return try await GitWorkingCopy(path: top, withheld: withheld).commitDetail(sha)
        }
        async let origin = originURL()
        let result = await git(["show"] + CommitDetail.showOptions + [sha], extraEnvironment: ["GIT_OPTIONAL_LOCKS": "0"])
        guard result.succeeded else { throw RepoError.gitFailed(command: "show", message: result.stderr.trimmed) }
        guard let detail = CommitDetail.parse(result.stdout, withheld: withheld, origin: await origin) else {
            throw RepoError.gitFailed(command: "show", message: "The commit could not be read.")
        }
        return detail
    }

    private func topLevel() async -> String? {
        let result = await git(["rev-parse", "--show-toplevel"], extraEnvironment: ["GIT_OPTIONAL_LOCKS": "0"])
        return result.succeeded && !result.stdout.trimmed.isEmpty ? result.stdout.trimmed : nil
    }
}

extension RemoteChangesScript {
    /// `$1` folder, `$2` the mark, `$3` the commit.
    static var commitScript: String {
        """
        \(preamble)
        dir=$1 m=$2 sha=$3
        mark begin
        cd -- "$dir" 2>/dev/null || { mark nofolder; mark end; exit 0; }
        top=$(g rev-parse --show-toplevel 2>&1) || { mark notrepo; printf '%s' "$top"; mark end; exit 0; }
        cd -- "$top" || { mark nofolder; mark end; exit 0; }
        \(filterGuard)
        mark origin; g config --get remote.origin.url 2>/dev/null
        mark commit
        g show \(CommitDetail.showOptions.map(RemoteShell.quote).joined(separator: " ")) \\
          "$sha" 2>/dev/null | head -c \(CommitDetail.diffByteLimit + 256 * 1024)
        mark end
        """
    }

    static func commitArguments(for checkout: RemoteCheckout, sha: String, mark: String) -> [String]? {
        guard CommitDetail.isObjectName(sha) else { return nil }
        return sshArguments(for: checkout, remoteCommand: remoteCommand(script: commitScript, arguments: [checkout.folder, mark, sha]))
    }
}

extension RemoteGitReader {
    /// The same commit a local read gives, from a checkout on another Mac.
    public func commitDetail(_ sha: String) async throws -> CommitDetail {
        let mark = RemoteChangesScript.newMark()
        guard let arguments = RemoteChangesScript.commitArguments(for: checkout, sha: sha, mark: mark) else {
            throw RemoteChangesError.refused("This commit cannot be read over ssh.")
        }
        let output = try await run(arguments, limit: CommitDetail.diffByteLimit + 512 * 1024)
        guard let found = RemoteChangesScript.sections(output, mark: mark) else {
            throw RemoteChangesError.incomplete(checkout.displayName)
        }
        if found["nofolder"] != nil { throw RemoteChangesError.noFolder(checkout.folder) }
        if found["notrepo"] != nil { throw RepoError.notAGitRepository(checkout.folder) }
        if found["refused"] != nil { throw RemoteChangesError.refused("This repository sets a filter that cannot be turned off safely.") }
        guard let text = found["commit"], let detail = CommitDetail.parse(text, withheld: withheld, origin: found["origin"]) else {
            throw RepoError.gitFailed(command: "show", message: "That commit is not in this checkout.")
        }
        return detail
    }
}

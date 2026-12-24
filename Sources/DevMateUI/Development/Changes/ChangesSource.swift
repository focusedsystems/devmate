import DevMateCore
import DevMateGit
import Foundation

/// Where the inspector reads a branch's changes from. Git is the real one;
/// anything else (a fixture) lets the views be drawn without a repository.
public protocol ChangesSource: Sendable {
    func changes(scope: ChangeScope) async throws -> BranchChanges
    func diff(of file: ChangedFile, in changes: BranchChanges) async throws -> String
    /// One of the listed commits in full.
    func commit(_ sha: String) async throws -> CommitDetail
    /// Folders whose file events mean the changes may have moved. Empty for a source that never changes.
    func watchedFolders() async -> [String]
    /// Where the checkout is. A checkout on another Mac has no file events,
    /// so it is read again on a timer while it is on screen, and its files
    /// cannot be shown in the Finder.
    var place: ChangesPlace { get }
}

public extension ChangesSource {
    var place: ChangesPlace { .thisMac }

    func commit(_ sha: String) async throws -> CommitDetail {
        throw RepoError.gitFailed(command: "show", message: "Commits cannot be opened here.")
    }
}

/// Which Mac a checkout is on.
public enum ChangesPlace: Sendable, Hashable {
    case thisMac
    /// Another Mac, by the name to show for it.
    case remote(String)

    public var isRemote: Bool { if case .remote = self { true } else { false } }
}

/// A checkout an inspector can show: a folder on this Mac, or one on another
/// Mac read over ssh. A remote checkout is never read from this Mac's disk,
/// even when the same path exists here.
public enum ChangesCheckout: Sendable, Hashable {
    case thisMac(folder: String)
    case remote(RemoteCheckout)

    /// The source that reads it.
    public func source(base: String? = nil, withheld: WithheldPaths = .none) -> ChangesSource {
        switch self {
        case .thisMac(let folder): GitChangesSource(folder: folder, base: base, withheld: withheld)
        case .remote(let checkout): RemoteChangesSource(checkout: checkout, base: base, withheld: withheld)
        }
    }
}

/// A checkout on another Mac, read over ssh with one call per refresh.
public struct RemoteChangesSource: ChangesSource {
    public var reader: RemoteGitReader
    public var base: String?

    public init(checkout: RemoteCheckout, base: String? = nil, withheld: WithheldPaths = .none) {
        reader = RemoteGitReader(checkout: checkout, withheld: withheld)
        self.base = base
    }

    public func changes(scope: ChangeScope) async throws -> BranchChanges {
        try await reader.branchChanges(scope: scope, base: base)
    }

    public func diff(of file: ChangedFile, in changes: BranchChanges) async throws -> String {
        try await reader.diff(of: file, in: changes)
    }

    public func commit(_ sha: String) async throws -> CommitDetail { try await reader.commitDetail(sha) }

    public func watchedFolders() async -> [String] { [] }

    public var place: ChangesPlace { .remote(reader.checkout.displayName) }
}

/// A checkout on this Mac, read with the same guarded git calls the Repos view uses.
public struct GitChangesSource: ChangesSource {
    public var folder: String
    /// The branch to measure against; the default branch's remote copy when nil.
    public var base: String?
    public var withheld: WithheldPaths

    public init(folder: String, base: String? = nil, withheld: WithheldPaths = .none) {
        self.folder = folder
        self.base = base
        self.withheld = withheld
    }

    private var copy: GitWorkingCopy { GitWorkingCopy(path: folder, withheld: withheld) }

    public func changes(scope: ChangeScope) async throws -> BranchChanges {
        try await copy.branchChanges(scope: scope, base: base)
    }

    public func diff(of file: ChangedFile, in changes: BranchChanges) async throws -> String {
        try await copy.diff(of: file, in: changes)
    }

    public func commit(_ sha: String) async throws -> CommitDetail { try await copy.commitDetail(sha) }

    public func watchedFolders() async -> [String] {
        var folders = [folder]
        if let reflog = await copy.reflogPath() {
            let logs = (reflog as NSString).deletingLastPathComponent
            if FileManager.default.fileExists(atPath: logs) { folders.append(logs) }
        }
        return folders
    }
}

/// The pull request for the branch, when the host knows one. The inspector
/// only shows it; opening it is the host's choice.
public struct ChangesPullRequest: Sendable, Equatable {
    public enum State: String, Sendable { case open, draft, merged, closed }
    public enum Checks: String, Sendable { case passing, failing, pending }

    public var number: Int
    public var state: State
    public var checks: Checks?
    public var url: URL?

    public init(number: Int, state: State, checks: Checks? = nil, url: URL? = nil) {
        self.number = number
        self.state = state
        self.checks = checks
        self.url = url
    }
}

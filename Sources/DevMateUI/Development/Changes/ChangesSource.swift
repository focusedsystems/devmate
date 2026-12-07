import DevMateCore
import DevMateGit
import Foundation

/// Where the inspector reads a branch's changes from. Git is the real one;
/// anything else (a fixture) lets the views be drawn without a repository.
public protocol ChangesSource: Sendable {
    func changes(scope: ChangeScope) async throws -> BranchChanges
    func diff(of file: ChangedFile, in changes: BranchChanges) async throws -> String
    /// Folders whose file events mean the changes may have moved. Empty for a source that never changes.
    func watchedFolders() async -> [String]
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

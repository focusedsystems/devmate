import Foundation

/// Names one pull request, commit or run, the way a link to it does.
public struct DevItemAddress: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case pull, commit, run
        /// A pipeline's own id or name, read as its latest run.
        case pipeline
    }

    public var kind: Kind
    /// `owner/repo` on GitHub, `Project/Repo` on Azure DevOps. For a run on
    /// Azure DevOps, `Project/` alone, because a build address names no
    /// repository.
    public var remote: String
    /// The pull request number, the commit hash, the run or build id, or the
    /// pipeline's id or name.
    public var item: String
    /// Where the host's account lives, when the link says: the Azure DevOps
    /// organisation's address. A provider reading another one refuses.
    public var organization: String?
    /// The link's own web address, so a failed read can still offer it.
    public var webAddress: String?

    public init(kind: Kind, remote: String, item: String, organization: String? = nil, webAddress: String? = nil) {
        self.kind = kind
        self.remote = remote
        self.item = item
        self.organization = organization
        self.webAddress = webAddress
    }

    /// The part of `remote` after the last slash.
    public var repoName: String { remote.split(separator: "/").last.map(String.init) ?? remote }

    /// What a person calls it: `#7`, `abc1234` or `run 7`.
    public var title: String {
        switch kind {
        case .pull: return "pull request #\(item)"
        case .commit: return "commit \(item.prefix(7))"
        case .run: return "run \(item)"
        case .pipeline: return "pipeline \(item)"
        }
    }
}

/// What a provider read for one address.
public enum DevLinkedItem: Hashable, Sendable {
    case pull(DevPullRequest)
    case commit(DevCommit)
    case run(DevPipelineRun)
}

/// What a provider that cannot read one item throws.
public struct SingleItemUnsupported: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "This provider cannot read a single item from a link." }
}

public extension DevelopmentProvider {
    /// Reads the one item `address` names. It never lists a repository, and a
    /// provider gives up on its own within seconds.
    func item(at address: DevItemAddress, in repo: DevRepo) throws -> DevLinkedItem {
        throw SingleItemUnsupported()
    }
}

import Foundation

/// The host and repository a clone's `origin` names. Nil for any host DevMate
/// has no provider for, so a lookup never goes to the wrong one.
public struct RemoteAddress: Equatable, Sendable {
    public var provider: RepoProviderKind
    /// The owner on GitHub, the organisation on Azure DevOps.
    public var owner: String
    /// `owner/repo` on GitHub, `Project/Repo` on Azure DevOps.
    public var remote: String

    public init?(url: String) {
        var text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let host: String
        if let parts = URLComponents(string: text), let name = parts.host, ["https", "ssh"].contains(parts.scheme ?? "") {
            host = name.lowercased()
            text = parts.path
        } else {
            // git@host:path
            let halves = text.split(separator: ":", maxSplits: 1).map(String.init)
            guard halves.count == 2, let at = halves[0].lastIndex(of: "@") else { return nil }
            host = halves[0][halves[0].index(after: at)...].lowercased()
            text = halves[1].removingPercentEncoding ?? halves[1]
        }
        var path = text.split(separator: "/").map(String.init)
        let azure = ["dev", "azure", "com"].joined(separator: ".")
        if host == "github.com", path.count == 2 {
            if path[1].hasSuffix(".git") { path[1].removeLast(4) }
            provider = .github
            owner = path[0]
            remote = path.joined(separator: "/")
        } else if host == azure, path.count == 4, path[2] == "_git" {
            provider = .azureDevOps
            owner = path[0]
            remote = path[1] + "/" + path[3]
        } else if host == "ssh." + azure, path.count == 4, path[0] == "v3" {
            provider = .azureDevOps
            owner = path[1]
            remote = path[2] + "/" + path[3]
        } else {
            return nil
        }
    }

    /// The page the host has for a commit, once it has been pushed.
    public func commitAddress(_ sha: String) -> String? {
        var parts = URLComponents()
        parts.scheme = "https"
        switch provider {
        case .github:
            parts.host = "github.com"
            parts.path = "/\(remote)/commit/\(sha)"
        case .azureDevOps:
            let names = remote.split(separator: "/", maxSplits: 1).map(String.init)
            guard names.count == 2 else { return nil }
            parts.host = ["dev", "azure", "com"].joined(separator: ".")
            parts.path = "/\(owner)/\(names[0])/_git/\(names[1])/commit/\(sha)"
        default:
            return nil
        }
        return parts.string
    }
}

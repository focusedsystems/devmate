import DevMateCore
import Foundation

/// What `gh issue view` leaves out: whether the issue is locked, and for each
/// comment whether the signed-in person wrote it and the reactions on it.
public struct GitHubIssueExtras: Sendable, Equatable {
    public struct CommentExtras: Sendable, Equatable {
        public var isOwn: Bool
        public var reactions: [WorkReaction]
    }

    public var locked: Bool
    public var comments: [String: CommentExtras]
}

extension GitHubCLI {
    static let extrasQuery = """
    query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){issue(number:$number){locked \
    comments(first:100){nodes{id viewerDidAuthor reactionGroups{content viewerHasReacted users{totalCount}}}}}}}
    """

    public func issueExtras(repo: String, number: Int) throws -> GitHubIssueExtras {
        let output = try run(["api", "graphql", "-f", "query=\(Self.extrasQuery)", "-f", "owner=\(owner)",
                              "-f", "name=\(repo)", "-F", "number=\(number)"])
        return Self.issueExtras(from: Data(output.utf8))
    }

    public static func issueExtras(from data: Data) -> GitHubIssueExtras {
        guard let root = GitHubJSON.object(data) as? [String: Any],
              let issue = ((root["data"] as? [String: Any])?["repository"] as? [String: Any])?["issue"] as? [String: Any]
        else { return GitHubIssueExtras(locked: false, comments: [:]) }
        var comments: [String: GitHubIssueExtras.CommentExtras] = [:]
        for node in (issue["comments"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? [] {
            guard let id = node["id"] as? String else { continue }
            let reactions = (node["reactionGroups"] as? [[String: Any]] ?? []).compactMap { group -> WorkReaction? in
                guard let content = group["content"] as? String,
                      let count = (group["users"] as? [String: Any])?["totalCount"] as? Int, count > 0 else { return nil }
                return WorkReaction(id: content, count: count, isMine: group["viewerHasReacted"] as? Bool ?? false)
            }
            comments[id] = .init(isOwn: node["viewerDidAuthor"] as? Bool ?? false, reactions: reactions)
        }
        return GitHubIssueExtras(locked: issue["locked"] as? Bool ?? false, comments: comments)
    }

    public func lock(repo: String, number: Int) throws { try run(["issue", "lock", "\(number)", "-R", slug(repo)]) }
    public func unlock(repo: String, number: Int) throws { try run(["issue", "unlock", "\(number)", "-R", slug(repo)]) }

    public func deleteIssue(repo: String, number: Int) throws {
        try run(["issue", "delete", "\(number)", "-R", slug(repo), "--yes"])
    }

    public func editComment(id: String, text: String) throws {
        try run(["api", "graphql", "-f", "query=mutation($id:ID!,$text:String!){updateIssueComment(input:{id:$id,body:$text}){clientMutationId}}",
                 "-f", "id=\(id)", "-f", "text=\(text)"])
    }

    public func deleteComment(id: String) throws {
        try run(["api", "graphql", "-f", "query=mutation($id:ID!){deleteIssueComment(input:{id:$id}){clientMutationId}}",
                 "-f", "id=\(id)"])
    }

    public func react(content: String, to id: String, remove: Bool) throws {
        let name = remove ? "removeReaction" : "addReaction"
        try run(["api", "graphql", "-f",
                 "query=mutation($id:ID!,$content:ReactionContent!){\(name)(input:{subjectId:$id,content:$content}){clientMutationId}}",
                 "-f", "id=\(id)", "-f", "content=\(content)"])
    }

    /// Creates a branch linked to the issue.
    public func develop(repo: String, number: Int, branch: String, base: String?) throws {
        var arguments = ["issue", "develop", "\(number)", "-R", slug(repo), "--name", branch]
        if let base { arguments += ["--base", base] }
        try run(arguments)
    }

    // MARK: Assigned to the signed-in person

    private struct SearchIssue: Decodable {
        struct Repository: Decodable { var name: String }
        var number: Int
        var title: String
        var state: String
        var stateReason: String?
        var author: GitHubUser?
        var labels: [GitHubLabel]?
        var assignees: [GitHubUser]?
        var createdAt: Date?
        var updatedAt: Date?
        var closedAt: Date?
        var url: String
        var repository: Repository
    }

    /// The most results GitHub's search returns for one query.
    public static let searchLimit = 1000

    public func assignedIssues(limit: Int = GitHubCLI.searchLimit) throws -> [GitHubIssue] {
        let fields = "number,title,state,stateReason,author,labels,assignees,createdAt,updatedAt,closedAt,url,repository"
        let found = try decode([SearchIssue].self, ["search", "issues", "--assignee", "@me", "--owner", owner,
                                                   "--state", "open", "--limit", "\(limit)", "--json", fields])
        return found.map {
            GitHubIssue(repo: $0.repository.name, number: $0.number, title: $0.title, state: $0.state.uppercased(),
                        stateReason: $0.stateReason, author: $0.author, labels: $0.labels ?? [],
                        assignees: $0.assignees ?? [], createdAt: $0.createdAt, updatedAt: $0.updatedAt,
                        closedAt: $0.closedAt, url: $0.url)
        }
    }

    // MARK: Projects

    @discardableResult
    public func createProject(title: String) throws -> GitHubProject {
        let output = try run(["project", "create", "--owner", owner, "--title", title, "--format", "json"])
        guard let root = GitHubJSON.object(Data(output.utf8)) as? [String: Any], let number = root["number"] as? Int else {
            throw GitHubCLIError("Could not read the new project.")
        }
        return GitHubProject(id: root["id"] as? String ?? "", number: number, title: root["title"] as? String ?? title,
                             url: root["url"] as? String)
    }

    /// Adds an issue to a project and, when given, sets its Status.
    public func addToProject(number: Int, issueURL: String, status: String?) throws {
        let output = try run(["project", "item-add", "\(number)", "--owner", owner, "--url", issueURL, "--format", "json"])
        guard let status, !status.isEmpty,
              let root = GitHubJSON.object(Data(output.utf8)) as? [String: Any], let itemID = root["id"] as? String,
              let project = try projects().first(where: { $0.number == number }) else { return }
        let board = try board(for: project)
        guard let option = board.status?.options.first(where: { $0.name.caseInsensitiveCompare(status) == .orderedSame })
        else { return }
        try move(ProjectItem(id: itemID, title: ""), on: board, to: option)
    }
}

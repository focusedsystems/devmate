import DevMateCore
import Foundation

struct AzGitRef: Decodable {
    var name: String
    var objectId: String
}

struct AzLinkedCommit: Decodable {
    var commitId: String
    var comment: String?
}

struct AzPullRequest: Decodable {
    var pullRequestId: Int
    var title: String
    var status: String?
    var sourceRefName: String?
    var repository: AzGitRepo?
}

/// Relations, code links, field schemas, attachments, comments and branches
/// for Azure DevOps work items.
extension AzureProjectsProvider {
    // MARK: Relations

    static func relationKind(_ rel: String) -> WorkRelation.Kind? {
        switch rel {
        case "System.LinkTypes.Hierarchy-Reverse": return .parent
        case "System.LinkTypes.Hierarchy-Forward": return .child
        case "System.LinkTypes.Related": return .related
        case "System.LinkTypes.Dependency-Reverse": return .predecessor
        case "System.LinkTypes.Dependency-Forward": return .successor
        default: return rel.hasPrefix("System.LinkTypes.") ? .other : nil
        }
    }

    /// The number at the end of a work item's REST address.
    static func number(inItemURL url: String?) -> Int? {
        url?.split(separator: "/").last.flatMap { Int($0) }
    }

    func readRelations(_ item: WorkItem) throws -> [AzRelation] {
        let project = item.container, number = item.number
        let raw = try cli.decode(AzWorkItem.self, project: project, path: "wit/workitems/\(number)",
                                 query: [("$expand", "relations")])
        return raw.relations ?? []
    }

    public func relations(for item: WorkItem) async throws -> [WorkRelation] {
        let provider = self
        return try await off { cli in
            let relations = try provider.readRelations(item)
            var kinds: [Int: WorkRelation.Kind] = [:]
            var order: [Int] = []
            for relation in relations {
                guard let rel = relation.rel, let kind = Self.relationKind(rel),
                      let number = Self.number(inItemURL: relation.url), kinds[number] == nil else { continue }
                kinds[number] = kind
                order.append(number)
            }
            guard !order.isEmpty else { return [] }
            let fields = ["System.Title", "System.State", "System.WorkItemType", "System.TeamProject"]
            let rows = try Self.rawItems(order, project: nil, fields: fields, cli: cli)
            return rows.compactMap { row in
                guard let kind = kinds[row.id] else { return nil }
                let project = row.text("System.TeamProject") ?? item.container
                return WorkRelation(kind: kind, container: project, number: row.id, title: row.text("System.Title") ?? "",
                                    stateName: row.text("System.State"), itemKind: row.text("System.WorkItemType"),
                                    url: "\(cli.organization)/\(AzureCLI.encode(project))/_workitems/edit/\(row.id)")
            }
        }
    }

    /// The most items one branch or one read of dependencies holds.
    static let connectionLimit = 1000

    static func branchQuery(under number: Int) -> String {
        "SELECT [System.Id] FROM WorkItemLinks WHERE [Source].[System.Id] = \(number) "
            + "AND [System.Links.LinkType] = 'System.LinkTypes.Hierarchy-Forward' "
            + "AND [Target].[System.State] <> 'Removed' MODE (Recursive)"
    }

    /// A Dependency-Forward link runs from an item to the one that waits for it.
    static func dependencyQuery(projects: [String], workflow: AzureWorkflow) -> String {
        let closed = closedList(workflow)
        var query = "SELECT [System.Id] FROM WorkItemLinks WHERE [Source].[System.State] <> 'Removed' "
            + "AND [Source].[System.State] NOT IN (\(closed)) "
        if !projects.isEmpty {
            query += "AND [Source].[System.TeamProject] IN (\(projects.map(quoted).joined(separator: ", "))) "
        }
        return query + "AND [System.Links.LinkType] = 'System.LinkTypes.Dependency-Forward' "
            + "AND [Target].[System.State] <> 'Removed' AND [Target].[System.State] NOT IN (\(closed)) MODE (MustContain)"
    }

    private static func linkQuery(_ query: String, cli: AzureCLI) throws -> AzWiqlResult {
        try cli.decode(AzWiqlResult.self, project: nil, path: "wit/wiql", query: [("$top", "\(connectionLimit)")],
                       method: "POST", body: AzureJSON.text(["query": query]), contentType: "application/json")
    }

    public func descendants(of item: WorkItem) async throws -> [WorkItem]? {
        let workflow = workflow, number = item.number
        return try await off { cli in
            let ids = try Self.linkQuery(Self.branchQuery(under: number), cli: cli).ids.filter { $0 != number }
            return try Self.read(Array(ids.prefix(Self.connectionLimit)), project: nil, fields: Self.listFields,
                                 workflow: workflow, cli: cli)
        }
    }

    public func dependencies() async throws -> WorkDependencies {
        let workflow = workflow, projects = projects
        return try await off { cli in
            let result = try Self.linkQuery(Self.dependencyQuery(projects: projects, workflow: workflow), cli: cli)
            let pairs = (result.links ?? []).compactMap { link in link.source.map { ($0, link.target) } }
            var seen = Set<Int>()
            let ids = pairs.flatMap { [$0.0, $0.1] }.filter { seen.insert($0).inserted }
            guard !ids.isEmpty else { return WorkDependencies() }
            let items = try Self.read(ids, project: nil, fields: Self.listFields, workflow: workflow, cli: cli)
            let byNumber = Dictionary(items.map { ($0.number, $0.id) }, uniquingKeysWith: { first, _ in first })
            return WorkDependencies(links: pairs.compactMap { source, target in
                guard let from = byNumber[source], let to = byNumber[target] else { return nil }
                return WorkItemLink(kind: .blocks, from: from, to: to)
            }, items: items)
        }
    }

    public func attachments(for item: WorkItem) async throws -> [WorkAttachment] {
        let provider = self
        return try await off { _ in
            try provider.readRelations(item).compactMap { relation in
                guard relation.rel == "AttachedFile", let url = relation.url else { return nil }
                return WorkAttachment(id: url, name: relation.attributes?.name ?? "Attachment", url: url,
                                      size: relation.attributes?.resourceSize)
            }
        }
    }

    public func authorize(_ request: URLRequest) async throws -> URLRequest {
        guard cli.mayCarryToken(to: request.url) else { return request }
        if let tokenProvider = cli.tokenProvider {
            var signed = request
            signed.setValue("Bearer " + (try tokenProvider()), forHTTPHeaderField: "Authorization")
            return signed
        }
        if let requestAuthorizer { return try await requestAuthorizer(request) }
        return request
    }

    // MARK: Code links

    /// The project id, repository id and the rest of a `vstfs` artifact link.
    static func artifact(_ url: String) -> (kind: WorkLink.Kind, project: String, repo: String, rest: String)? {
        let table: [(String, WorkLink.Kind)] = [("vstfs:///Git/Commit/", .commit), ("vstfs:///Git/Ref/", .branch),
                                                ("vstfs:///Git/PullRequestId/", .pullRequest)]
        for (prefix, kind) in table where url.hasPrefix(prefix) {
            let parts = (String(url.dropFirst(prefix.count)).removingPercentEncoding ?? "").split(separator: "/", maxSplits: 2)
            guard parts.count == 3 else { return nil }
            return (kind, String(parts[0]), String(parts[1]), String(parts[2]))
        }
        return nil
    }

    static func artifactURL(kind: WorkLink.Kind, project: String, repo: String, rest: String) -> String? {
        let tail: String
        switch kind {
        case .commit: tail = "Commit/\(project)%2F\(repo)%2F\(rest)"
        case .pullRequest: tail = "PullRequestId/\(project)%2F\(repo)%2F\(rest)"
        case .branch:
            let encoded = ("GB" + rest).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? rest
            tail = "Ref/\(project)%2F\(repo)%2F\(encoded)"
        case .other: return nil
        }
        return "vstfs:///Git/" + tail
    }

    static func linkName(_ kind: WorkLink.Kind) -> String {
        switch kind {
        case .commit: return "Fixed in Commit"
        case .pullRequest: return "Pull Request"
        default: return "Branch"
        }
    }

    static func prState(_ status: String?) -> String {
        switch status?.lowercased() {
        case "completed": return "MERGED"
        case "abandoned": return "CLOSED"
        default: return "OPEN"
        }
    }

    /// Linked commits, branches and pull requests, resolved to names.
    public func links(for item: WorkItem) async throws -> [WorkLink] {
        let provider = self
        return try await off { cli in
            var found: [WorkLink] = []
            var repos: [String: AzGitRepo] = [:]
            for relation in try provider.readRelations(item) where relation.rel == "ArtifactLink" {
                guard let url = relation.url, let artifact = Self.artifact(url), found.count < 24 else { continue }
                let repo: AzGitRepo
                if let known = repos[artifact.repo] { repo = known }
                else if let read = try? cli.decode(AzGitRepo.self, project: nil, path: "git/repositories/\(artifact.repo)") {
                    repos[artifact.repo] = read
                    repo = read
                } else { continue }
                let project = artifact.project
                let web = "\(cli.organization)/\(AzureCLI.encode(project))/_git/\(AzureCLI.encode(repo.name))"
                switch artifact.kind {
                case .commit:
                    let commit = try? cli.decode(AzLinkedCommit.self, project: nil,
                                                 path: "git/repositories/\(artifact.repo)/commits/\(artifact.rest)")
                    let subject = commit?.comment?.split(separator: "\n").first.map(String.init) ?? artifact.rest
                    found.append(WorkLink(container: repo.name, number: 0, title: subject, url: "\(web)/commit/\(artifact.rest)",
                                          state: "", closesItem: false, kind: .commit, name: artifact.rest))
                case .branch:
                    let name = artifact.rest.hasPrefix("GB") ? String(artifact.rest.dropFirst(2)) : artifact.rest
                    found.append(WorkLink(container: repo.name, number: 0, title: name,
                                          url: "\(web)?version=GB\(AzureCLI.encode(name))", state: "", closesItem: false,
                                          kind: .branch, name: name))
                case .pullRequest:
                    guard let id = Int(artifact.rest),
                          let pr = try? cli.decode(AzPullRequest.self, project: nil,
                                                   path: "git/repositories/\(artifact.repo)/pullrequests/\(id)") else { continue }
                    found.append(WorkLink(container: repo.name, number: id, title: pr.title, url: "\(web)/pullrequest/\(id)",
                                          state: Self.prState(pr.status), closesItem: false, kind: .pullRequest))
                case .other: break
                }
            }
            return found
        }
    }

    /// Branches and open pull requests whose names match, across the item's
    /// project's repositories.
    public func linkCandidates(for item: WorkItem, matching query: String) async throws -> [WorkLink] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let project = item.container
        return try await off { cli in
            let repos = try cli.decode(AzList<AzGitRepo>.self, project: project, path: "git/repositories").value.prefix(12)
            var found: [WorkLink] = []
            for repo in repos {
                let web = "\(cli.organization)/\(AzureCLI.encode(project))/_git/\(AzureCLI.encode(repo.name))"
                let refs = (try? cli.decode(AzList<AzGitRef>.self, project: project,
                                            path: "git/repositories/\(repo.id)/refs", query: [("filter", "heads/")]).value) ?? []
                for ref in refs {
                    let name = AzureJSON.branch(ref.name) ?? ref.name
                    guard needle.isEmpty || name.lowercased().contains(needle) else { continue }
                    found.append(WorkLink(container: repo.name, number: 0, title: name,
                                          url: "\(web)?version=GB\(AzureCLI.encode(name))", state: "", closesItem: false,
                                          kind: .branch, name: name))
                }
                let pulls = (try? cli.decode(AzList<AzPullRequest>.self, project: project,
                                             path: "git/repositories/\(repo.id)/pullrequests",
                                             query: [("searchCriteria.status", "active"), ("$top", "50")]).value) ?? []
                for pr in pulls where needle.isEmpty || pr.title.lowercased().contains(needle) || String(pr.pullRequestId) == needle {
                    found.append(WorkLink(container: repo.name, number: pr.pullRequestId, title: pr.title,
                                          url: "\(web)/pullrequest/\(pr.pullRequestId)", state: "OPEN", closesItem: false,
                                          kind: .pullRequest))
                }
            }
            return Array(found.prefix(60))
        }
    }

    public func addLink(_ link: WorkLink, to item: WorkItem) async throws {
        let project = item.container, number = item.number
        try await off { cli in
            try Self.attach(link, project: project, number: number, comment: nil, cli: cli)
        }
    }

    static func attach(_ link: WorkLink, project: String, number: Int, comment: String?, cli: AzureCLI) throws {
        let repo = try cli.decode(AzGitRepo.self, project: project, path: "git/repositories/\(AzureCLI.encode(link.container))")
        guard let projectID = repo.project?.id else { throw AzureCLIError("\(link.container) has no project id.") }
        let rest = link.kind == .pullRequest ? String(link.number) : (link.name ?? link.title)
        guard let uri = artifactURL(kind: link.kind, project: projectID, repo: repo.id, rest: rest) else {
            throw AzureCLIError("That cannot be linked.")
        }
        var attributes: [String: Any] = ["name": linkName(link.kind)]
        if let comment { attributes["comment"] = comment }
        let body = AzureJSON.text([["op": "add", "path": "/relations/-",
                                    "value": ["rel": "ArtifactLink", "url": uri, "attributes": attributes]]])
        try cli.request(method: "PATCH", project: project, path: "wit/workitems/\(number)", body: body,
                        contentType: "application/json-patch+json")
    }

    /// Creates the branch from `base` (or the repository's default) and links
    /// it to the item.
    public func createBranch(_ request: WorkBranchRequest, for item: WorkItem) async throws {
        let project = item.container, number = item.number
        try await off { cli in
            let repo = try cli.decode(AzGitRepo.self, project: project,
                                      path: "git/repositories/\(AzureCLI.encode(request.repository))")
            let base = request.base ?? AzureJSON.branch(repo.defaultBranch) ?? "main"
            let refs = try cli.decode(AzList<AzGitRef>.self, project: project, path: "git/repositories/\(repo.id)/refs",
                                      query: [("filter", "heads/" + base)]).value
            guard let source = refs.first(where: { $0.name == "refs/heads/" + base }) else {
                throw AzureCLIError("\(request.repository) has no branch \(base).")
            }
            let update: [[String: String]] = [["name": "refs/heads/" + request.name,
                                               "oldObjectId": String(repeating: "0", count: 40),
                                               "newObjectId": source.objectId]]
            try cli.request(method: "POST", project: project, path: "git/repositories/\(repo.id)/refs",
                            body: AzureJSON.text(update), contentType: "application/json")
            let link = WorkLink(container: request.repository, number: 0, title: request.name, url: "", state: "",
                                closesItem: false, kind: .branch, name: request.name)
            try Self.attach(link, project: project, number: number, comment: request.linkComment, cli: cli)
        }
    }

    // MARK: Fields

    public func fieldSchema(for item: WorkItem) async throws -> [WorkFieldDescriptor] {
        let project = item.container, kind = item.kind ?? ""
        async let states = off { try $0.decode(AzList<AzWorkItemType.State>.self, project: project,
                                               path: "wit/workitemtypes/\(AzureCLI.encode(kind))/states").value }
        async let types = off { try $0.decode(AzList<AzWorkItemType>.self, project: project, path: "wit/workitemtypes").value }
        async let areas = off { try $0.decode(AzClassificationNode.self, project: project,
                                              path: "wit/classificationnodes/areas", query: [("$depth", "6")]) }
        async let iterations = off { try $0.decode(AzClassificationNode.self, project: project,
                                                   path: "wit/classificationnodes/iterations", query: [("$depth", "5")]) }
        let stateNames = ((try? await states) ?? []).map(\.name)
        let kinds = ((try? await types) ?? []).filter { $0.isDisabled != true }.map(\.name)
        let areaPaths = (try? await areas).map { Self.areaPaths(from: $0) } ?? []
        let plans = (try? await iterations).map { Self.plans(from: $0).map(\.id) } ?? []
        return Self.schema(for: item, states: stateNames, kinds: kinds, areas: areaPaths, iterations: plans)
    }

    static func schema(for item: WorkItem, states: [String], kinds: [String], areas: [String],
                       iterations: [String]) -> [WorkFieldDescriptor] {
        let kind = (item.kind ?? "").lowercased()
        var fields = [
            WorkFieldDescriptor(key: WorkFieldKey.state, label: "State", kind: .picker,
                                options: states.contains(item.stateName) || item.stateName.isEmpty ? states : states + [item.stateName]),
            WorkFieldDescriptor(key: WorkFieldKey.reason, label: "Reason", isReadOnly: true),
            WorkFieldDescriptor(key: WorkFieldKey.kind, label: "Type", kind: .picker, options: kinds),
            WorkFieldDescriptor(key: WorkFieldKey.priority, label: "Priority", kind: .picker,
                                options: ["1", "2", "3", "4"]),
            WorkFieldDescriptor(key: WorkFieldKey.dueDate, label: "Due Date", kind: .date),
            WorkFieldDescriptor(key: WorkFieldKey.area, label: "Area", kind: .picker, options: areas),
            WorkFieldDescriptor(key: WorkFieldKey.iteration, label: "Iteration", kind: .picker, options: iterations),
        ]
        if kind == "task" || item.fields?[WorkFieldKey.effortOriginal] != nil {
            fields += [
                WorkFieldDescriptor(key: WorkFieldKey.effortOriginal, label: "Original Estimate", kind: .number),
                WorkFieldDescriptor(key: WorkFieldKey.effortRemaining, label: "Remaining Work", kind: .number),
                WorkFieldDescriptor(key: WorkFieldKey.effortCompleted, label: "Completed Work", kind: .number),
            ]
        }
        if kind == "bug" {
            fields.append(WorkFieldDescriptor(key: WorkFieldKey.reproSteps, label: "Repro Steps", kind: .markdown))
        }
        if item.fields?[WorkFieldKey.acceptanceCriteria] != nil
            || !["task", "bug", "epic", "issue", "test case", ""].contains(kind) {
            fields.append(WorkFieldDescriptor(key: WorkFieldKey.acceptanceCriteria, label: "Acceptance Criteria",
                                              kind: .markdown))
        }
        return fields
    }

    // MARK: Deleting, comments, mentions

    public func delete(_ item: WorkItem) async throws {
        try await apply(WorkItemChange(setFields: [WorkFieldKey.state: "Removed"]), to: item)
    }

    public func editComment(_ comment: WorkComment, body: String, on item: WorkItem) async throws {
        let project = item.container, number = item.number
        // People the comment already mentions stay mentioned.
        let text = AzureJSON.text(["text": AzureCommentFormat.html(body, mentions: AzureCommentFormat.mentions(in: comment.html ?? ""))])
        try await off { cli in
            try cli.request(method: "PATCH", project: project, path: "wit/workItems/\(number)/comments/\(comment.id)",
                            query: [("format", "html")], body: text, contentType: "application/json", apiVersion: "7.1-preview.4")
        }
    }

    public func deleteComment(_ comment: WorkComment, on item: WorkItem) async throws {
        let project = item.container, number = item.number
        try await off { cli in
            try cli.request(method: "DELETE", project: project, path: "wit/workItems/\(number)/comments/\(comment.id)",
                            apiVersion: "7.1-preview.4")
        }
    }

    public func react(_ reaction: String, to comment: WorkComment, on item: WorkItem) async throws {
        let project = item.container, number = item.number
        let mine = comment.reactions?.first { $0.id == reaction }?.isMine ?? false
        try await off { cli in
            try cli.request(method: mine ? "DELETE" : "PUT", project: project,
                            path: "wit/workItems/\(number)/comments/\(comment.id)/reactions/\(AzureCLI.encode(reaction))",
                            apiVersion: "7.1-preview.1")
        }
    }

    /// A mention in the comment box is its plain text. `comment(_:mentions:on:)`
    /// turns it into the link, escaping everything else.
    public func mention(_ person: WorkPerson) -> String { "@" + person.display }
}

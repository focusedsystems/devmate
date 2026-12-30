import DevMateCore
import Foundation

/// How a process names its states. Azure DevOps lets each project choose, so
/// the app says what closing and reopening mean for it.
public struct AzureWorkflow: Equatable, Sendable {
    /// Set on an item when it is closed.
    public var closedState: String
    /// Set on an item when it is reopened.
    public var reopenState: String
    /// States that count as closed, case-insensitively.
    public var closedStates: Set<String>
    /// The type of an item created from the Projects view.
    public var newItemType: String

    public init(closedState: String = "Closed", reopenState: String = "Active",
                closedStates: Set<String> = ["Closed", "Done", "Removed", "Completed", "Resolved", "Cut"],
                newItemType: String = "Task") {
        self.closedState = closedState
        self.reopenState = reopenState
        self.closedStates = Set(closedStates.map { $0.lowercased() })
        self.newItemType = newItemType
    }

    func isClosed(_ state: String) -> Bool { closedStates.contains(state.lowercased()) }
}

/// Which teams' boards are listed.
public enum AzureTeamScope: Equatable, Sendable {
    /// The configured team, or each project's default team.
    case configured
    /// Every team in each project.
    case all
}

/// Azure DevOps work items, boards and saved queries, for the Projects view.
/// A container is a project: `containers` lists the projects to read.
public struct AzureProjectsProvider: ProjectsProvider {
    public let cli: AzureCLI
    public let workflow: AzureWorkflow
    /// The team whose boards are listed. When nil, each project's default team.
    public let team: String?
    /// The projects whose boards and saved queries are offered.
    public let projects: [String]
    /// Which teams' boards are listed.
    public var teams: AzureTeamScope = .configured
    /// List only boards whose columns map onto states, which are the ones a
    /// card can be moved on. Reading each board to tell costs a request.
    public var onlyBoardsWithStateMappings = false
    /// The query folders to list, such as a shared root. Empty lists them all.
    public var queryRoots: [String] = []
    /// The most items one container read takes.
    public var listLimit = AzureProjectsProvider.listLimit
    /// The most items one board read takes. Boards page past `listLimit`.
    public var boardLimit = 2000
    /// Signs requests for attachments and images when the app has no token
    /// source of its own.
    public var requestAuthorizer: (@Sendable (URLRequest) async throws -> URLRequest)?

    public init(cli: AzureCLI, projects: [String], workflow: AzureWorkflow = AzureWorkflow(), team: String? = nil,
                teams: AzureTeamScope = .configured, queryRoots: [String] = []) {
        self.cli = cli
        self.projects = projects
        self.workflow = workflow
        self.team = team
        self.teams = teams
        self.queryRoots = queryRoots
    }

    public init(organization: String, projects: [String], workflow: AzureWorkflow = AzureWorkflow(),
                team: String? = nil, teams: AzureTeamScope = .configured, queryRoots: [String] = []) {
        self.init(cli: AzureCLI(organization: organization), projects: projects, workflow: workflow, team: team,
                  teams: teams, queryRoots: queryRoots)
    }

    /// The projects a registry's Azure DevOps repositories live in, in order,
    /// for `ProjectsConfiguration.containers`.
    public static func containers(in catalog: RepoCatalog) -> [String] {
        var seen = Set<String>()
        return catalog.repos.filter { $0.provider == .azureDevOps && $0.surfaces.projects }.compactMap { repo in
            let parts = (repo.remote ?? "").split(separator: "/")
            return parts.count >= 2 ? String(parts[parts.count - 2]) : nil
        }.filter { seen.insert($0).inserted }
    }

    public var vocabulary: ProjectsVocabulary {
        ProjectsVocabulary(container: "Project", containerPlural: "Projects", tag: "Tag", person: "Assigned To",
                           plan: "Iteration", itemNoun: "Work Item", siteName: "Azure DevOps",
                           imagePolicyNote: "Images are not loaded, because Azure DevOps needs its sign-in")
    }

    public var features: ProjectFeatures {
        [.create, .edit, .comment, .tags, .people, .plans, .closeReopen, .boards, .queries, .linkedPullRequests,
         .assignedItems, .orgWideList, .fields, .relations, .attachments, .codeLinks, .delete, .commentEditing,
         .reactions, .branches]
    }

    public var closeReasons: [WorkCloseReason] {
        [WorkCloseReason(id: "completed", title: "Completed", resolution: .completed)]
    }

    public var laneProvider: LaneItemProvider? { .azureDevOps }

    public func reference(for item: WorkItem) -> String { "AB#\(item.number)" }

    func off<T: Sendable>(_ work: @escaping @Sendable (AzureCLI) throws -> T) async throws -> T {
        let cli = cli
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work(cli) })
            }
        }
    }

    public func currentPerson() async throws -> String? {
        let connection = try await off { try $0.decode(AzConnection.self, project: nil, path: "connectionData",
                                                       apiVersion: "7.1-preview.1") }
        return connection.authenticatedUser?.properties?.Account?.value
    }

    // MARK: Items

    public func items(in container: String) async throws -> [WorkItem] {
        try await items(in: container, options: WorkListOptions(limit: listLimit)).items
    }

    public func items(in container: String, options: WorkListOptions) async throws -> WorkListResult {
        let workflow = workflow
        let limit = options.limit ?? listLimit
        return try await off { cli in
            let query = Self.itemsQuery(project: container, includeClosed: options.includeClosed, workflow: workflow)
            let ids = try Self.wiql(query, project: container, cli: cli, limit: limit + 1)
            let read = Array(ids.prefix(limit))
            return WorkListResult(items: try Self.read(read, project: container, fields: Self.listFields,
                                                       workflow: workflow, cli: cli),
                                  truncated: ids.count > read.count)
        }
    }

    /// Every project's items in one query, closed ones too when asked.
    public func allItems(options: WorkListOptions) async throws -> WorkListResult {
        let workflow = workflow, projects = projects
        let limit = options.limit ?? listLimit
        return try await off { cli in
            let query = Self.orgQuery(projects: projects, includeClosed: options.includeClosed, workflow: workflow)
            let ids = try Self.wiql(query, project: nil, cli: cli, limit: limit + 1)
            let read = Array(ids.prefix(limit))
            return WorkListResult(items: try Self.read(read, project: nil, fields: Self.listFields,
                                                       workflow: workflow, cli: cli),
                                  truncated: ids.count > read.count)
        }
    }

    /// Everything assigned to the signed-in person that is not finished.
    public func assignedItems() async throws -> [WorkItem] {
        let workflow = workflow, limit = listLimit
        return try await off { cli in
            let ids = try Self.wiql(Self.assignedQuery(workflow: workflow), project: nil, cli: cli, limit: limit)
            return try Self.read(ids, project: nil, fields: Self.listFields, workflow: workflow, cli: cli)
        }
    }

    public func item(container: String, number: Int) async throws -> WorkItem {
        let workflow = workflow
        return try await off { cli in
            let raw = try cli.decode(AzWorkItem.self, project: container, path: "wit/workitems/\(number)",
                                     query: [("$expand", "none")])
            var item = Self.workItem(raw, workflow: workflow, cli: cli, project: container)
            let comments = try? cli.decode(AzComments.self, project: container, path: "wit/workItems/\(number)/comments",
                                           query: [("$expand", "reactions")], apiVersion: "7.1-preview.4")
            item.comments = (comments?.comments ?? []).map { comment in
                WorkComment(id: "\(comment.id)", author: comment.createdBy.map(Self.person),
                            body: AzureCommentFormat.markdown(comment.text ?? ""), createdAt: comment.createdDate,
                            url: "\(item.url)?discussionId=\(comment.id)", html: comment.text,
                            reactions: (comment.reactions ?? []).filter { ($0.count ?? 0) > 0 }.map {
                                WorkReaction(id: $0.type, count: $0.count ?? 0, isMine: $0.isCurrentUserEngaged ?? false)
                            })
            }
            return item
        }
    }

    public func metadata(for container: String) async throws -> WorkMetadata {
        async let tags = off { try $0.decode(AzList<AzTag>.self, project: container, path: "wit/tags",
                                             apiVersion: "7.1-preview.1").value }
        async let plans = off { try $0.decode(AzClassificationNode.self, project: container,
                                              path: "wit/classificationnodes/iterations",
                                              query: [("$depth", "5")]) }
        async let areas = off { try $0.decode(AzClassificationNode.self, project: container,
                                              path: "wit/classificationnodes/areas", query: [("$depth", "6")]) }
        async let people = off { cli in
            let team = try self.team ?? Self.defaultTeam(project: container, cli: cli)
            return try cli.decode(AzList<AzTeamMember>.self, project: nil, path: "projects/\(AzureCLI.encode(container))/teams/\(AzureCLI.encode(team))/members").value
        }
        async let types = off { try $0.decode(AzList<AzWorkItemType>.self, project: container,
                                              path: "wit/workitemtypes").value }
        async let repositories = off { try $0.decode(AzList<AzGitRepo>.self, project: container,
                                                     path: "git/repositories").value }
        let kinds = ((try? await types) ?? []).filter { $0.isDisabled != true }.map(\.name)
        let states = await statesByKind(kinds, project: container)
        var closed = Set(states.values.flatMap { $0 }.filter(\.isClosed).map(\.name))
        if closed.isEmpty { closed = workflow.closedStates.map(Self.titleCase).reduce(into: Set<String>()) { $0.insert($1) } }
        return WorkMetadata(tags: ((try? await tags) ?? []).map { WorkTag(name: $0.name) },
                            plans: (try? await plans).map { Self.plans(from: $0) } ?? [],
                            people: ((try? await people) ?? []).compactMap { $0.identity }.map(Self.person),
                            kinds: kinds,
                            areas: (try? await areas).map { Self.areaPaths(from: $0) } ?? [],
                            priorities: [1, 2, 3, 4],
                            statesByKind: states.mapValues { $0.map(\.name) }, closedStates: closed,
                            repositories: ((try? await repositories) ?? []).map(\.name).sorted())
    }

    /// Each type's own states, in the order the process lists them.
    func statesByKind(_ kinds: [String], project: String) async -> [String: [AzWorkItemType.State]] {
        await withTaskGroup(of: (String, [AzWorkItemType.State]).self) { group in
            for kind in kinds {
                group.addTask {
                    let found = try? await off { try $0.decode(AzList<AzWorkItemType.State>.self, project: project,
                                                               path: "wit/workitemtypes/\(AzureCLI.encode(kind))/states").value }
                    return (kind, found ?? [])
                }
            }
            var all: [String: [AzWorkItemType.State]] = [:]
            for await (kind, states) in group where !states.isEmpty { all[kind] = states }
            return all
        }
    }

    public func create(_ draft: WorkItemDraft) async throws -> Int? {
        let workflow = workflow
        let body = AzureJSON.text(Self.createOperations(draft))
        let type = draft.kind ?? workflow.newItemType
        let created = try await off { cli in
            try cli.decode(AzWorkItem.self, project: draft.container,
                           path: "wit/workitems/$" + AzureCLI.encode(type), method: "POST",
                           body: body, contentType: "application/json-patch+json")
        }
        return created.id
    }

    public func apply(_ change: WorkItemChange, to item: WorkItem) async throws {
        let operations = Self.changeOperations(change, current: item, workflow: workflow)
        guard !operations.isEmpty else { return }
        let project = item.container, number = item.number
        let body = AzureJSON.text(operations)
        try await off { cli in
            try cli.request(method: "PATCH", project: project, path: "wit/workitems/\(number)", body: body,
                            contentType: "application/json-patch+json")
        }
    }

    public func comment(_ body: String, on item: WorkItem) async throws {
        try await comment(body, mentions: [], on: item)
    }

    /// The Markdown goes as HTML that holds only its own formatting and the
    /// mention links; anything typed that looks like markup is escaped.
    public func comment(_ body: String, mentions: [WorkPerson], on item: WorkItem) async throws {
        let project = item.container, number = item.number
        let text = AzureJSON.text(["text": AzureCommentFormat.html(body, mentions: mentions)])
        try await off { cli in
            try cli.request(method: "POST", project: project, path: "wit/workItems/\(number)/comments",
                            query: [("format", "html")], body: text,
                            contentType: "application/json", apiVersion: "7.1-preview.4")
        }
    }

    // MARK: Boards

    static func defaultTeam(project: String, cli: AzureCLI) throws -> String {
        let found = try cli.decode(AzProject.self, project: nil, path: "projects/\(AzureCLI.encode(project))")
        guard let name = found.defaultTeam?.name else { throw AzureCLIError("\(project) has no default team.") }
        return name
    }

    /// Boards belong to a project's team, so an id carries its project:
    /// `Project|Board`, or `Project|Team|Board` when every team is listed.
    static func split(_ id: String) throws -> (project: String, rest: String) {
        guard let bar = id.firstIndex(of: "|") else { throw AzureCLIError("That is not an Azure DevOps id.") }
        return (String(id[..<bar]), String(id[id.index(after: bar)...]))
    }

    static func splitBoard(_ id: String) throws -> (project: String, team: String?, board: String) {
        let (project, rest) = try split(id)
        guard let bar = rest.firstIndex(of: "|") else { return (project, nil, rest) }
        return (project, String(rest[..<bar]), String(rest[rest.index(after: bar)...]))
    }

    /// The teams whose boards a project lists.
    func teamNames(project: String, cli: AzureCLI) throws -> [String] {
        switch teams {
        case .configured:
            return [try team ?? Self.defaultTeam(project: project, cli: cli)]
        case .all:
            let found = try cli.decode(AzList<AzProject.Team>.self, project: nil,
                                       path: "projects/\(AzureCLI.encode(project))/teams", query: [("$top", "200")]).value
            return found.compactMap(\.name).sorted()
        }
    }

    public func boards() async throws -> [WorkBoardSummary] {
        let projects = projects, all = teams == .all, mapped = onlyBoardsWithStateMappings
        let provider = self
        return await withTaskGroup(of: [WorkBoardSummary].self) { group in
            for project in projects {
                group.addTask {
                    let teamNames = (try? await off { try provider.teamNames(project: project, cli: $0) }) ?? []
                    var rows: [WorkBoardSummary] = []
                    for name in teamNames {
                        let found = (try? await off { cli in
                            try cli.decode(AzList<AzBoardSummary>.self, project: project, team: name,
                                           path: "work/boards").value
                        }) ?? []
                        for board in found {
                            if mapped {
                                let detail = try? await off { cli in
                                    try cli.decode(AzBoard.self, project: project, team: name,
                                                   path: "work/boards/\(AzureCLI.encode(board.id))")
                                }
                                guard detail?.columns?.contains(where: { !($0.stateMappings ?? [:]).isEmpty }) == true else {
                                    continue
                                }
                            }
                            var title = board.name
                            if all, teamNames.count > 1 { title = "\(name): \(title)" }
                            if projects.count > 1 { title = "\(project): \(title)" }
                            rows.append(WorkBoardSummary(id: all ? "\(project)|\(name)|\(board.id)" : "\(project)|\(board.id)",
                                                         title: title))
                        }
                    }
                    return rows
                }
            }
            var all: [WorkBoardSummary] = []
            for await rows in group { all += rows }
            return all.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    public func board(id: String) async throws -> WorkBoard {
        let (project, boardTeam, boardID) = try Self.splitBoard(id)
        let team = team, workflow = workflow, limit = boardLimit
        return try await off { cli in
            let name = try boardTeam ?? team ?? Self.defaultTeam(project: project, cli: cli)
            let board = try cli.decode(AzBoard.self, project: project, team: name,
                                       path: "work/boards/\(AzureCLI.encode(boardID))")
            guard let field = board.fields?.columnField?.referenceName else {
                throw AzureCLIError("\(board.name) has no column field.")
            }
            let types = Set((board.allowedMappings ?? [:]).values.flatMap { $0.keys })
                .union((board.columns ?? []).flatMap { ($0.stateMappings ?? [:]).keys })
            guard !types.isEmpty else { throw AzureCLIError("\(board.name) lists no work item types.") }
            // Closed items of the board's types come too: they are what its
            // outgoing column holds.
            let query = Self.boardQuery(project: project, types: types.sorted(), workflow: workflow, includeClosed: true)
            let ids = try Self.wiql(query, project: project, cli: cli, limit: limit + 1)
            let read = Array(ids.prefix(limit))
            let rows = try Self.rawItems(read, project: project, fields: Self.listFields + [field], cli: cli)
            return Self.workBoard(board, project: project, team: boardTeam, field: field, rows: rows, cli: cli,
                                  workflow: workflow, truncated: ids.count > read.count, limit: limit)
        }
    }

    /// Moves a card by setting the state its column maps to for the item's
    /// type, or the column field itself when the board keeps no mapping.
    public func move(_ card: WorkBoardCard, on board: WorkBoard, to column: WorkBoardColumn) async throws {
        guard let field = board.context[Self.fieldKey], let project = board.context[Self.projectKey],
              let number = Int(card.id) else {
            throw AzureCLIError("The board has no column field.")
        }
        guard column.acceptsDrops else { throw AzureCLIError("Cards cannot be moved into \(column.name).") }
        let body = AzureJSON.text(Self.moveOperations(card: card, board: board, column: column, field: field))
        try await off { cli in
            try cli.request(method: "PATCH", project: project, path: "wit/workitems/\(number)", body: body,
                            contentType: "application/json-patch+json")
        }
    }

    static func moveOperations(card: WorkBoardCard, board: WorkBoard, column: WorkBoardColumn,
                               field: String) -> [[String: Any]] {
        if let type = card.item?.kind, let state = board.stateMappings[type]?[column.name] {
            return [["op": "add", "path": "/fields/System.State", "value": state]]
        }
        return [["op": "add", "path": "/fields/" + field, "value": column.name]]
    }

    static let fieldKey = "columnField"
    static let projectKey = "project"
    static let teamKey = "team"

    // MARK: Queries

    public func savedQueries() async throws -> [WorkQuerySummary] {
        let projects = projects, cli = cli, roots = queryRoots
        return await withTaskGroup(of: [WorkQuerySummary].self) { group in
            for project in projects {
                group.addTask {
                    let found = try? await off { cli in
                        try Self.walkQueries(cli: cli, project: project, roots: roots)
                    }
                    return Self.flatten(found ?? []).map { Self.summary($0, project: project, cli: cli) }
                }
            }
            var found: [String: [WorkQuerySummary]] = [:]
            for await rows in group {
                if let project = rows.first?.container { found[project] = rows }
            }
            // Each project's queries in the order it keeps them.
            return projects.flatMap { found[$0] ?? [] }
        }
    }

    /// The query tree, with the text of each query. A folder deeper than one
    /// read reaches is read again from there, down to `maxQueryDepth`.
    static func walkQueries(cli: AzureCLI, project: String, roots: [String]) throws -> [AzQuery] {
        let top = try cli.decode(AzList<AzQuery>.self, project: project, path: "wit/queries",
                                 query: [("$depth", "2"), ("$expand", "wiql")]).value
        let wanted = roots.map { $0.lowercased() }
        let chosen = wanted.isEmpty ? top : top.filter { wanted.contains($0.name.lowercased()) }
        return chosen.map { deepen($0, cli: cli, project: project, depth: 0) }
    }

    static let maxQueryDepth = 8

    static func deepen(_ node: AzQuery, cli: AzureCLI, project: String, depth: Int) -> AzQuery {
        guard node.isFolder == true else { return node }
        var node = node
        if node.children == nil, node.hasChildren == true, depth < maxQueryDepth,
           let read = try? cli.decode(AzQuery.self, project: project, path: "wit/queries/\(AzureCLI.encode(node.id))",
                                      query: [("$depth", "2"), ("$expand", "wiql")]) {
            node.children = read.children
        }
        node.children = node.children?.map { deepen($0, cli: cli, project: project, depth: depth + 1) }
        return node
    }

    static func summary(_ query: AzQuery, project: String, cli: AzureCLI) -> WorkQuerySummary {
        WorkQuerySummary(id: "\(project)|\(query.id)", title: query.name, container: project, kind: query.kind,
                         folder: query.folder,
                         url: "\(cli.organization)/\(AzureCLI.encode(project))/_queries/query/\(AzureCLI.encode(query.id))/",
                         text: query.wiql)
    }

    /// The most rows one query reads.
    static let queryRowLimit = 500

    public func results(of query: WorkQuerySummary) async throws -> WorkQueryResult {
        let (project, queryID) = try Self.split(query.id)
        let workflow = workflow
        return try await off { cli in
            let result = try cli.decode(AzWiqlResult.self, project: project, path: "wit/wiql/\(AzureCLI.encode(queryID))")
            let ids = result.ids
            let read = Array(ids.prefix(Self.queryRowLimit))
            let items = try Self.read(read, project: project, fields: Self.listFields, workflow: workflow, cli: cli)
            let truncated = ids.count > read.count
            guard let links = result.links else { return WorkQueryResult(items: items, truncated: truncated) }
            let byNumber = Dictionary(items.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
            return WorkQueryResult.tree(links: links, items: byNumber, truncated: truncated)
        }
    }

    /// `<organization>/<project>/_workitems/edit/<number>`, in this
    /// provider's organization.
    public func itemReference(for url: URL) -> WorkItemReference? {
        Self.itemReference(for: url, organization: cli.organization)
    }

    static func itemReference(for url: URL, organization: String) -> WorkItemReference? {
        let address = url.absoluteString
        guard address.lowercased().hasPrefix(organization.lowercased() + "/") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let marker = parts.firstIndex(of: "_workitems"), marker >= 1, parts.count > marker + 2,
              parts[marker + 1] == "edit", let number = Int(parts[marker + 2]) else { return nil }
        return WorkItemReference(container: parts[marker - 1], number: number)
    }

    public func run(_ query: WorkQuerySummary) async throws -> [WorkItem] {
        let (project, queryID) = try Self.split(query.id)
        let workflow = workflow
        return try await off { cli in
            let result = try cli.decode(AzWiqlResult.self, project: project, path: "wit/wiql/\(AzureCLI.encode(queryID))")
            let ids = result.ids
            return try Self.read(ids, project: project, fields: Self.listFields, workflow: workflow, cli: cli)
        }
    }
}

/// A comment between the HTML the server keeps and the Markdown shown and
/// edited here. Only the formatting the body model knows is written, and all
/// text is escaped, so nothing typed can become markup.
enum AzureCommentFormat {
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func anchor(for person: WorkPerson) -> String {
        guard let key = person.key else { return escape("@" + person.display) }
        return "<a href=\"#\" data-vss-mention=\"version:2.0,\(escape(key))\">\(escape("@" + person.display))</a>"
    }

    static func html(_ markdown: String, mentions: [WorkPerson]) -> String {
        // A mention is held as a character no one types while the text is
        // escaped, so its link cannot be forged by what surrounds it.
        func mark(_ index: Int) -> String { "\u{F8F0}\(index)\u{F8F1}" }
        var left = Set(mentions.indices)
        let body = RichBody.comment(markdown.filter { $0 != "\u{F8F0}" && $0 != "\u{F8F1}" }).mapText { text in
            var text = text
            for index in left.sorted(by: { mentions[$0].display.count > mentions[$1].display.count }) {
                guard let range = text.range(of: "@" + mentions[index].display) else { continue }
                text.replaceSubrange(range, with: mark(index))
                left.remove(index)
            }
            return text
        }
        var html = body.html
        for (index, person) in mentions.enumerated() { html = html.replacingOccurrences(of: mark(index), with: anchor(for: person)) }
        return html
    }

    /// The people a comment's HTML mentions, with the ids that link them.
    static func mentions(in html: String) -> [WorkPerson] {
        guard let regex = try? NSRegularExpression(
            pattern: #"<a\b[^>]*data-vss-mention="version:[0-9.]+,([^"]+)"[^>]*>@?([^<]*)</a>"#, options: .caseInsensitive) else { return [] }
        let string = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: string.length)).map { match in
            let name = RichBody.fallbackPlainText(string.substring(with: match.range(at: 2)))
            return WorkPerson(id: name, name: name, key: RichBody.fallbackPlainText(string.substring(with: match.range(at: 1))))
        }
    }

    static func markdown(_ html: String) -> String {
        RichBody.parse(html, webRoot: nil)?.markdown ?? AzureProjectsProvider.plainText(html)
    }
}

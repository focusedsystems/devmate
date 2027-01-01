import DevMateCore
import Foundation

struct AzProject: Decodable {
    struct Team: Decodable { var name: String? }
    var defaultTeam: Team?
}

struct AzTag: Decodable { var name: String }

struct AzTeamMember: Decodable {
    var identity: AzIdentity?
}

struct AzComments: Decodable {
    struct Reaction: Decodable {
        var type: String
        var count: Int?
        var isCurrentUserEngaged: Bool?
    }

    struct Comment: Decodable {
        var id: Int
        var text: String?
        var createdBy: AzIdentity?
        var createdDate: Date?
        var reactions: [Reaction]?
    }

    var comments: [Comment]
}

struct AzClassificationNode: Decodable {
    struct Attributes: Decodable {
        var finishDate: Date?
    }

    var name: String
    var path: String?
    var attributes: Attributes?
    var children: [AzClassificationNode]?
}

struct AzWorkItemType: Decodable {
    struct State: Decodable {
        var name: String
        var category: String?

        var isClosed: Bool {
            ["completed", "resolved", "removed"].contains((category ?? "").lowercased())
        }
    }

    var name: String
    var isDisabled: Bool?
}

struct AzGitRepo: Decodable {
    struct Project: Decodable { var id: String? }
    var id: String
    var name: String
    var defaultBranch: String?
    var project: Project?
}

struct AzBoardSummary: Decodable {
    var id: String
    var name: String
}

struct AzBoard: Decodable {
    struct Column: Decodable {
        var id: String?
        var name: String
        var columnType: String?
        var stateMappings: [String: String]?
    }

    struct Fields: Decodable {
        struct Field: Decodable { var referenceName: String? }
        var columnField: Field?
    }

    var id: String
    var name: String
    var columns: [Column]?
    var fields: Fields?
    var allowedMappings: [String: [String: [String]]]?
}

struct AzQuery: Decodable {
    var id: String
    var name: String
    var path: String?
    var isFolder: Bool?
    var queryType: String?
    var wiql: String?
    var hasChildren: Bool?
    var children: [AzQuery]?

    var kind: WorkQueryKind {
        switch queryType?.lowercased() {
        case "tree": return .tree
        case "onehop": return .oneHop
        default: return .flat
        }
    }

    /// The folders above it, such as "Shared Queries/Team".
    var folder: String? {
        guard let path, let slash = path.lastIndex(of: "/") else { return nil }
        let folder = String(path[..<slash])
        return folder.isEmpty ? nil : folder
    }
}

struct AzWiqlResult: Decodable {
    struct Ref: Decodable { var id: Int }
    struct Relation: Decodable {
        var source: Ref?
        var target: Ref?
    }
    var workItems: [Ref]?
    var workItemRelations: [Relation]?

    /// A flat query lists items; a tree query lists links between them.
    var ids: [Int] {
        var seen = Set<Int>()
        let all = (workItems ?? []).map(\.id) + (workItemRelations ?? []).compactMap { $0.target?.id }
        return all.filter { seen.insert($0).inserted }
    }

    /// The links of a tree or one-hop query, or nil for a flat one.
    var links: [(source: Int?, target: Int)]? {
        guard let relations = workItemRelations, workItems?.isEmpty ?? true else { return nil }
        return relations.compactMap { relation in relation.target.map { (relation.source?.id, $0.id) } }
    }
}

/// A field's value: text, a number, a person, or something this reader ignores.
enum AzValue: Decodable {
    case text(String)
    case number(Double)
    case person(AzIdentity)
    case other

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) { self = .text(text) }
        else if let number = try? container.decode(Double.self) { self = .number(number) }
        else if let person = try? container.decode(AzIdentity.self) { self = .person(person) }
        else { self = .other }
    }
}

struct AzRelation: Decodable {
    struct Attributes: Decodable {
        var name: String?
        var comment: String?
        var resourceSize: Int?
    }

    var rel: String?
    var url: String?
    var attributes: Attributes?
}

struct AzWorkItem: Decodable {
    var id: Int
    var rev: Int?
    var fields: [String: AzValue]
    /// How each long text field is kept: `markdown` or `html`.
    var multilineFieldsFormat: [String: String]?
    var relations: [AzRelation]?

    func isMarkdown(_ name: String) -> Bool { multilineFieldsFormat?[name]?.lowercased() == "markdown" }

    /// A long text field as Markdown, whichever way it is kept.
    func markdown(_ name: String) -> String? {
        text(name).map { text in
            if isMarkdown(name) { return text }
            // Text with no markup in an HTML field keeps its lines, which
            // HTML would run together.
            let isPlain = text.range(of: "</?[a-zA-Z][^>]*>", options: .regularExpression) == nil
            return AzureCommentFormat.markdown(isPlain ? text.replacingScalars(["\n": "<br>"]) : text)
        }
    }

    func number(_ name: String) -> Double? {
        if case .number(let value)? = fields[name] { return value }
        return nil
    }

    func text(_ name: String) -> String? {
        if case .text(let value)? = fields[name] { return value }
        return nil
    }

    func person(_ name: String) -> AzIdentity? {
        if case .person(let value)? = fields[name] { return value }
        return nil
    }

    func date(_ name: String) -> Date? { text(name).flatMap(AzureJSON.parseDate) }
}

/// How the generic field keys map onto Azure DevOps' own field names.
enum AzField {
    static let map: [String: String] = [
        WorkFieldKey.state: "System.State", WorkFieldKey.reason: "System.Reason",
        WorkFieldKey.kind: "System.WorkItemType", WorkFieldKey.priority: "Microsoft.VSTS.Common.Priority",
        WorkFieldKey.area: "System.AreaPath", WorkFieldKey.iteration: "System.IterationPath",
        WorkFieldKey.dueDate: "Microsoft.VSTS.Scheduling.DueDate",
        WorkFieldKey.effortOriginal: "Microsoft.VSTS.Scheduling.OriginalEstimate",
        WorkFieldKey.effortRemaining: "Microsoft.VSTS.Scheduling.RemainingWork",
        WorkFieldKey.effortCompleted: "Microsoft.VSTS.Scheduling.CompletedWork",
        WorkFieldKey.reproSteps: "Microsoft.VSTS.TCM.ReproSteps",
        WorkFieldKey.acceptanceCriteria: "Microsoft.VSTS.Common.AcceptanceCriteria",
    ]

    static let markdown: Set<String> = ["System.Description", "Microsoft.VSTS.TCM.ReproSteps",
                                        "Microsoft.VSTS.Common.AcceptanceCriteria"]
    static let numbers: Set<String> = ["Microsoft.VSTS.Common.Priority", "Microsoft.VSTS.Scheduling.OriginalEstimate",
                                       "Microsoft.VSTS.Scheduling.RemainingWork",
                                       "Microsoft.VSTS.Scheduling.CompletedWork"]

    static func name(for key: String) -> String? { map[key] ?? (key.contains(".") ? key : nil) }
}

extension AzureProjectsProvider {
    static let listFields = ["System.Id", "System.Title", "System.State", "System.WorkItemType", "System.AssignedTo",
                             "System.Tags", "System.IterationPath", "System.CreatedDate", "System.ChangedDate",
                             "System.CreatedBy", "System.TeamProject", "Microsoft.VSTS.Common.ClosedDate",
                             "System.AreaPath", "Microsoft.VSTS.Common.Priority", "Microsoft.VSTS.Scheduling.DueDate",
                             "System.BoardColumn", "System.ChangedBy", "Microsoft.VSTS.Common.StateChangeDate",
                             "Microsoft.VSTS.Common.ResolvedDate", "Microsoft.VSTS.Common.ClosedBy", "System.Parent",
                             "System.Reason", "System.Description"]

    /// How much of a description a list read keeps for the search to match.
    static let searchTextLength = 400

    static func quoted(_ text: String) -> String { "'" + text.doublingSingleQuotes + "'" }

    static func itemsQuery(project: String) -> String {
        "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = \(quoted(project)) "
            + "AND [System.State] <> 'Removed' ORDER BY [System.ChangedDate] DESC"
    }

    static func itemsQuery(project: String, includeClosed: Bool, workflow: AzureWorkflow) -> String {
        guard !includeClosed else { return itemsQuery(project: project) }
        return "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = \(quoted(project)) "
            + "AND [System.State] NOT IN (\(closedList(workflow))) ORDER BY [System.ChangedDate] DESC"
    }

    static func titleCase(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    static func closedList(_ workflow: AzureWorkflow) -> String {
        workflow.closedStates.map { quoted(titleCase($0)) }.sorted().joined(separator: ", ")
    }

    /// A board's items: those of the board's types, closed ones too unless
    /// `includeClosed` is off. Removed items never show.
    static func boardQuery(project: String, types: [String], workflow: AzureWorkflow,
                           includeClosed: Bool = false) -> String {
        var query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = \(quoted(project)) "
            + "AND [System.WorkItemType] IN (\(types.map(quoted).joined(separator: ", "))) "
        query += includeClosed ? "AND [System.State] <> 'Removed' "
            : "AND [System.State] NOT IN (\(closedList(workflow))) "
        return query + "ORDER BY [System.ChangedDate] DESC"
    }

    /// One query over the whole organisation, newest change first.
    static func orgQuery(projects: [String], includeClosed: Bool, workflow: AzureWorkflow) -> String {
        var query = "SELECT [System.Id] FROM WorkItems WHERE [System.State] <> 'Removed' "
        if !projects.isEmpty { query += "AND [System.TeamProject] IN (\(projects.map(quoted).joined(separator: ", "))) " }
        if !includeClosed { query += "AND [System.State] NOT IN (\(closedList(workflow))) " }
        return query + "ORDER BY [System.ChangedDate] DESC"
    }

    /// What is assigned to the signed-in person and not finished.
    static func assignedQuery(workflow: AzureWorkflow) -> String {
        "SELECT [System.Id] FROM WorkItems WHERE [System.AssignedTo] = @Me AND [System.State] <> 'Removed' "
            + "AND [System.State] NOT IN (\(closedList(workflow))) ORDER BY [System.ChangedDate] DESC"
    }

    /// The most items one request for their fields takes.
    static let pageSize = 200
    /// How many of those requests are out at once.
    static let readsAtOnce = 4
    /// The most ids one query returns. A longer list is read on by id.
    static let queryLimit = 20_000

    static func wiql(_ query: String, project: String?, cli: AzureCLI, limit: Int) throws -> [Int] {
        try cli.decode(AzWiqlResult.self, project: project, path: "wit/wiql", query: [("$top", "\(limit)")],
                       method: "POST", body: AzureJSON.text(["query": query]), contentType: "application/json").ids
    }

    /// Every id a query finds, however many there are.
    static func allIDs(_ query: String, project: String?, cli: AzureCLI) throws -> [Int] {
        try allIDs(query, limit: queryLimit) { try wiql($0, project: project, cli: cli, limit: queryLimit) }
    }

    /// The query's own order for as many as one answer holds. A full answer
    /// may have left some out, so the list is then read again in id order,
    /// each time from where the last answer ended.
    static func allIDs(_ query: String, limit: Int, read: (String) throws -> [Int]) throws -> [Int] {
        var ids = try read(query)
        guard ids.count >= limit, let order = query.range(of: " ORDER BY ", options: .backwards) else { return ids }
        var seen = Set(ids), last = 0
        while true {
            let page = try read("\(query[..<order.lowerBound]) AND [System.Id] > \(last) ORDER BY [System.Id]")
            ids += page.filter { seen.insert($0).inserted }
            guard page.count >= limit, let end = page.last, end > last else { return ids }
            last = end
        }
    }

    static func rawItems(_ ids: [Int], project: String?, fields: [String], cli: AzureCLI) throws -> [AzWorkItem] {
        var rows: [AzWorkItem] = []
        for start in stride(from: 0, to: ids.count, by: 200) {
            let chunk = ids[start..<min(start + 200, ids.count)]
            rows += try cli.decode(AzList<AzWorkItem>.self, project: project, path: "wit/workitems",
                                   query: [("ids", chunk.map(String.init).joined(separator: ",")),
                                           ("fields", fields.joined(separator: ",")), ("errorPolicy", "omit")]).value
        }
        let order = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        return rows.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
    }

    static func read(_ ids: [Int], project: String?, fields: [String], workflow: AzureWorkflow, cli: AzureCLI) throws -> [WorkItem] {
        try rawItems(ids, project: project, fields: fields, cli: cli).map {
            workItem($0, workflow: workflow, cli: cli, project: project ?? "", full: false)
        }
    }

    // MARK: Mapping

    static func person(_ identity: AzIdentity) -> WorkPerson {
        WorkPerson(id: identity.uniqueName ?? identity.displayName ?? identity.id ?? "", name: identity.displayName,
                   key: identity.id)
    }

    static func workItem(_ raw: AzWorkItem, workflow: AzureWorkflow, cli: AzureCLI, project: String,
                         full: Bool = true) -> WorkItem {
        let state = raw.text("System.State") ?? "New"
        let open = !workflow.isClosed(state)
        let tags = (raw.text("System.Tags") ?? "").split(separator: ";").map {
            WorkTag(name: $0.trimmingCharacters(in: .whitespaces))
        }.filter { !$0.name.isEmpty }
        let plan = raw.text("System.IterationPath").map { path in
            WorkPlan(id: path, title: path.split(separator: "\\").last.map(String.init) ?? path)
        }
        let container = raw.text("System.TeamProject") ?? project
        var extra: [String: String] = [:]
        for key in [WorkFieldKey.reason, WorkFieldKey.effortOriginal, WorkFieldKey.effortRemaining,
                    WorkFieldKey.effortCompleted] {
            guard let name = AzField.map[key] else { continue }
            if let number = raw.number(name) { extra[key] = number == number.rounded() ? String(Int(number)) : String(number) }
            else if let text = raw.text(name), !text.isEmpty { extra[key] = text }
        }
        for key in [WorkFieldKey.reproSteps, WorkFieldKey.acceptanceCriteria] {
            if let name = AzField.map[key], let text = raw.markdown(name), !text.isEmpty { extra[key] = text }
        }
        let description = raw.text("System.Description")
        let fullRead = full
        var item = WorkItem(container: container, number: raw.id, title: raw.text("System.Title") ?? "", isOpen: open,
                        stateName: state, resolution: open ? nil : .completed,
                        author: raw.person("System.CreatedBy").map(person), tags: tags,
                        people: raw.person("System.AssignedTo").map { [person($0)] } ?? [], plan: plan,
                        createdAt: raw.date("System.CreatedDate"), updatedAt: raw.date("System.ChangedDate"),
                        closedAt: raw.date("Microsoft.VSTS.Common.ClosedDate"),
                        url: "\(cli.organization)/\(AzureCLI.encode(container))/_workitems/edit/\(raw.id)",
                        body: fullRead ? raw.markdown("System.Description") : nil, kind: raw.text("System.WorkItemType"),
                        area: raw.text("System.AreaPath"), priority: raw.number("Microsoft.VSTS.Common.Priority").map(Int.init),
                        dueDate: raw.date("Microsoft.VSTS.Scheduling.DueDate"),
                        boardColumn: raw.text("System.BoardColumn"), changedBy: raw.person("System.ChangedBy").map(person),
                        stateChangedAt: raw.date("Microsoft.VSTS.Common.StateChangeDate"),
                        resolvedAt: raw.date("Microsoft.VSTS.Common.ResolvedDate"),
                        closedBy: raw.person("Microsoft.VSTS.Common.ClosedBy").map(person),
                        parentNumber: raw.number("System.Parent").map(Int.init), fields: extra.isEmpty ? nil : extra,
                        bodyHTML: fullRead && !raw.isMarkdown("System.Description") ? description : nil,
                        searchText: description.map { String(plainText($0).prefix(searchTextLength)) })
        if fullRead { item.revision = raw.rev }
        return item
    }

    /// An iteration path is the node's path without the `Iteration` level
    /// that Azure DevOps inserts in a classification path.
    static func iterationPath(_ path: String) -> String {
        var parts = path.split(separator: "\\").map(String.init)
        if parts.count >= 2, parts[1].lowercased() == "iteration" { parts.remove(at: 1) }
        return parts.joined(separator: "\\")
    }

    static func plans(from root: AzClassificationNode) -> [WorkPlan] {
        func walk(_ node: AzClassificationNode) -> [WorkPlan] {
            let own = node.path.map { [WorkPlan(id: iterationPath($0), title: node.name, dueOn: node.attributes?.finishDate)] } ?? []
            return own + (node.children ?? []).flatMap(walk)
        }
        return (root.children ?? []).flatMap(walk)
    }

    static func areaPaths(from root: AzClassificationNode) -> [String] {
        func walk(_ node: AzClassificationNode, _ prefix: String) -> [String] {
            let path = prefix.isEmpty ? node.name : prefix + "\\" + node.name
            return [path] + (node.children ?? []).flatMap { walk($0, path) }
        }
        return walk(root, "")
    }

    static func flatten(_ nodes: [AzQuery]) -> [AzQuery] {
        nodes.flatMap { $0.isFolder == true ? flatten($0.children ?? []) : [$0] }
    }

    static func columnKind(_ type: String?) -> WorkBoardColumn.Kind? {
        switch type?.lowercased() {
        case "incoming": return .incoming
        case "inprogress": return .inProgress
        case "outgoing": return .outgoing
        default: return nil
        }
    }

    static func workBoard(_ board: AzBoard, project: String, team: String? = nil, field: String, rows: [AzWorkItem],
                          cli: AzureCLI, workflow: AzureWorkflow = AzureWorkflow(), truncated: Bool = false,
                          limit: Int? = nil) -> WorkBoard {
        let names = (board.columns ?? []).map(\.name)
        let columns = (board.columns ?? []).map { WorkBoardColumn(id: $0.name, name: $0.name, kind: columnKind($0.columnType)) }
        var mappings: [String: [String: String]] = [:]
        for column in board.columns ?? [] {
            for (type, state) in column.stateMappings ?? [:] { mappings[type, default: [:]][column.name] = state }
        }
        let cards = rows.map { row -> WorkBoardCard in
            let column = row.text(field).flatMap { names.contains($0) ? $0 : nil } ?? names.first ?? ""
            let item = workItem(row, workflow: workflow, cli: cli, project: project)
            return WorkBoardCard(id: "\(row.id)", title: row.text("System.Title") ?? "", columnID: column,
                                 itemID: "\(project)#\(row.id)", container: project,
                                 subtitle: "\(row.text("System.WorkItemType") ?? "") \(row.id)",
                                 url: "\(cli.organization)/\(AzureCLI.encode(project))/_workitems/edit/\(row.id)",
                                 item: item)
        }
        let id = team.map { "\(project)|\($0)|\(board.id)" } ?? "\(project)|\(board.id)"
        var context = [fieldKey: field, projectKey: project]
        if let team { context[teamKey] = team }
        return WorkBoard(id: id, title: board.name, columns: columns, cards: cards, context: context,
                         truncated: truncated, limit: limit, stateMappings: mappings)
    }

    // MARK: Changes

    static func tagText(_ names: [String]) -> String { names.joined(separator: "; ") }

    /// The operations that write one generic field, or nil for a key this
    /// provider cannot name.
    static func fieldOperations(_ key: String, _ value: String) -> [[String: Any]]? {
        guard let name = AzField.name(for: key) else { return nil }
        if value.isEmpty { return [["op": "add", "path": "/fields/" + name, "value": NSNull()]] }
        var operations: [[String: Any]] = []
        if AzField.markdown.contains(name) {
            operations.append(["op": "add", "path": "/multilineFieldsFormat/" + name, "value": "Markdown"])
        }
        let typed: Any
        if AzField.numbers.contains(name), let number = Double(value) {
            if number == number.rounded() { typed = Int(number) } else { typed = number }
        } else if key == WorkFieldKey.dueDate, let date = WorkFieldKey.parseDate(value) {
            typed = WorkFieldKey.format(date)
        } else {
            typed = value
        }
        operations.append(["op": "add", "path": "/fields/" + name, "value": typed])
        return operations
    }

    static func createOperations(_ draft: WorkItemDraft) -> [[String: Any]] {
        var operations: [[String: Any]] = [["op": "add", "path": "/fields/System.Title", "value": draft.title]]
        if !draft.body.isEmpty {
            operations.append(["op": "add", "path": "/multilineFieldsFormat/System.Description", "value": "Markdown"])
            operations.append(["op": "add", "path": "/fields/System.Description", "value": draft.body])
        }
        if !draft.tags.isEmpty { operations.append(["op": "add", "path": "/fields/System.Tags", "value": tagText(draft.tags)]) }
        if let person = draft.people.first { operations.append(["op": "add", "path": "/fields/System.AssignedTo", "value": person]) }
        if let plan = draft.plan { operations.append(["op": "add", "path": "/fields/System.IterationPath", "value": plan]) }
        if let priority = draft.priority { operations += fieldOperations(WorkFieldKey.priority, String(priority)) ?? [] }
        if let area = draft.area, !area.isEmpty { operations += fieldOperations(WorkFieldKey.area, area) ?? [] }
        if let status = draft.status, !status.isEmpty { operations += fieldOperations(WorkFieldKey.state, status) ?? [] }
        for (key, value) in draft.fields.sorted(by: { $0.key < $1.key }) where !value.isEmpty {
            operations += fieldOperations(key, value) ?? []
        }
        return operations
    }

    static func changeOperations(_ change: WorkItemChange, current item: WorkItem, workflow: AzureWorkflow) -> [[String: Any]] {
        var operations: [[String: Any]] = []
        func set(_ field: String, _ value: String) {
            operations.append(["op": "add", "path": "/fields/" + field, "value": value])
        }
        if let title = change.title { set("System.Title", title) }
        if let body = change.body {
            operations.append(["op": "add", "path": "/multilineFieldsFormat/System.Description", "value": "Markdown"])
            set("System.Description", body)
        }
        if !change.addTags.isEmpty || !change.removeTags.isEmpty {
            var names = item.tags.map(\.name).filter { !change.removeTags.contains($0) }
            for name in change.addTags where !names.contains(name) { names.append(name) }
            set("System.Tags", tagText(names))
        }
        // An item has one assignee: adding replaces, removing the current one clears.
        if let person = change.addPeople.first {
            set("System.AssignedTo", person)
        } else if item.people.contains(where: { change.removePeople.contains($0.id) }) {
            set("System.AssignedTo", "")
        }
        switch change.plan {
        case .set(let path): set("System.IterationPath", path)
        case .remove, nil: break
        }
        // A named state wins over close and reopen, which only pick the
        // process's default one.
        if change.setFields[WorkFieldKey.state] == nil {
            switch change.state {
            case .close: set("System.State", workflow.closedState)
            case .reopen: set("System.State", workflow.reopenState)
            case nil: break
            }
        }
        for (key, value) in change.setFields.sorted(by: { $0.key < $1.key }) {
            operations += fieldOperations(key, value) ?? []
        }
        // The server applies nothing when the item has moved past this version.
        if let revision = change.ifRevision, !operations.isEmpty {
            operations.insert(["op": "test", "path": "/rev", "value": revision], at: 0)
        }
        return operations
    }

    /// Whether a change was refused because its `/rev` test did not match.
    static func isRevisionRefusal(_ message: String) -> Bool {
        message.contains("VS403351") || message.contains("changed by someone else") || message.contains("/rev")
    }

    // MARK: Text

    /// Azure DevOps keeps descriptions and comments as HTML. Lines, lists and
    /// links survive as text; everything else is dropped.
    static func plainText(_ html: String) -> String {
        var text = html
        for (pattern, replacement) in [("<br\\s*/?>", "\n"), ("</(p|div|h[1-6]|tr)>", "\n"), ("<li[^>]*>", "- "),
                                       ("</li>", "\n")] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
        }
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                                    ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

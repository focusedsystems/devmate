import DevMateCore
import Foundation
import Testing
@testable import DevMateAzure

@Suite struct AzureProjectsGapsTests {
    let cli = AzureCLI(organization: "https://devops.example.com/example", executable: nil)
    let workflow = AzureWorkflow()

    @Test func mapsTheExtraFields() throws {
        let json = """
        {"id":7,"fields":{"System.Title":"T","System.State":"Active","System.TeamProject":"Widgets",
        "System.AreaPath":"Widgets\\\\Web","Microsoft.VSTS.Common.Priority":2,"System.Parent":3,
        "Microsoft.VSTS.Scheduling.DueDate":"2026-03-04T00:00:00Z","System.BoardColumn":"Doing",
        "System.ChangedBy":{"displayName":"Example User","uniqueName":"user@example.com","id":"abc"},
        "Microsoft.VSTS.Scheduling.RemainingWork":3.5,"System.Reason":"Work started",
        "Microsoft.VSTS.TCM.ReproSteps":"<div>Open it</div>","System.WorkItemType":"Bug",
        "System.Description":"<p>Long text</p>"}}
        """
        let raw = try AzureJSON.decode(AzWorkItem.self, from: json)
        let list = AzureProjectsProvider.workItem(raw, workflow: workflow, cli: cli, project: "Widgets", full: false)
        #expect(list.area == "Widgets\\Web")
        #expect(list.priority == 2)
        #expect(list.parentNumber == 3)
        #expect(list.dueDate != nil)
        #expect(list.boardColumn == "Doing")
        #expect(list.changedBy?.key == "abc")
        #expect(list.fields?[WorkFieldKey.effortRemaining] == "3.5")
        #expect(list.fields?[WorkFieldKey.reason] == "Work started")
        #expect(list.fields?[WorkFieldKey.reproSteps] == "Open it")
        #expect(list.body == nil)
        #expect(list.searchText == "Long text")
        let full = AzureProjectsProvider.workItem(raw, workflow: workflow, cli: cli, project: "Widgets")
        #expect(full.body == "Long text")
        #expect(full.bodyHTML == "<p>Long text</p>")
    }

    @Test func fieldChangesBecomeOperations() {
        let item = WorkItem(container: "Widgets", number: 1, title: "t")
        let change = WorkItemChange(setFields: [
            WorkFieldKey.state: "Done", WorkFieldKey.priority: "2", WorkFieldKey.dueDate: "2026-03-04",
            WorkFieldKey.area: "", WorkFieldKey.reproSteps: "Steps", WorkFieldKey.effortRemaining: "4.5",
        ])
        let operations = AzureProjectsProvider.changeOperations(change, current: item, workflow: workflow)
        func op(_ path: String) -> [String: Any]? { operations.first { $0["path"] as? String == path } }
        #expect(op("/fields/System.State")?["value"] as? String == "Done")
        #expect(op("/fields/Microsoft.VSTS.Common.Priority")?["value"] as? Int == 2)
        #expect(op("/fields/Microsoft.VSTS.Scheduling.DueDate")?["value"] as? String == "2026-03-04")
        #expect(op("/fields/System.AreaPath")?["value"] is NSNull)
        #expect(op("/multilineFieldsFormat/Microsoft.VSTS.TCM.ReproSteps")?["value"] as? String == "Markdown")
        #expect(op("/fields/Microsoft.VSTS.Scheduling.RemainingWork")?["value"] as? Double == 4.5)
        let named = AzureProjectsProvider.changeOperations(
            WorkItemChange(state: .close(nil), setFields: [WorkFieldKey.state: "Resolved"]), current: item, workflow: workflow)
        #expect(named.filter { $0["path"] as? String == "/fields/System.State" }.count == 1)
        #expect(named.first { $0["path"] as? String == "/fields/System.State" }?["value"] as? String == "Resolved")
    }

    @Test func aDraftCarriesTypePriorityAndAreaAsMarkdown() {
        let draft = WorkItemDraft(container: "Widgets", title: "New", body: "Text", kind: "Bug", priority: 1,
                                  area: "Widgets\\Web", fields: [WorkFieldKey.reproSteps: "Steps"])
        let paths = AzureProjectsProvider.createOperations(draft).compactMap { $0["path"] as? String }
        #expect(paths.contains("/multilineFieldsFormat/System.Description"))
        #expect(paths.contains("/fields/Microsoft.VSTS.Common.Priority"))
        #expect(paths.contains("/fields/System.AreaPath"))
        #expect(paths.contains("/fields/Microsoft.VSTS.TCM.ReproSteps"))
    }

    @Test func queriesForAssignedAndOrgWideReads() {
        let assigned = AzureProjectsProvider.assignedQuery(workflow: workflow)
        #expect(assigned.contains("@Me"))
        #expect(assigned.contains("NOT IN ("))
        let org = AzureProjectsProvider.orgQuery(projects: ["One", "Two's"], includeClosed: true, workflow: workflow)
        #expect(org.contains("IN ('One', 'Two''s')"))
        #expect(!org.contains("NOT IN"))
        #expect(AzureProjectsProvider.orgQuery(projects: [], includeClosed: false, workflow: workflow).contains("NOT IN"))
        let board = AzureProjectsProvider.boardQuery(project: "Widgets", types: ["Bug"], workflow: workflow, includeClosed: true)
        #expect(!board.contains("NOT IN"))
        #expect(board.contains("<> 'Removed'"))
    }

    @Test func boardCardsKeepColumnKindsMappingsAndTheItem() throws {
        let board = try AzureJSON.decode(AzBoard.self, from: """
        {"id":"b1","name":"Stories","columns":[
        {"name":"New","columnType":"incoming","stateMappings":{"Bug":"New"}},
        {"name":"Doing","columnType":"inProgress","stateMappings":{"Bug":"Active"}},
        {"name":"Done","columnType":"outgoing","stateMappings":{"Bug":"Closed"}}],
        "fields":{"columnField":{"referenceName":"Example.Kanban.Column"}}}
        """)
        let rows = try AzureJSON.decode(AzList<AzWorkItem>.self, from: """
        {"value":[{"id":1,"fields":{"System.Title":"One","Example.Kanban.Column":"Done","System.State":"Closed","System.WorkItemType":"Bug"}}]}
        """).value
        let result = AzureProjectsProvider.workBoard(board, project: "Widgets", team: "Core", field: "Example.Kanban.Column",
                                                     rows: rows, cli: cli, truncated: true, limit: 2000)
        #expect(result.id == "Widgets|Core|b1")
        #expect(result.columns.map(\.kind) == [.incoming, .inProgress, .outgoing])
        #expect(result.stateMappings["Bug"]?["Doing"] == "Active")
        #expect(result.truncated && result.limit == 2000)
        let card = result.cards[0]
        #expect(card.item?.isOpen == false)
        let split = try AzureProjectsProvider.splitBoard(result.id)
        #expect(split.project == "Widgets" && split.team == "Core" && split.board == "b1")
        let plain = try AzureProjectsProvider.splitBoard("Widgets|b1")
        #expect(plain.team == nil && plain.board == "b1")
        let doing = result.columns[1]
        let moved = AzureProjectsProvider.moveOperations(card: card, board: result, column: doing, field: "Example.Kanban.Column")
        #expect(moved.first?["path"] as? String == "/fields/System.State")
        #expect(moved.first?["value"] as? String == "Active")
        var bare = result
        bare.stateMappings = [:]
        let fallback = AzureProjectsProvider.moveOperations(card: card, board: bare, column: doing, field: "Example.Kanban.Column")
        #expect(fallback.first?["path"] as? String == "/fields/Example.Kanban.Column")
    }

    @Test func relationsMapToKinds() {
        #expect(AzureProjectsProvider.relationKind("System.LinkTypes.Hierarchy-Reverse") == .parent)
        #expect(AzureProjectsProvider.relationKind("System.LinkTypes.Hierarchy-Forward") == .child)
        #expect(AzureProjectsProvider.relationKind("System.LinkTypes.Related") == .related)
        #expect(AzureProjectsProvider.relationKind("System.LinkTypes.Dependency-Reverse") == .predecessor)
        #expect(AzureProjectsProvider.relationKind("System.LinkTypes.Dependency-Forward") == .successor)
        #expect(AzureProjectsProvider.relationKind("System.LinkTypes.Duplicate-Forward") == .other)
        #expect(AzureProjectsProvider.relationKind("ArtifactLink") == nil)
        #expect(AzureProjectsProvider.number(inItemURL: "https://devops.example.com/example/_apis/wit/workItems/42") == 42)
    }

    @Test func artifactLinksParseAndRebuild() {
        let branch = "vstfs:///Git/Ref/proj-id%2Frepo-id%2FGBfeature%252Fone"
        let parsed = AzureProjectsProvider.artifact(branch)
        #expect(parsed?.kind == .branch && parsed?.repo == "repo-id")
        let commit = AzureProjectsProvider.artifact("vstfs:///Git/Commit/p%2Fr%2Fabc123")
        #expect(commit?.kind == .commit && commit?.rest == "abc123")
        let pull = AzureProjectsProvider.artifact("vstfs:///Git/PullRequestId/p%2Fr%2F12")
        #expect(pull?.kind == .pullRequest && pull?.rest == "12")
        #expect(AzureProjectsProvider.artifact("vstfs:///Other/x") == nil)
        #expect(AzureProjectsProvider.artifactURL(kind: .commit, project: "p", repo: "r", rest: "abc") == "vstfs:///Git/Commit/p%2Fr%2Fabc")
        #expect(AzureProjectsProvider.artifactURL(kind: .branch, project: "p", repo: "r", rest: "a/b")?.hasSuffix("GBa%2Fb") == true)
        #expect(AzureProjectsProvider.prState("completed") == "MERGED")
    }

    @Test func schemaFollowsTheItemsType() {
        func keys(_ kind: String, fields: [String: String]? = nil) -> [String] {
            var item = WorkItem(container: "Widgets", number: 1, title: "t", stateName: "Active", kind: kind)
            item.fields = fields
            return AzureProjectsProvider.schema(for: item, states: ["New", "Active"], kinds: ["Bug", "Task"],
                                                areas: ["Widgets"], iterations: ["Widgets\\S1"]).map(\.key)
        }
        #expect(keys("Task").contains(WorkFieldKey.effortRemaining))
        #expect(!keys("Task").contains(WorkFieldKey.reproSteps))
        #expect(keys("Bug").contains(WorkFieldKey.reproSteps))
        #expect(!keys("Bug").contains(WorkFieldKey.acceptanceCriteria))
        #expect(keys("User Story").contains(WorkFieldKey.acceptanceCriteria))
        let state = AzureProjectsProvider.schema(for: WorkItem(container: "W", number: 1, title: "t", stateName: "Odd", kind: "Task"),
                                                 states: ["New"], kinds: [], areas: [], iterations: []).first
        #expect(state?.options == ["New", "Odd"])
    }

    @Test func aMentionInTheBoxIsPlainText() {
        let provider = AzureProjectsProvider(cli: cli, projects: ["Widgets"])
        #expect(provider.mention(WorkPerson(id: "user@example.com", name: "Example User", key: "abc-123")) == "@Example User")
        #expect(provider.mention(WorkPerson(id: "user@example.com")) == "@user@example.com")
    }

    @Test func advertisesTheNewFeatures() {
        let provider = AzureProjectsProvider(cli: cli, projects: ["Widgets"])
        #expect(provider.features.contains([.assignedItems, .orgWideList, .fields, .relations, .attachments, .codeLinks, .delete,
                                            .commentEditing, .reactions, .branches]))
    }

    @Test func aTokenSourceIsOptional() {
        #expect(cli.tokenProvider == nil)
        let signed = AzureCLI(organization: "https://devops.example.com/example", executable: nil, tokenProvider: { "token" })
        #expect(signed.tokenProvider != nil)
        #expect(AzureCLI.message(in: #"{"message":"No access"}"#) == "No access")
    }

    @Test func commentsKeepTheirHTMLAndReactions() throws {
        let comments = try AzureJSON.decode(AzComments.self, from: """
        {"comments":[{"id":5,"text":"<div>Hi</div>","createdBy":{"displayName":"A","uniqueName":"a@example.com"},
        "reactions":[{"type":"like","count":2,"isCurrentUserEngaged":true},{"type":"heart","count":0}]}]}
        """)
        #expect(comments.comments[0].reactions?.count == 2)
        #expect(comments.comments[0].reactions?.first?.isCurrentUserEngaged == true)
    }
}

@Suite struct AzureTokenOriginTests {
    let cli = AzureCLI(organization: "https://devops.example.com/example", executable: nil, tokenProvider: { "token" })

    func signed(_ address: String) async throws -> String? {
        let provider = AzureProjectsProvider(cli: cli, projects: ["Widgets"])
        return try await provider.authorize(URLRequest(url: URL(string: address)!)).value(forHTTPHeaderField: "Authorization")
    }

    @Test func tokenGoesOnlyToTheExactHttpsOrigin() async throws {
        #expect(try await signed("https://devops.example.com/example/_apis/x") == "Bearer token")
        #expect(try await signed("https://devops.example.com:443/example/_apis/x") == "Bearer token")
        #expect(try await signed("http://devops.example.com/example/_apis/x") == nil)
        #expect(try await signed("https://devops.example.com:8443/example/_apis/x") == nil)
        #expect(try await signed("https://evil-devops.example.com/x") == nil)
        #expect(try await signed("https://devops.example.com.evil.test/x") == nil)
        #expect(try await signed("https://example.com/x") == nil)
    }

    @Test func crossOriginRedirectsDropTheAuthorizationHeader() async {
        let task = URLSession.shared.dataTask(with: URLRequest(url: URL(string: "https://devops.example.com/a")!))
        let guardian = AzureCLI.RedirectGuard()
        func answer(_ target: String) async -> URLRequest? {
            var next = URLRequest(url: URL(string: target)!)
            next.setValue("Bearer token", forHTTPHeaderField: "Authorization")
            return await withCheckedContinuation { continuation in
                guardian.urlSession(.shared, task: task,
                                    willPerformHTTPRedirection: HTTPURLResponse(url: URL(string: "https://devops.example.com/a")!,
                                                                                statusCode: 302, httpVersion: nil, headerFields: nil)!,
                                    newRequest: next) { continuation.resume(returning: $0) }
            }
        }
        for target in ["https://other.example.net/b", "http://devops.example.com/b", "https://devops.example.com:9000/b"] {
            let followed = await answer(target)
            #expect(followed?.url?.absoluteString == target)
            #expect(followed?.value(forHTTPHeaderField: "Authorization") == nil)
        }
        #expect(await answer("https://devops.example.com/b")?.value(forHTTPHeaderField: "Authorization") == "Bearer token")
    }

    @Test func runDetailSignsOnlyTheExactHttpsOrigin() async throws {
        let detail = AzureRunDetail(organization: "https://devops.example.com/example", project: "app", buildID: 1,
                                    token: { "token" })
        func header(_ address: String) async -> String? {
            try? await detail.signed(URLRequest(url: URL(string: address)!)).value(forHTTPHeaderField: "Authorization")
        }
        #expect(await header("https://devops.example.com/example/_apis/x") == "Bearer token")
        #expect(await header("http://devops.example.com/example/_apis/x") == nil)
        #expect(await header("https://devops.example.com:8443/example/_apis/x") == nil)
        #expect(await header("https://other.example.net/x") == nil)
    }
}

@Suite("Azure comment format")
struct AzureCommentFormatTests {
    @Test func theMentionLinkIsTheOnlyMarkup() {
        let person = WorkPerson(id: "user@example.com", name: "Example User", key: "abc-123")
        let html = AzureCommentFormat.html("Hi @Example User <b>bold</b>\nsecond", mentions: [person])
        #expect(html.contains("<a href=\"#\" data-vss-mention=\"version:2.0,abc-123\">@Example User</a>"))
        #expect(html.contains("&lt;b&gt;bold&lt;/b&gt;"))
        #expect(html.contains("<br>"))
        #expect(!html.contains("<b>"))
    }

    @Test func markdownBecomesFormattingAndComesBack() {
        let person = WorkPerson(id: "user@example.com", name: "Example_User", key: "abc-123")
        let html = AzureCommentFormat.html("**Hi** @Example_User\n\n- one\n- two", mentions: [person])
        #expect(html.contains("<strong>Hi</strong>"))
        #expect(html.contains("<ul><li>one</li><li>two</li></ul>"))
        #expect(html.contains("data-vss-mention=\"version:2.0,abc-123\">@Example_User</a>"))
        #expect(AzureCommentFormat.markdown(html) == "**Hi** @Example_User\n\n- one\n- two")
        #expect(AzureCommentFormat.mentions(in: html).first?.key == "abc-123")
        #expect(AzureCommentFormat.mentions(in: html).first?.display == "Example_User")
    }

    @Test func theConnectionQueriesAskForLinks() {
        #expect(AzureProjectsProvider.branchQuery(under: 7).contains("[Source].[System.Id] = 7 "))
        let query = AzureProjectsProvider.dependencyQuery(projects: ["Wid'gets"], workflow: AzureWorkflow())
        #expect(query.contains("IN ('Wid''gets')"))
        #expect(query.contains("Dependency-Forward"))
        #expect(query.hasSuffix("MODE (MustContain)"))
    }

    @Test func aBodyThatLooksLikeAMentionStaysEscaped() {
        let typed = "<a href=\"#\" data-vss-mention=\"version:2.0,abc\">@A</a>"
        let html = AzureCommentFormat.html(typed, mentions: [])
        #expect(!html.contains("<a "))
        #expect(html.contains("&lt;a href=&quot;#&quot;"))
    }

    @Test func aDisplayNameWithMarkupIsEscaped() {
        let person = WorkPerson(id: "x", name: "<script>alert('x')</script> \"Q\"", key: "k\"><img src=x>")
        let html = AzureCommentFormat.html("hello @<script>alert('x')</script> \"Q\"", mentions: [person])
        #expect(!html.contains("<script>"))
        #expect(!html.contains("<img"))
        #expect(html.contains("&lt;script&gt;"))
        #expect(html.contains("data-vss-mention=\"version:2.0,k&quot;&gt;&lt;img src=x&gt;\""))
    }
}

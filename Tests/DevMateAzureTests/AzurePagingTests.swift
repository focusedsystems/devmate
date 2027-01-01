import Foundation
import DevMateCore
import Testing
@testable import DevMateAzure

@Suite struct AzurePagingTests {
    @Test func splitsIdsIntoWhatOneRequestTakes() {
        let ids = Array(1...1050)
        let chunks = AzureProjectsProvider.chunks(ids, first: 50)
        #expect(chunks.map(\.count) == [50, 200, 200, 200, 200, 200])
        #expect(chunks.flatMap { $0 } == ids)
        #expect(AzureProjectsProvider.chunks([]).isEmpty)
        #expect(AzureProjectsProvider.chunks([7]) == [[7]])
    }

    /// A server that answers with `limit` ids at most, newest change first or
    /// by id after the last one read.
    private func answer(_ query: String, all: [Int], limit: Int) -> [Int] {
        guard let mark = query.range(of: "[System.Id] > ") else { return Array(all.prefix(limit)) }
        let after = Int(query[mark.upperBound...].prefix { $0.isNumber })!
        return Array(all.sorted().filter { $0 > after }.prefix(limit))
    }

    @Test(arguments: [0, 1, 9, 10, 11, 25, 30, 31])
    func readsPastTheServersOwnLimit(count: Int) throws {
        let all = Array((1...max(count, 1)).reversed().prefix(count))
        var asked: [String] = []
        let ids = try AzureProjectsProvider.allIDs(AzureProjectsProvider.itemsQuery(project: "Example"), limit: 10) {
            asked.append($0)
            return answer($0, all: all, limit: 10)
        }
        #expect(ids.count == count)
        #expect(Set(ids) == Set(all))
        #expect(Array(ids.prefix(10)) == Array(all.prefix(10)))
        if count < 10 { #expect(asked.count == 1) } else { #expect(asked[1].hasSuffix("AND [System.Id] > 0 ORDER BY [System.Id]")) }
    }

    @Test func holdsOffForAsLongAsTheServerAsks() {
        let pace = AzurePace(), now = Date()
        #expect(pace.remaining(now: now) == 0)
        pace.hold(for: 30, now: now)
        pace.hold(for: 5, now: now)
        #expect(pace.remaining(now: now) == 30)
        #expect(pace.remaining(now: now.addingTimeInterval(31)) == 0)
        pace.hold(for: 1e9, now: now)
        #expect(pace.remaining(now: now) == AzurePace.longestWait)
        #expect(AzurePace.seconds(" 12 ") == 12)
        #expect(AzurePace.seconds("soon") == nil)
        #expect(AzurePace.seconds("-1") == nil)
        #expect(AzurePace.isThrottling("Too Many Requests({\"message\":\"slow\"})"))
        #expect(!AzurePace.isThrottling("Not Found"))
    }

    @Test func aStoppedReadDoesNotSitOutTheWait() async {
        let pace = AzurePace()
        pace.hold(for: 200)
        let task = Task { try await pace.wait() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

@Suite struct AzureDescriptionTests {
    let cli = AzureCLI(organization: "https://devops.example.com/example", executable: nil)

    private func item(_ fields: String, format: String = "") throws -> WorkItem {
        let raw = try AzureJSON.decode(AzWorkItem.self, from: #"{"id":7,"rev":12,"fields":{"System.Title":"T",\#(fields)}\#(format)}"#)
        return AzureProjectsProvider.workItem(raw, workflow: AzureWorkflow(), cli: cli, project: "Widgets")
    }

    @Test func readsHTMLAsMarkdownAndMarkdownAsItIs() throws {
        let html = try item(#""System.Description":"<p>One <b>two</b></p><ul><li>three</li></ul>""#)
        #expect(html.body?.contains("**two**") == true)
        #expect(html.body?.contains("- three") == true)
        #expect(html.bodyHTML != nil)
        #expect(html.revision == 12)
        let plain = try item(#""System.Description":"First line\nSecond line""#)
        #expect(plain.body?.contains("First line") == true && plain.body?.contains("\n") == true)
        let markdown = try item(#""System.Description":"Use `<T>` & **bold**""#,
                                format: #","multilineFieldsFormat":{"System.Description":"markdown"}"#)
        #expect(markdown.body == "Use `<T>` & **bold**")
        #expect(markdown.bodyHTML == nil)
    }

    @Test func aGuardedChangeTestsTheVersionFirst() throws {
        let current = try item(#""System.Description":"x""#)
        let operations = AzureProjectsProvider.changeOperations(WorkItemChange(title: "New", ifRevision: 12), current: current,
                                                                workflow: AzureWorkflow())
        #expect(operations.count == 2)
        #expect(operations[0]["op"] as? String == "test")
        #expect(operations[0]["path"] as? String == "/rev")
        #expect(operations[0]["value"] as? Int == 12)
        #expect(AzureProjectsProvider.changeOperations(WorkItemChange(ifRevision: 12), current: current, workflow: AzureWorkflow()).isEmpty)
        #expect(AzureProjectsProvider.isRevisionRefusal("VS403351: Test Operation for path /rev failed"))
        #expect(!AzureProjectsProvider.isRevisionRefusal("Field is required"))
    }
}

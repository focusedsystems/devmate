import Foundation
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

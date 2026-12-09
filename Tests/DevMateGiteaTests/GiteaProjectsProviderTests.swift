import DevMateCore
import Foundation
import Testing
@testable import DevMateGitea

private final class Recorder: GiteaTransport, @unchecked Sendable {
    var requests: [(url: URL, token: String?)] = []
    var replies: [String: String] = [:]
    func get(_ url: URL, token: String?) async throws -> (data: Data, status: Int) {
        requests.append((url, token))
        guard let reply = replies.first(where: { url.path.hasSuffix($0.key) })?.value else { return (Data("[]".utf8), 200) }
        return (Data(reply.utf8), 200)
    }
}

@Suite("Gitea provider")
struct GiteaProjectsProviderTests {
    private let host = URL(string: "https://git.example.com")!

    @Test func readsIssuesWithLabelsAssigneesAndMilestone() async throws {
        let recorder = Recorder()
        recorder.replies["/issues"] = """
        [{"number":4,"title":"Example","body":"text","state":"closed","html_url":"https://git.example.com/example/app/issues/4",
          "user":{"login":"sam","full_name":"Sam Example"},"labels":[{"name":"bug","color":"ee0701"}],
          "assignees":[{"login":"lee"}],"milestone":{"id":2,"title":"v1","due_on":"2026-12-31T00:00:00Z"},
          "created_at":"2026-01-02T03:04:05Z","updated_at":"2026-01-03T03:04:05Z","closed_at":"2026-01-04T03:04:05Z"}]
        """
        let provider = GiteaProjectsProvider(host: host, repositories: ["example/app"], token: { "secret" }, transport: recorder)
        let result = try await provider.items(in: "example/app", options: WorkListOptions(includeClosed: true))
        #expect(result.items.count == 1)
        let item = try #require(result.items.first)
        #expect(!item.isOpen)
        #expect(item.tags.first?.name == "bug")
        #expect(item.people.first?.id == "lee")
        #expect(item.plan?.title == "v1")
        #expect(item.author?.display == "Sam Example")
        #expect(recorder.requests.first?.token == "secret")
        #expect(recorder.requests.first?.url.query?.contains("state=all") == true)
    }

    @Test func refusesARepositoryItWasNotGiven() async {
        let provider = GiteaProjectsProvider(host: host, repositories: ["example/app"], transport: Recorder())
        await #expect(throws: ProjectsProviderError.self) { _ = try await provider.item(container: "other/repo", number: 1) }
    }

    @Test func refusesAnInsecureServer() async {
        let provider = GiteaProjectsProvider(host: URL(string: "http://git.example.com")!, repositories: ["example/app"],
                                             transport: Recorder())
        await #expect(throws: ProjectsProviderError.self) { _ = try await provider.items(in: "example/app") }
    }

    @Test func recognisesItsOwnIssueAddresses() {
        let provider = GiteaProjectsProvider(host: host, repositories: ["example/app"], transport: Recorder())
        #expect(provider.itemReference(for: URL(string: "https://git.example.com/example/app/issues/9")!)?.number == 9)
        #expect(provider.itemReference(for: URL(string: "https://elsewhere.example.com/example/app/issues/9")!) == nil)
        #expect(!provider.allowsImage(URL(string: "https://elsewhere.example.com/a.png")))
        #expect(provider.allowsImage(URL(string: "https://git.example.com/a.png")))
    }

    @Test func declaresNoWriteFeatures() {
        let provider = GiteaProjectsProvider(host: host, repositories: [], transport: Recorder())
        #expect(!provider.features.contains(.edit))
        #expect(!provider.features.contains(.create))
        #expect(!provider.features.contains(.comment))
    }
}

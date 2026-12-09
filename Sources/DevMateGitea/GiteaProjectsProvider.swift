import DevMateCore
import Foundation

/// How the provider reads a web address. A test supplies its own.
public protocol GiteaTransport: Sendable {
    func get(_ url: URL, token: String?) async throws -> (data: Data, status: Int)
}

/// Reads over https, sending the token only to the one host the provider was
/// made for, and refusing any redirect that leaves it.
public struct GiteaURLSessionTransport: GiteaTransport {
    private final class Guard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let host: String
        init(host: String) { self.host = host }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, url.scheme == "https", url.host?.lowercased() == host else { return nil }
            return request
        }
    }

    private let redirects: Guard
    private let session: URLSession

    public init(host: String) {
        redirects = Guard(host: host.lowercased())
        session = URLSession(configuration: .ephemeral, delegate: redirects, delegateQueue: nil)
    }

    public func get(_ url: URL, token: String?) async throws -> (data: Data, status: Int) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, url.host?.lowercased() == redirects.host {
            request.setValue("token \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// A read-only provider for a Gitea or Forgejo server: issues from the
/// repositories it is given, with their labels, assignees, milestones and
/// comments. It cannot change anything.
public struct GiteaProjectsProvider: ProjectsProvider {
    public let host: URL
    public let repositories: [String]
    private let transport: any GiteaTransport
    private let token: (@Sendable () -> String?)?

    /// `host` is the server's https address. `repositories` are `owner/name`.
    public init(host: URL, repositories: [String], token: (@Sendable () -> String?)? = nil,
                transport: (any GiteaTransport)? = nil) {
        self.host = host
        self.repositories = repositories
        self.token = token
        self.transport = transport ?? GiteaURLSessionTransport(host: host.host ?? "")
    }

    public var vocabulary: ProjectsVocabulary {
        ProjectsVocabulary(container: "Repository", containerPlural: "Repositories", tag: "Label", person: "Assignee",
                           plan: "Milestone", itemNoun: "Issue", siteName: "the server",
                           imagePolicyNote: "Images load only from the server itself")
    }

    public var features: ProjectFeatures { [.tags, .people, .plans] }

    public func allowsImage(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let theirs = url.host?.lowercased(), let ours = host.host?.lowercased() else { return false }
        return theirs == ours
    }

    public func reference(for item: WorkItem) -> String { "\(item.container)#\(item.number)" }

    public func itemReference(for url: URL) -> WorkItemReference? {
        guard url.host?.lowercased() == host.host?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 4, parts[2] == "issues", let number = Int(parts[3]) else { return nil }
        let container = "\(parts[0])/\(parts[1])"
        guard repositories.contains(container) else { return nil }
        return WorkItemReference(container: container, number: number)
    }

    // MARK: Reads

    public func items(in container: String) async throws -> [WorkItem] {
        try await items(in: container, options: WorkListOptions(includeClosed: true)).items
    }

    public func items(in container: String, options: WorkListOptions) async throws -> WorkListResult {
        let wanted = options.limit ?? 200
        var found: [WorkItem] = []
        var page = 1
        var truncated = false
        while found.count < wanted {
            let size = min(50, wanted - found.count)
            let batch: [GiteaIssue] = try await get("repos/\(container)/issues", container: container,
                                                     query: [("state", options.includeClosed ? "all" : "open"), ("type", "issues"),
                                                             ("page", String(page)), ("limit", String(size))])
            found += batch.map { $0.item(container: container) }
            if batch.count < size { break }
            page += 1
            if found.count >= wanted { truncated = true }
        }
        return WorkListResult(items: found, truncated: truncated)
    }

    public func item(container: String, number: Int) async throws -> WorkItem {
        let issue: GiteaIssue = try await get("repos/\(container)/issues/\(number)", container: container)
        var full = issue.item(container: container)
        let comments: [GiteaComment] = try await get("repos/\(container)/issues/\(number)/comments", container: container)
        full.comments = comments.map(\.comment)
        return full
    }

    public func metadata(for container: String) async throws -> WorkMetadata {
        async let labels: [GiteaLabel] = get("repos/\(container)/labels", container: container, query: [("limit", "50")])
        async let milestones: [GiteaMilestone] = get("repos/\(container)/milestones", container: container,
                                                      query: [("state", "open")])
        async let people: [GiteaUser] = get("repos/\(container)/assignees", container: container)
        var metadata = WorkMetadata()
        metadata.tags = try await labels.map { WorkTag(name: $0.name, color: $0.color, description: $0.description) }
        metadata.plans = try await milestones.map(\.plan)
        metadata.people = try await people.map(\.person)
        return metadata
    }

    // MARK: Transport

    private func get<T: Decodable>(_ path: String, container: String, query: [(String, String)] = []) async throws -> T {
        var parts = URLComponents(url: host.appendingPathComponent("api/v1/\(path)"), resolvingAgainstBaseURL: false)
        if !query.isEmpty { parts?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = parts?.url, url.scheme == "https", url.host?.lowercased() == host.host?.lowercased() else {
            throw ProjectsProviderError("The server address must be https.")
        }
        guard container.isEmpty || repositories.contains(container) else {
            throw ProjectsProviderError("\(container) is not one of this provider's repositories.")
        }
        let (data, status) = try await transport.get(url, token: token?())
        guard (200..<300).contains(status) else {
            throw ProjectsProviderError(status == 401 || status == 403 ? "The server refused the sign-in token."
                                                                       : "The server answered \(status).")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let plain = ISO8601DateFormatter()
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = plain.date(from: text) ?? fractional.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: text))
        }
        return try decoder.decode(T.self, from: data)
    }
}

// MARK: - Wire models

struct GiteaUser: Decodable {
    var login: String
    var full_name: String?
    var person: WorkPerson { WorkPerson(id: login, name: full_name) }
}

struct GiteaLabel: Decodable {
    var name: String
    var color: String?
    var description: String?
}

struct GiteaMilestone: Decodable {
    var id: Int
    var title: String
    var due_on: Date?
    var plan: WorkPlan { WorkPlan(id: String(id), title: title, dueOn: due_on) }
}

struct GiteaComment: Decodable {
    var id: Int
    var user: GiteaUser?
    var body: String
    var created_at: Date?
    var html_url: String?
    var comment: WorkComment {
        WorkComment(id: String(id), author: user?.person, body: body, createdAt: created_at, url: html_url)
    }
}

struct GiteaIssue: Decodable {
    var number: Int
    var title: String
    var body: String?
    var state: String
    var html_url: String?
    var user: GiteaUser?
    var labels: [GiteaLabel]?
    var assignees: [GiteaUser]?
    var milestone: GiteaMilestone?
    var created_at: Date?
    var updated_at: Date?
    var closed_at: Date?

    func item(container: String) -> WorkItem {
        let open = state == "open"
        return WorkItem(container: container, number: number, title: title, isOpen: open,
                        stateName: open ? "Open" : "Closed", author: user?.person,
                        tags: (labels ?? []).map { WorkTag(name: $0.name, color: $0.color, description: $0.description) },
                        people: (assignees ?? []).map(\.person), plan: milestone?.plan, createdAt: created_at,
                        updatedAt: updated_at, closedAt: closed_at, url: html_url ?? "", body: body)
    }
}

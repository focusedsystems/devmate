import DevMateCore
import Foundation

/// The signed-in person's GitHub inbox, over `gh api notifications`. The
/// token `gh` holds for repositories already covers it.
public struct GitHubNotificationsProvider: NotificationsProvider {
    private let gh: GitHubCLI

    public init(executable: String? = ProcessRunner.find("gh"), tokenProvider: (@Sendable () -> String?)? = nil) {
        gh = GitHubCLI(owner: "", executable: executable, tokenProvider: tokenProvider)
    }

    public var kind: RepoProviderKind { .github }

    struct Thread: Decodable {
        struct Subject: Decodable {
            var title: String?
            var url: String?
            var type: String?
        }
        struct Repository: Decodable {
            var full_name: String?
            var html_url: String?
        }
        var id: String
        var unread: Bool?
        var reason: String?
        var updated_at: String?
        var subject: Subject?
        var repository: Repository?
    }

    static func map(_ thread: Thread) -> DevNotification {
        DevNotification(id: thread.id, reason: DevNotificationReason(raw: thread.reason), unread: thread.unread ?? false,
                        updatedAt: thread.updated_at.flatMap(GitHubJSON.parseDate),
                        title: thread.subject?.title ?? "(untitled)",
                        subject: DevNotificationSubject(raw: thread.subject?.type), subjectAPIURL: thread.subject?.url,
                        repository: thread.repository?.full_name ?? "",
                        repositoryWebURL: thread.repository?.html_url ?? "https://github.com")
    }

    static func listArguments(includeRead: Bool, pageSize: Int, page: Int) -> [String] {
        ["api", "notifications?all=\(includeRead)&participating=false&per_page=\(pageSize)&page=\(page)"]
    }

    /// Thread ids are digits; anything else is refused before it reaches a path.
    static func threadPath(_ id: String) throws -> String {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { throw GitHubCLIError("\(id) is not a notification thread.") }
        return "notifications/threads/\(id)"
    }

    public func notifications(includeRead: Bool, limit: Int) async throws -> [DevNotification] {
        let limit = min(max(0, limit), 200)
        guard limit > 0 else { return [] }
        let gh = gh
        return try await Self.offMain {
            var result: [DevNotification] = []
            var seen = Set<String>()
            let pageSize = min(limit, 50)
            for page in 1...4 {
                let output = try gh.run(Self.listArguments(includeRead: includeRead, pageSize: pageSize, page: page))
                let threads = try GitHubJSON.decoder.decode([Thread].self, from: Data(output.utf8))
                let fresh = threads.filter { seen.insert($0.id).inserted }
                result += fresh.map(Self.map).prefix(limit - result.count)
                if threads.count < pageSize || result.count == limit || fresh.isEmpty { break }
            }
            return result
        }
    }

    public func markRead(_ notification: DevNotification) async throws {
        let path = try Self.threadPath(notification.id)
        let gh = gh
        try await Self.offMain { try gh.run(["api", "--method", "PATCH", path]) }
    }

    public func markDone(_ notification: DevNotification) async throws {
        let path = try Self.threadPath(notification.id)
        let gh = gh
        try await Self.offMain { try gh.run(["api", "--method", "DELETE", path]) }
    }

    public func unsubscribe(_ notification: DevNotification) async throws {
        let path = try Self.threadPath(notification.id)
        let gh = gh
        try await Self.offMain {
            try gh.run(["api", "--method", "DELETE", path + "/subscription"])
            try gh.run(["api", "--method", "PATCH", path])
        }
    }

    public func markAllRead() async throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let gh = gh
        try await Self.offMain {
            try gh.run(["api", "--method", "PUT", "notifications", "--raw-field", "last_read_at=\(stamp)",
                        "--field", "read=true"])
        }
    }

    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
        }
    }
}

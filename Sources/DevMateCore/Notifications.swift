import Foundation

/// What a notification is about. A host's own words are an open set; the
/// cases here are the ones the app can route somewhere useful.
public enum DevNotificationSubject: String, Codable, Sendable {
    case pullRequest = "PullRequest"
    case issue = "Issue"
    case release = "Release"
    case discussion = "Discussion"
    case commit = "Commit"
    case checkSuite = "CheckSuite"
    case securityAlert = "RepositoryVulnerabilityAlert"
    case other

    public init(raw: String?) {
        self = DevNotificationSubject(rawValue: raw ?? "") ?? .other
    }

    public var symbolName: String {
        switch self {
        case .pullRequest: "arrow.triangle.pull"
        case .issue: "smallcircle.filled.circle"
        case .release: "tag"
        case .discussion: "bubble.left.and.bubble.right"
        case .commit: "circle.dotted.and.circle"
        case .checkSuite: "checkmark.seal"
        case .securityAlert: "exclamationmark.shield"
        case .other: "bell"
        }
    }
}

/// Why the signed-in person got a notification.
public enum DevNotificationReason: Codable, Hashable, Sendable {
    case assign, author, comment, ciActivity, invitation, manual, mention, reviewRequested
    case securityAlert, stateChange, subscribed, teamMention
    case other(String)

    public init(raw: String?) {
        switch raw ?? "" {
        case "assign": self = .assign
        case "author": self = .author
        case "comment": self = .comment
        case "ci_activity": self = .ciActivity
        case "invitation": self = .invitation
        case "manual": self = .manual
        case "mention": self = .mention
        case "review_requested": self = .reviewRequested
        case "security_alert": self = .securityAlert
        case "state_change": self = .stateChange
        case "subscribed": self = .subscribed
        case "team_mention": self = .teamMention
        case let raw: self = .other(raw)
        }
    }

    public var title: String {
        switch self {
        case .assign: "Assigned"
        case .author: "Author"
        case .comment: "Comment"
        case .ciActivity: "CI"
        case .invitation: "Invitation"
        case .manual: "Subscribed"
        case .mention: "Mentioned"
        case .reviewRequested: "Review requested"
        case .securityAlert: "Security"
        case .stateChange: "State change"
        case .subscribed: "Watching"
        case .teamMention: "Team mention"
        case .other(let raw): raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Reasons that ask something of the person sort above passive ones.
    public var isActionable: Bool {
        switch self {
        case .assign, .mention, .reviewRequested, .securityAlert, .invitation, .teamMention: true
        default: false
        }
    }
}

/// One thread in a host's notification inbox.
public struct DevNotification: Identifiable, Hashable, Sendable {
    /// The thread's id, which every write takes.
    public let id: String
    public var reason: DevNotificationReason
    public var unread: Bool
    public var updatedAt: Date?
    public var title: String
    public var subject: DevNotificationSubject
    /// The host's address of the subject, which names its number.
    public var subjectAPIURL: String?
    /// `owner/name`.
    public var repository: String
    public var repositoryWebURL: String

    public init(id: String, reason: DevNotificationReason, unread: Bool, updatedAt: Date?, title: String,
                subject: DevNotificationSubject, subjectAPIURL: String?, repository: String, repositoryWebURL: String) {
        self.id = id
        self.reason = reason
        self.unread = unread
        self.updatedAt = updatedAt
        self.title = title
        self.subject = subject
        self.subjectAPIURL = subjectAPIURL
        self.repository = repository
        self.repositoryWebURL = repositoryWebURL
    }

    public var owner: String { repository.split(separator: "/").first.map(String.init) ?? "" }
    public var repositoryName: String { repository.split(separator: "/").dropFirst().first.map(String.init) ?? "" }

    /// The pull request or issue number, when the subject is one.
    public var subjectNumber: Int? {
        guard let last = subjectAPIURL?.split(separator: "/").last else { return nil }
        return Int(last)
    }

    /// A browser address for the subject. The host only hands back API
    /// addresses, so pull requests and issues are rewritten; the rest land on
    /// the repository.
    public var webURL: String {
        switch subject {
        case .pullRequest: if let number = subjectNumber { return "\(repositoryWebURL)/pull/\(number)" }
        case .issue: if let number = subjectNumber { return "\(repositoryWebURL)/issues/\(number)" }
        case .release: return "\(repositoryWebURL)/releases"
        case .discussion: if let number = subjectNumber { return "\(repositoryWebURL)/discussions/\(number)" }
        case .commit: if let sha = subjectAPIURL?.split(separator: "/").last { return "\(repositoryWebURL)/commit/\(sha)" }
        case .checkSuite: return "\(repositoryWebURL)/actions"
        case .securityAlert: return "\(repositoryWebURL)/security/dependabot"
        case .other: break
        }
        return repositoryWebURL
    }
}

/// A host's notification inbox. An app that has one passes it to the
/// development model; DevMate reads and answers it and nothing more.
public protocol NotificationsProvider: Sendable {
    /// The host the inbox belongs to.
    var kind: RepoProviderKind { get }
    /// Newest threads first, bounded. `includeRead` adds the ones already read.
    func notifications(includeRead: Bool, limit: Int) async throws -> [DevNotification]
    /// Marks one thread read. It stays in the full list.
    func markRead(_ notification: DevNotification) async throws
    /// Marks one thread done, which removes it from the inbox.
    func markDone(_ notification: DevNotification) async throws
    /// Stops future notifications for one thread.
    func unsubscribe(_ notification: DevNotification) async throws
    /// Marks everything up to now read.
    func markAllRead() async throws
}

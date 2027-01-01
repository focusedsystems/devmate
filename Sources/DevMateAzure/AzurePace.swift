import Foundation

/// Azure DevOps turned a request away for asking too often.
struct AzureThrottledError: LocalizedError, Sendable {
    /// Seconds it asked to be left alone for.
    var retryAfter: TimeInterval
    var errorDescription: String? { "Azure DevOps is limiting requests. Try again in a minute." }
}

/// When one organization may be asked again. Azure DevOps names a wait in
/// `Retry-After`, on answers it delayed as well as on ones it refused, and
/// every paced read of that organization keeps to it.
final class AzurePace: @unchecked Sendable {
    /// How often a refused read is tried again.
    static let retries = 4
    /// The wait when an answer names none.
    static let defaultWait: TimeInterval = 10
    static let longestWait: TimeInterval = 300

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: AzurePace] = [:]

    static func shared(for organization: String) -> AzurePace {
        lock.withLock {
            let key = organization.lowercased()
            if let pace = known[key] { return pace }
            let pace = AzurePace()
            known[key] = pace
            return pace
        }
    }

    private let own = NSLock()
    private var resumeAt = Date.distantPast

    func hold(for seconds: TimeInterval, now: Date = Date()) {
        let until = now.addingTimeInterval(min(max(seconds, 0), Self.longestWait))
        own.withLock { resumeAt = max(resumeAt, until) }
    }

    func remaining(now: Date = Date()) -> TimeInterval { own.withLock { max(0, resumeAt.timeIntervalSince(now)) } }

    /// Returns once a request may go, or throws when its task is cancelled.
    func wait() async throws {
        try Task.checkCancellation()
        while case let left = remaining(), left > 0 { try await Task.sleep(for: .seconds(left)) }
    }

    /// The seconds in a `Retry-After` header, given as a number.
    static func seconds(_ header: String?) -> TimeInterval? {
        header.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    /// Whether `az` failed because the server is limiting requests; it does
    /// not pass the headers on.
    static func isThrottling(_ message: String) -> Bool {
        let text = message.lowercased()
        return text.contains("too many requests") || text.contains("tf400733")
    }
}

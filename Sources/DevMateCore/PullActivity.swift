import Foundation

/// The host's own notes on a pull request (pushes, votes, reviewer and
/// status changes), as opposed to what people wrote. A push note says
/// nothing the Commits list does not, and a busy branch leaves dozens of
/// them, so those are dropped. The rest are folded so each distinct note
/// shows once, with how many times it happened.
public enum PullActivity {
    /// One distinct system note and how often it appeared.
    public struct Entry: Hashable, Identifiable, Sendable {
        public var text: String
        public var count: Int
        /// The most recent time it happened.
        public var date: Date?
        public var id: String { text }

        public init(text: String, count: Int, date: Date?) {
            self.text = text
            self.count = count
            self.date = date
        }
    }

    /// Azure DevOps names each system thread's kind in its
    /// `CodeReviewThreadType` property. These kinds only restate the commit
    /// list, so they are never shown.
    public static let hiddenThreadTypes: Set<String> = ["refupdate"]

    /// Whether an Azure DevOps system thread of `threadType` is a push note.
    public static func isHiddenThreadType(_ threadType: String?) -> Bool {
        guard let threadType else { return false }
        return hiddenThreadTypes.contains(threadType.lowercased())
    }

    /// Whether one comment is a push note to hide. Only a system comment can
    /// be: one in a RefUpdate thread, or one whose text is the push sentence.
    /// A person's comment is never hidden, whatever its thread claims to be.
    public static func isPushNote(commentType: String?, text: String, threadType: String?) -> Bool {
        guard commentType?.lowercased() == "system" else { return false }
        return isHiddenThreadType(threadType) || isRefUpdateText(text)
    }

    /// Whether a system note's text is a push note: "The reference
    /// refs/heads/<branch> was updated." Used when the thread does not say
    /// its kind.
    public static func isRefUpdateText(_ text: String) -> Bool {
        let plain = plainText(text)
        return plain.range(of: #"^The reference refs/\S+ was updated\.?$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Text with any HTML tags removed and runs of space collapsed. Azure
    /// DevOps sends some system notes as HTML.
    public static func plainText(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The system notes among `comments`, push notes dropped, each distinct
    /// text once with its count, newest first.
    public static func entries(_ comments: [DevPullComment]) -> [Entry] {
        var order: [String] = []
        var found: [String: Entry] = [:]
        for comment in comments where comment.isSystem {
            let text = plainText(comment.body)
            guard !text.isEmpty, !isRefUpdateText(text) else { continue }
            if var entry = found[text] {
                entry.count += 1
                if let date = comment.date, date > (entry.date ?? .distantPast) { entry.date = date }
                found[text] = entry
            } else {
                order.append(text)
                found[text] = Entry(text: text, count: 1, date: comment.date)
            }
        }
        return order.compactMap { found[$0] }
            .enumerated()
            .sorted { lhs, rhs in
                let left = lhs.element.date ?? .distantPast
                let right = rhs.element.date ?? .distantPast
                return left == right ? lhs.offset < rhs.offset : left > right
            }
            .map(\.element)
    }

    /// What people wrote: every comment that is not a system note.
    public static func conversation(_ comments: [DevPullComment]) -> [DevPullComment] {
        comments.filter { !$0.isSystem }
    }
}

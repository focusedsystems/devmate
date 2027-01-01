import Foundation

/// The generic keys of the fields every provider can name. A provider maps
/// them onto its own; any other key a provider's schema lists passes through.
public enum WorkFieldKey {
    public static let state = "state"
    public static let reason = "reason"
    public static let kind = "type"
    public static let priority = "priority"
    public static let area = "area"
    public static let iteration = "iteration"
    public static let dueDate = "dueDate"
    public static let effortOriginal = "effortOriginal"
    public static let effortRemaining = "effortRemaining"
    public static let effortCompleted = "effortCompleted"
    public static let reproSteps = "reproSteps"
    public static let acceptanceCriteria = "acceptanceCriteria"

    public static let defaultClosedStates: Set<String> = ["Closed", "Done", "Removed", "Completed", "Resolved", "Cut"]

    /// A date as a field carries it: a day, or a full timestamp.
    public static func parseDate(_ text: String) -> Date? {
        if let date = DevMateJSON.parseDate(text) { return date }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: String(text.prefix(10)))
    }

    /// A date as the day it falls on, which every provider reads back.
    public static func format(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash))
    }
}

/// One field an item has, as its provider describes it.
public struct WorkFieldDescriptor: Hashable, Sendable, Identifiable {
    public enum Kind: String, Hashable, Sendable { case text, markdown, picker, date, number }

    public var key: String
    public var label: String
    public var kind: Kind
    /// The values a picker offers, in order.
    public var options: [String]
    public var isReadOnly: Bool

    public var id: String { key }

    public init(key: String, label: String, kind: Kind = .text, options: [String] = [], isReadOnly: Bool = false) {
        self.key = key
        self.label = label
        self.kind = kind
        self.options = options
        self.isReadOnly = isReadOnly
    }
}

/// How one item relates to another.
public struct WorkRelation: Hashable, Sendable, Identifiable {
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case parent, child, related, predecessor, successor, other

        public var title: String {
            switch self {
            case .parent: "Parent"
            case .child: "Children"
            case .related: "Related"
            case .predecessor: "Predecessors"
            case .successor: "Successors"
            case .other: "Other"
            }
        }
    }

    public var kind: Kind
    public var container: String
    public var number: Int
    public var title: String
    public var stateName: String?
    /// The related item's own type.
    public var itemKind: String?
    public var url: String?

    public var id: String { "\(kind.rawValue):\(container)#\(number)" }
    public var reference: WorkItemReference { WorkItemReference(container: container, number: number) }

    public init(kind: Kind, container: String, number: Int, title: String, stateName: String? = nil,
                itemKind: String? = nil, url: String? = nil) {
        self.kind = kind
        self.container = container
        self.number = number
        self.title = title
        self.stateName = stateName
        self.itemKind = itemKind
        self.url = url
    }
}

public struct WorkAttachment: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var url: String
    public var size: Int?

    public init(id: String, name: String, url: String, size: Int? = nil) {
        self.id = id
        self.name = name
        self.url = url
        self.size = size
    }
}

/// How a list is read: whether closed items are in it, and how many to take.
public struct WorkListOptions: Hashable, Sendable {
    /// The most items one read takes; nil takes every one. Reading in pages
    /// it is how many to show first, and the rest follow.
    public var limit: Int?
    public var includeClosed: Bool

    public init(limit: Int? = nil, includeClosed: Bool = false) {
        self.limit = limit
        self.includeClosed = includeClosed
    }
}

/// A list read and whether the provider had more than it returned.
public struct WorkListResult: Sendable {
    public var items: [WorkItem]
    public var truncated: Bool

    public init(items: [WorkItem], truncated: Bool = false) {
        self.items = items
        self.truncated = truncated
    }
}

/// A branch to create from a work item.
public struct WorkBranchRequest: Hashable, Sendable {
    public var repository: String
    public var name: String
    /// The branch it starts from; nil for the repository's default.
    public var base: String?
    /// The note recorded with the link between the branch and the item. The
    /// app supplies it, so the provider adds nothing of its own.
    public var linkComment: String?

    public init(repository: String, name: String, base: String? = nil, linkComment: String? = nil) {
        self.repository = repository
        self.name = name
        self.base = base
        self.linkComment = linkComment
    }

    /// A branch name from an item: its number and a slug of its title.
    public static func suggestedName(for item: WorkItem, prefix: String = "") -> String {
        let slug = item.title.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-", omittingEmptySubsequences: true).prefix(8).joined(separator: "-")
        return "\(prefix)\(item.number)" + (slug.isEmpty ? "" : "-" + slug)
    }
}

extension WorkMetadata {
    /// The states a type offers, in the provider's order, or every type's
    /// when the type has none of its own.
    public func states(for kind: String?) -> [String] {
        if let kind, let own = statesByKind[kind] { return own }
        var seen = Set<String>()
        return kindsInOrder.flatMap { statesByKind[$0] ?? [] }.filter { seen.insert($0).inserted }
    }

    private var kindsInOrder: [String] { kinds.isEmpty ? statesByKind.keys.sorted() : kinds }

    private func isClosed(_ state: String) -> Bool {
        let closed = closedStates.isEmpty ? WorkFieldKey.defaultClosedStates : closedStates
        return closed.contains { $0.caseInsensitiveCompare(state) == .orderedSame }
    }

    /// The state that completes an item of this type: the type's own Done,
    /// Closed or Completed, else its last closed state that is not Removed.
    public func completionState(for kind: String?) -> String? {
        let states = self.states(for: kind)
        for name in ["Done", "Closed", "Completed"] {
            if let found = states.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return found }
        }
        return states.last { isClosed($0) && $0.caseInsensitiveCompare("Removed") != .orderedSame }
    }

    /// The state that reactivates an item of this type.
    public func reactivationState(for kind: String?) -> String? {
        let open = states(for: kind).filter { !isClosed($0) }
        for name in ["Active", "In Progress", "Committed", "Doing"] {
            if let found = open.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return found }
        }
        return open.count > 1 ? open[1] : open.first
    }
}

/// The dates the context menu's Reschedule offers.
public enum WorkReschedule: String, CaseIterable, Sendable, Identifiable {
    case tomorrow, nextMonday, endOfMonth

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tomorrow: "Tomorrow"
        case .nextMonday: "Next Monday"
        case .endOfMonth: "End of Month"
        }
    }

    public func date(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .tomorrow:
            return calendar.date(byAdding: .day, value: 1, to: today) ?? today
        case .nextMonday:
            let next = calendar.nextDate(after: today, matching: DateComponents(weekday: 2),
                                         matchingPolicy: .nextTime) ?? today
            return calendar.startOfDay(for: next)
        case .endOfMonth:
            guard let month = calendar.dateInterval(of: .month, for: today),
                  let last = calendar.date(byAdding: .day, value: -1, to: month.end) else { return today }
            return calendar.startOfDay(for: last)
        }
    }

    public func change(from now: Date = Date(), calendar: Calendar = .current) -> WorkItemChange {
        WorkItemChange(setFields: [WorkFieldKey.dueDate: WorkFieldKey.format(date(from: now, calendar: calendar))])
    }
}

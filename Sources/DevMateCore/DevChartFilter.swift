import Foundation

/// A filter set by clicking a bar or wedge in the Development graphs: the
/// list below shows only the rows in that bucket. The buckets are the same
/// ones `DevelopmentStats` counts, so a click always shows what the bar said.
public struct DevChartFilter: Hashable, Sendable {
    /// Which graph the bucket came from.
    public enum Dimension: String, CaseIterable, Hashable, Sendable {
        case openedWeek, reviewStatus, age, repository, author
        case commitDay, weekday
        case outcome, runDay, pipeline, failingPipeline, triggeredBy
        case skillKind, skillSource

        public var title: String {
            switch self {
            case .openedWeek: "Opened Week of"
            case .reviewStatus: "Review"
            case .age: "Age"
            case .repository: "Repository"
            case .author: "Author"
            case .commitDay, .runDay: "Day"
            case .weekday: "Weekday"
            case .outcome: "Outcome"
            case .pipeline: "Pipeline"
            case .failingPipeline: "Failing"
            case .triggeredBy: "Triggered By"
            case .skillKind: "Kind"
            case .skillSource: "Source"
            }
        }
    }

    public let dimension: Dimension
    /// The bucket's label as the graph shows it.
    public let value: String
    /// The first moment of the day or week, for the dated graphs.
    public let start: Date?

    public init(_ dimension: Dimension, value: String, start: Date? = nil) {
        self.dimension = dimension
        self.value = value
        self.start = start
    }

    /// A day's or week's bucket, labelled with its date.
    public static func dated(_ dimension: Dimension, start: Date) -> DevChartFilter {
        DevChartFilter(dimension, value: start.formatted(date: .abbreviated, time: .omitted), start: start)
    }

    /// The words the filter token shows.
    public var title: String { "\(dimension.title): \(value)" }

    /// The Skills graph's name for a source: the person's own skills are "This Mac".
    public static func skillSourceLabel(_ source: String) -> String {
        source == SkillCatalog.userSource ? "This Mac" : source
    }

    // MARK: Matching

    public func matches(_ pull: DevPullRequest, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch dimension {
        case .openedWeek:
            guard let created = pull.createdAt, let start else { return false }
            return calendar.dateInterval(of: .weekOfYear, for: created)?.start == start
        case .reviewStatus: return DevelopmentStats.reviewStatus(pull).rawValue == value
        case .age: return pull.createdAt.map { DevelopmentStats.ageBucket(created: $0, now: now) } == value
        case .repository: return pull.repo == value
        case .author: return pull.author == value
        default: return true
        }
    }

    public func matches(_ commit: DevCommit, calendar: Calendar = .current) -> Bool {
        switch dimension {
        case .commitDay:
            guard let date = commit.date, let start else { return false }
            return calendar.startOfDay(for: date) == start
        case .weekday:
            guard let date = commit.date else { return false }
            return calendar.shortWeekdaySymbols[calendar.component(.weekday, from: date) - 1] == value
        case .repository: return commit.repo == value
        case .author: return commit.author == value
        default: return true
        }
    }

    public func matches(_ run: DevPipelineRun, calendar: Calendar = .current) -> Bool {
        switch dimension {
        case .outcome: return DevelopmentStats.Outcome(run).rawValue == value
        case .runDay:
            guard let started = run.startedAt, let start else { return false }
            return calendar.startOfDay(for: started) == start
        case .repository: return run.repo == value
        case .pipeline: return run.pipeline == value
        case .failingPipeline:
            return run.pipeline == value && (DevelopmentStats.Outcome(run) == .failed || run.isFailing)
        case .triggeredBy: return run.triggeredBy == value
        default: return true
        }
    }

    public func matches(_ skill: SkillCatalog.Skill) -> Bool {
        switch dimension {
        case .skillKind: return skill.kind.rawValue == value
        case .skillSource: return Self.skillSourceLabel(skill.source) == value
        default: return true
        }
    }
}

/// Turns where the pointer is on a graph into the bucket under it.
public enum DevChartHit {
    /// The day or week whose bar holds `date`, when the graph has a bar
    /// for it.
    public static func bucket(at date: Date, starts: [Date], unit: Calendar.Component = .day,
                              calendar: Calendar = .current) -> Date? {
        guard let start = calendar.dateInterval(of: unit, for: date)?.start else { return nil }
        return starts.contains(start) ? start : nil
    }

    /// Where a point falls along a donut's angle axis, in counts: the angle
    /// from twelve o'clock, clockwise, as a share of `total`. Nil at the
    /// centre or when there is nothing to share.
    public static func angleValue(at point: CGPoint, center: CGPoint, total: Int) -> Double? {
        let dx = Double(point.x - center.x)
        let dy = Double(point.y - center.y)
        guard total > 0, dx != 0 || dy != 0 else { return nil }
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += 2 * .pi }
        return angle / (2 * .pi) * Double(total)
    }

    /// The wedge at `value` along a donut's angle axis, which runs through
    /// the slices' counts in order.
    public static func slice(at value: Double, counts: [(label: String, value: Int)]) -> String? {
        var total = 0.0
        for count in counts {
            total += Double(count.value)
            if value <= total { return count.label }
        }
        return nil
    }
}

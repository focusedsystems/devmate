import Charts
import DevMateCore
import SwiftUI

/// The Graphs strip over Pulls, Commits, Pipelines and Skills. Each charts the
/// list below it from what is already loaded, so it makes no requests of its
/// own. The Graphs button shows or hides it for every view at once.
struct DevelopmentWidgetsStrip: View {
    @ObservedObject var model: DevelopmentModel
    var maxHeight: CGFloat? = 340

    var body: some View {
        switch model.segment {
        case .repos: EmptyView()
        case .pullRequests: PullWidgets(pulls: model.visiblePulls, loading: model.pulls.isLoading, maxHeight: maxHeight)
        case .commits: CommitWidgets(commits: model.visibleCommits, window: model.commitWindow,
                                     loading: model.commits.isLoading, maxHeight: maxHeight)
        case .pipelines: PipelineWidgets(runs: model.visibleRuns, loading: model.runs.isLoading, maxHeight: maxHeight)
        case .skills: SkillWidgets(skills: model.visibleSkills, loading: model.skills.isLoading, maxHeight: maxHeight)
        }
    }
}

/// Fixed colours, never cycled and never red; anything past the last is grey.
enum DevChartPalette {
    static let categorical: [Color] = [.blue, .purple, .orange, .teal, .green, .indigo, .brown, .mint]

    static func color(at index: Int) -> Color { categorical[min(index, categorical.count - 1)] }

    static func review(_ status: DevelopmentStats.ReviewStatus) -> Color {
        switch status {
        case .draft: .gray
        case .conflicts: .orange
        case .changesRequested: .yellow
        case .approved: .green
        case .awaitingReview: .blue
        }
    }

    static func outcome(_ outcome: DevelopmentStats.Outcome) -> Color {
        switch outcome {
        case .succeeded: .green
        case .failed: .orange
        case .partial: .yellow
        case .cancelled: .gray
        case .running: .blue
        }
    }
}

// MARK: Pulls

private struct PullWidgets: View {
    let pulls: [DevPullRequest]
    let loading: Bool
    let maxHeight: CGFloat?

    var body: some View {
        WidgetsSection(maxHeight: maxHeight) {
            WidgetCard(title: "Opened per Week", isLoading: loading) {
                let weeks = DevelopmentStats.perWeek(pulls.compactMap(\.createdAt), weeks: 12)
                if weeks.allSatisfy({ $0.value == 0 }) { WidgetEmptyState("No pull requests with a creation date.") }
                else { DevDayCountChart(points: weeks, noun: "pull request", color: .blue) }
            }
            WidgetCard(title: "Review Status", isLoading: loading) {
                let slices = DevelopmentStats.reviewStatuses(pulls)
                if slices.isEmpty { WidgetEmptyState("No pull requests.") }
                else { DevDonut(slices: slices.map { DevChartSlice(label: $0.status.rawValue, value: $0.count, color: DevChartPalette.review($0.status)) }) }
            }
            WidgetCard(title: "By Age", isLoading: loading) {
                let ages = DevelopmentStats.pullRequestAges(pulls)
                let colors: [String: Color] = ["Today": .green, "1–7 days": .blue, "8–30 days": .orange, "Over 30 days": .purple]
                DevBarList(bars: ages.map { DevChartBar(label: $0.label, value: $0.value, color: colors[$0.label] ?? .gray) })
            }
            WidgetCard(title: "By Repository", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(pulls) { $0.repo }))
            }
            WidgetCard(title: "By Author", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(pulls) { $0.author }))
            }
            WidgetCard(title: "Most Discussed", isLoading: loading) {
                let busiest = pulls.filter { $0.commentCount > 0 }.sorted { $0.commentCount > $1.commentCount }.prefix(6)
                if busiest.isEmpty { WidgetEmptyState("No comment counts to show.") }
                else { DevBarList(bars: busiest.map { DevChartBar(label: $0.title, value: $0.commentCount, color: .teal) }) }
            }
        }
    }
}

// MARK: Commits

private struct CommitWidgets: View {
    let commits: [DevCommit]
    let window: TimeInterval?
    let loading: Bool
    let maxHeight: CGFloat?

    private var days: Int { min(60, max(7, Int((window ?? 14 * 86_400) / 86_400))) }

    var body: some View {
        WidgetsSection(maxHeight: maxHeight) {
            WidgetCard(title: "Commits per Day", isLoading: loading) {
                if commits.isEmpty { WidgetEmptyState("No commits.") }
                else { DevDayCountChart(points: DevelopmentStats.commitsPerDay(commits, days: days), noun: "commit", color: .blue) }
            }
            WidgetCard(title: "By Repository", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(commits) { $0.repo }))
            }
            WidgetCard(title: "By Author", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(commits) { $0.author }))
            }
            WidgetCard(title: "By Weekday", isLoading: loading) {
                DevBarList(bars: DevelopmentStats.weekdays(commits.compactMap(\.date)).map {
                    DevChartBar(label: $0.label, value: $0.value, color: .indigo)
                })
            }
        }
    }
}

// MARK: Pipelines

private struct PipelineWidgets: View {
    let runs: [DevPipelineRun]
    let loading: Bool
    let maxHeight: CGFloat?

    var body: some View {
        WidgetsSection(maxHeight: maxHeight) {
            WidgetCard(title: "Outcomes", isLoading: loading) {
                let slices = DevelopmentStats.outcomes(runs)
                if slices.isEmpty { WidgetEmptyState("No runs.") } else {
                    VStack(alignment: .leading, spacing: 6) {
                        DevDonut(slices: slices.map { DevChartSlice(label: $0.outcome.rawValue, value: $0.count, color: DevChartPalette.outcome($0.outcome)) })
                        if let rate = DevelopmentStats.successRate(runs) {
                            Text("\(Int((rate * 100).rounded()))% of finished runs succeeded")
                                .appFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            WidgetCard(title: "Runs per Day", isLoading: loading) {
                let cells = DevelopmentStats.runsPerDay(runs, days: 14)
                if cells.isEmpty { WidgetEmptyState("No runs in the last two weeks.") } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Chart(Array(cells.enumerated()), id: \.offset) { _, cell in
                            BarMark(x: .value("Day", cell.day, unit: .day), y: .value("Runs", cell.value))
                                .foregroundStyle(DevChartPalette.outcome(cell.outcome))
                        }
                        .frame(height: 110)
                        WidgetChartLegend(items: DevelopmentStats.Outcome.allCases
                            .filter { outcome in cells.contains { $0.outcome == outcome } }
                            .map { ($0.rawValue, DevChartPalette.outcome($0)) })
                    }
                }
            }
            WidgetCard(title: "By Repository", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(runs) { $0.repo }))
            }
            WidgetCard(title: "Failures by Pipeline", isLoading: loading) {
                let failing = runs.filter { DevelopmentStats.Outcome($0) == .failed || $0.isFailing }
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(failing) { $0.pipeline }, color: .orange))
            }
            WidgetCard(title: "Slowest, Median Minutes", isLoading: loading) {
                let slow = DevelopmentStats.medianDurations(runs).prefix(6)
                if slow.isEmpty { WidgetEmptyState("No finished runs with a duration.") }
                else { DevBarList(bars: slow.map { DevChartBar(label: $0.pipeline, value: max(1, Int(($0.seconds / 60).rounded())), color: .indigo) }) }
            }
            WidgetCard(title: "Triggered By", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(runs) { $0.triggeredBy }))
            }
        }
    }
}

// MARK: Skills

private struct SkillWidgets: View {
    let skills: [SkillCatalog.Skill]
    let loading: Bool
    let maxHeight: CGFloat?

    var body: some View {
        WidgetsSection(maxHeight: maxHeight) {
            WidgetCard(title: "By Kind", isLoading: loading) {
                let slices = SkillCatalog.Kind.allCases.compactMap { kind -> DevChartSlice? in
                    let n = skills.filter { $0.kind == kind }.count
                    return n > 0 ? DevChartSlice(label: kind.rawValue, value: n, color: Self.color(kind)) : nil
                }
                if slices.isEmpty { WidgetEmptyState("Nothing found.") } else { DevDonut(slices: slices) }
            }
            WidgetCard(title: "By Source", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(skills) {
                    $0.source == SkillCatalog.userSource ? "This Mac" : $0.source
                }))
            }
            WidgetCard(title: "Most Bundled Files", isLoading: loading) {
                let rows = skills.filter { !$0.files.isEmpty }.sorted { $0.files.count > $1.files.count }.prefix(6)
                if rows.isEmpty { WidgetEmptyState("No skill ships files beside it.") }
                else { DevBarList(bars: rows.map { DevChartBar(label: $0.name, value: $0.files.count, color: .teal) }) }
            }
        }
    }

    static func color(_ kind: SkillCatalog.Kind) -> Color {
        switch kind {
        case .skill: .blue
        case .hook: .orange
        case .standard: .green
        }
    }
}

// MARK: Chart pieces

struct DevChartBar: Identifiable {
    let label: String
    let value: Int
    let color: Color
    var id: String { label }

    static func ranked(_ counts: [DevelopmentStats.Count], limit: Int = 6, color: Color? = nil) -> [DevChartBar] {
        counts.prefix(limit).enumerated().map { index, count in
            DevChartBar(label: count.label, value: count.value, color: color ?? DevChartPalette.color(at: index))
        }
    }
}

struct DevChartSlice: Identifiable {
    let label: String
    let value: Int
    let color: Color
    var id: String { label }
}

/// A short list of labelled horizontal bars, each with its figure.
struct DevBarList: View {
    let bars: [DevChartBar]

    var body: some View {
        if bars.isEmpty || bars.allSatisfy({ $0.value == 0 }) {
            WidgetEmptyState("Nothing to show.")
        } else {
            let top = max(1, bars.map(\.value).max() ?? 1)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(bars) { bar in
                    HStack(spacing: 6) {
                        Text(bar.label).appFont(.caption).lineLimit(1).truncationMode(.tail)
                            .frame(width: 96, alignment: .leading)
                        GeometryReader { proxy in
                            RoundedRectangle(cornerRadius: 2).fill(bar.color)
                                .frame(width: max(2, proxy.size.width * CGFloat(bar.value) / CGFloat(top)))
                        }
                        .frame(height: 10)
                        Text("\(bar.value)").appFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(bar.label), \(bar.value)")
                }
            }
        }
    }
}

struct DevDonut: View {
    let slices: [DevChartSlice]

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Chart(slices) { slice in
                SectorMark(angle: .value("Count", slice.value), innerRadius: .ratio(0.55), angularInset: 1)
                    .foregroundStyle(slice.color)
            }
            .frame(width: 110, height: 110)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(slices) { slice in
                    HStack(spacing: 5) {
                        Circle().fill(slice.color).frame(width: 8, height: 8)
                        Text(slice.label).appFont(.caption)
                        Text("\(slice.value)").appFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct DevDayCountChart: View {
    let points: [DevelopmentStats.DayCount]
    let noun: String
    var color: Color = .blue

    var body: some View {
        Chart(points, id: \.day) { point in
            BarMark(x: .value("Day", point.day, unit: .day), y: .value(noun.capitalized, point.value))
                .foregroundStyle(color)
        }
        .frame(height: 110)
        .accessibilityLabel("\(noun.capitalized) counts, \(points.reduce(0) { $0 + $1.value }) in total")
    }
}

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
        case .pullRequests: PullWidgets(pulls: model.chartPulls, loading: model.pulls.isLoading, maxHeight: maxHeight,
                                        pick: picker(.pullRequests))
        case .commits: CommitWidgets(commits: model.chartCommits, window: model.commitWindow,
                                     loading: model.commits.isLoading, maxHeight: maxHeight, pick: picker(.commits))
        case .pipelines: PipelineWidgets(runs: model.chartRuns, loading: model.runs.isLoading, maxHeight: maxHeight,
                                         pick: picker(.pipelines))
        case .skills: SkillWidgets(skills: model.chartSkills, loading: model.skills.isLoading, maxHeight: maxHeight,
                                   pick: picker(.skills))
        }
    }

    private func picker(_ segment: DevelopmentModel.Segment) -> DevChartPick {
        DevChartPick(selected: model.chartFilters[segment]) { [weak model] filter in
            model?.toggleChartFilter(filter, in: segment)
        }
    }
}

/// What a graph needs to filter the list: the bucket chosen, if any, and a
/// way to choose one or clear it again.
struct DevChartPick {
    var selected: DevChartFilter?
    var toggle: @MainActor (DevChartFilter) -> Void

    static let none = DevChartPick(selected: nil) { _ in }

    /// Whether a bar or wedge for `filter` stands out: every one does when
    /// nothing in its graph is chosen, otherwise only the chosen one.
    func isEmphasized(_ filter: DevChartFilter) -> Bool {
        guard let selected, selected.dimension == filter.dimension else { return true }
        return selected == filter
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
    let pick: DevChartPick

    var body: some View {
        WidgetsSection(maxHeight: maxHeight) {
            WidgetCard(title: "Opened per Week", isLoading: loading) {
                let weeks = DevelopmentStats.perWeek(pulls.compactMap(\.createdAt), weeks: 12)
                if weeks.allSatisfy({ $0.value == 0 }) { WidgetEmptyState("No pull requests with a creation date.") }
                else { DevDayCountChart(points: weeks, noun: "pull request", color: .blue, dimension: .openedWeek, pick: pick) }
            }
            WidgetCard(title: "Review Status", isLoading: loading) {
                let slices = DevelopmentStats.reviewStatuses(pulls)
                if slices.isEmpty { WidgetEmptyState("No pull requests.") }
                else { DevDonut(slices: slices.map { DevChartSlice(label: $0.status.rawValue, value: $0.count, color: DevChartPalette.review($0.status)) },
                             dimension: .reviewStatus, pick: pick) }
            }
            WidgetCard(title: "By Age", isLoading: loading) {
                let ages = DevelopmentStats.pullRequestAges(pulls)
                let colors: [String: Color] = ["Today": .green, "1–7 days": .blue, "8–30 days": .orange, "Over 30 days": .purple]
                DevBarList(bars: ages.map { DevChartBar(label: $0.label, value: $0.value, color: colors[$0.label] ?? .gray) },
                           dimension: .age, pick: pick)
            }
            WidgetCard(title: "By Repository", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(pulls) { $0.repo }), dimension: .repository, pick: pick)
            }
            WidgetCard(title: "By Author", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(pulls) { $0.author }), dimension: .author, pick: pick)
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
    let pick: DevChartPick

    private var days: Int { min(60, max(7, Int((window ?? 14 * 86_400) / 86_400))) }

    var body: some View {
        WidgetsSection(maxHeight: maxHeight) {
            WidgetCard(title: "Commits per Day", isLoading: loading) {
                if commits.isEmpty { WidgetEmptyState("No commits.") }
                else { DevDayCountChart(points: DevelopmentStats.commitsPerDay(commits, days: days), noun: "commit", color: .blue,
                                        dimension: .commitDay, pick: pick) }
            }
            WidgetCard(title: "By Repository", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(commits) { $0.repo }), dimension: .repository, pick: pick)
            }
            WidgetCard(title: "By Author", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(commits) { $0.author }), dimension: .author, pick: pick)
            }
            WidgetCard(title: "By Weekday", isLoading: loading) {
                DevBarList(bars: DevelopmentStats.weekdays(commits.compactMap(\.date)).map {
                    DevChartBar(label: $0.label, value: $0.value, color: .indigo)
                }, dimension: .weekday, pick: pick)
            }
        }
    }
}

// MARK: Pipelines

private struct PipelineWidgets: View {
    let runs: [DevPipelineRun]
    let loading: Bool
    let maxHeight: CGFloat?
    let pick: DevChartPick

    var body: some View {
        WidgetsSection(maxHeight: maxHeight) {
            WidgetCard(title: "Outcomes", isLoading: loading) {
                let slices = DevelopmentStats.outcomes(runs)
                if slices.isEmpty { WidgetEmptyState("No runs.") } else {
                    VStack(alignment: .leading, spacing: 6) {
                        DevDonut(slices: slices.map { DevChartSlice(label: $0.outcome.rawValue, value: $0.count, color: DevChartPalette.outcome($0.outcome)) },
                                 dimension: .outcome, pick: pick)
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
                        RunsPerDayChart(cells: cells, pick: pick)
                        WidgetChartLegend(items: DevelopmentStats.Outcome.allCases
                            .filter { outcome in cells.contains { $0.outcome == outcome } }
                            .map { ($0.rawValue, DevChartPalette.outcome($0)) })
                    }
                }
            }
            WidgetCard(title: "By Repository", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(runs) { $0.repo }), dimension: .repository, pick: pick)
            }
            WidgetCard(title: "Failures by Pipeline", isLoading: loading) {
                let failing = runs.filter { DevelopmentStats.Outcome($0) == .failed || $0.isFailing }
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(failing) { $0.pipeline }, color: .orange),
                           dimension: .failingPipeline, pick: pick)
            }
            WidgetCard(title: "Slowest, Median Minutes", isLoading: loading) {
                let slow = DevelopmentStats.medianDurations(runs).prefix(6)
                if slow.isEmpty { WidgetEmptyState("No finished runs with a duration.") }
                else { DevBarList(bars: slow.map { DevChartBar(label: $0.pipeline, value: max(1, Int(($0.seconds / 60).rounded())), color: .indigo) },
                                  dimension: .pipeline, pick: pick) }
            }
            WidgetCard(title: "Triggered By", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(runs) { $0.triggeredBy }), dimension: .triggeredBy, pick: pick)
            }
        }
    }
}

// MARK: Skills

private struct SkillWidgets: View {
    let skills: [SkillCatalog.Skill]
    let loading: Bool
    let maxHeight: CGFloat?
    let pick: DevChartPick

    var body: some View {
        WidgetsSection(maxHeight: maxHeight) {
            WidgetCard(title: "By Kind", isLoading: loading) {
                let slices = SkillCatalog.Kind.allCases.compactMap { kind -> DevChartSlice? in
                    let n = skills.filter { $0.kind == kind }.count
                    return n > 0 ? DevChartSlice(label: kind.rawValue, value: n, color: Self.color(kind)) : nil
                }
                if slices.isEmpty { WidgetEmptyState("Nothing found.") } else { DevDonut(slices: slices, dimension: .skillKind, pick: pick) }
            }
            WidgetCard(title: "By Source", isLoading: loading) {
                DevBarList(bars: DevChartBar.ranked(DevelopmentStats.ranked(skills) {
                    DevChartFilter.skillSourceLabel($0.source)
                }), dimension: .skillSource, pick: pick)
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

/// A short list of labelled horizontal bars, each with its figure. With a
/// dimension, each bar is a button that narrows the list to its bucket, and
/// clicking it again shows everything.
struct DevBarList: View {
    let bars: [DevChartBar]
    var dimension: DevChartFilter.Dimension?
    var pick: DevChartPick = .none

    var body: some View {
        if bars.isEmpty || bars.allSatisfy({ $0.value == 0 }) {
            WidgetEmptyState("Nothing to show.")
        } else {
            let top = max(1, bars.map(\.value).max() ?? 1)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(bars) { bar in
                    if let dimension {
                        let filter = DevChartFilter(dimension, value: bar.label)
                        let chosen = pick.selected == filter
                        Button { pick.toggle(filter) } label: { row(bar, top: top) }
                            .buttonStyle(.plain)
                            .disabled(bar.value == 0)
                            .opacity(pick.isEmphasized(filter) ? 1 : 0.4)
                            .help(chosen ? "Show all again" : "Show only \(bar.label)")
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                            .accessibilityHint(chosen ? "Shows all again" : "Shows only this in the list")
                    } else {
                        row(bar, top: top)
                    }
                }
            }
        }
    }

    private func row(_ bar: DevChartBar, top: Int) -> some View {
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
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(bar.label), \(bar.value)")
    }
}

/// A donut with its legend. With a dimension, clicking a wedge or its legend
/// entry narrows the list to it, and clicking it again shows everything.
struct DevDonut: View {
    let slices: [DevChartSlice]
    var dimension: DevChartFilter.Dimension?
    var pick: DevChartPick = .none

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Chart(slices) { slice in
                SectorMark(angle: .value("Count", slice.value), innerRadius: .ratio(0.55), angularInset: 1)
                    .foregroundStyle(slice.color)
                    .opacity(emphasized(slice) ? 1 : 0.35)
            }
            // A click on a wedge toggles the filter for it.
            .chartGesture { proxy in
                SpatialTapGesture().onEnded { tap in
                    let size = proxy.plotSize
                    if let value = DevChartHit.angleValue(at: tap.location, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                                          total: slices.reduce(0) { $0 + $1.value }) {
                        pickWedge(value)
                    }
                }
            }
            .frame(width: 110, height: 110)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(slices) { slice in
                    if let dimension {
                        let filter = DevChartFilter(dimension, value: slice.label)
                        let chosen = pick.selected == filter
                        Button { pick.toggle(filter) } label: { legend(slice) }
                            .buttonStyle(.plain)
                            .opacity(emphasized(slice) ? 1 : 0.5)
                            .help(chosen ? "Show all again" : "Show only \(slice.label)")
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                    } else {
                        legend(slice)
                    }
                }
            }
        }
    }

    private func legend(_ slice: DevChartSlice) -> some View {
        HStack(spacing: 5) {
            Circle().fill(slice.color).frame(width: 8, height: 8)
            Text(slice.label).appFont(.caption)
            Text("\(slice.value)").appFont(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func emphasized(_ slice: DevChartSlice) -> Bool {
        guard let dimension else { return true }
        return pick.isEmphasized(DevChartFilter(dimension, value: slice.label))
    }

    private func pickWedge(_ value: Double) {
        guard let dimension,
              let label = DevChartHit.slice(at: value, counts: slices.map { ($0.label, $0.value) }) else { return }
        pick.toggle(DevChartFilter(dimension, value: label))
    }
}

/// Bars per day or week. With a dimension, clicking a bar narrows the list
/// to that day or week, and clicking it again shows everything.
struct DevDayCountChart: View {
    let points: [DevelopmentStats.DayCount]
    let noun: String
    var color: Color = .blue
    var dimension: DevChartFilter.Dimension?
    var pick: DevChartPick = .none

    var body: some View {
        Chart(points, id: \.day) { point in
            BarMark(x: .value("Day", point.day, unit: dimension == .openedWeek ? .weekOfYear : .day),
                    y: .value(noun.capitalized, point.value))
                .foregroundStyle(color)
                .opacity(emphasized(point.day) ? 1 : 0.35)
        }
        // A click selects the bar under the pointer, which toggles the filter.
        .chartXSelection(value: Binding<Date?>(get: { nil }, set: { date in date.map(pickBar) }))
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { tap in proxy.selectXValue(at: tap.location.x) }
        }
        .frame(height: 110)
        .accessibilityLabel("\(noun.capitalized) counts, \(points.reduce(0) { $0 + $1.value }) in total")
    }

    private func emphasized(_ day: Date) -> Bool {
        guard let dimension else { return true }
        return pick.isEmphasized(.dated(dimension, start: day))
    }

    private func pickBar(_ date: Date) {
        guard let dimension, let day = DevChartHit.bucket(at: date, starts: points.map(\.day),
                                                                        unit: dimension == .openedWeek ? .weekOfYear : .day) else { return }
        pick.toggle(.dated(dimension, start: day))
    }
}

/// Pipeline runs per day, stacked by outcome; a click on a day's bar narrows
/// the list to that day.
struct RunsPerDayChart: View {
    let cells: [DevelopmentStats.DayOutcome]
    let pick: DevChartPick

    var body: some View {
        Chart(Array(cells.enumerated()), id: \.offset) { _, cell in
            BarMark(x: .value("Day", cell.day, unit: .day), y: .value("Runs", cell.value))
                .foregroundStyle(DevChartPalette.outcome(cell.outcome))
                .opacity(pick.isEmphasized(.dated(.runDay, start: cell.day)) ? 1 : 0.35)
        }
        .chartXSelection(value: Binding<Date?>(get: { nil }, set: { date in
            guard let date, let day = DevChartHit.bucket(at: date, starts: cells.map(\.day)) else { return }
            pick.toggle(.dated(.runDay, start: day))
        }))
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { tap in proxy.selectXValue(at: tap.location.x) }
        }
        .frame(height: 110)
    }
}

/// The token that says a graph is narrowing the list, with a button that
/// clears it. It shows whether or not the graphs are, so a hidden filter can
/// always be seen and cleared.
struct DevChartFilterBar: View {
    @ObservedObject var model: DevelopmentModel

    var body: some View {
        if model.segment != .repos, let filter = model.chartFilter {
            HStack(spacing: 8) {
                Text("Showing only").foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Image(systemName: "chart.bar.xaxis").accessibilityHidden(true)
                    Text(filter.title).lineLimit(1).truncationMode(.middle)
                    Button {
                        model.clearChartFilter(in: model.segment)
                    } label: {
                        Label("Clear Filter", systemImage: "xmark.circle.fill")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Clear the graph filter and show everything")
                    .accessibilityLabel("Clear filter, \(filter.title)")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.15), in: Capsule())
                .accessibilityElement(children: .contain)
                Spacer(minLength: 0)
            }
            .appFont(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}

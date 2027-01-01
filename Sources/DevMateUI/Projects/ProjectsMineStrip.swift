import DevMateCore
import SwiftUI

/// What sits above the list in every view: the app's own header on Mine, the
/// tiles, the filter bar a tile leaves behind, and the charts. The tiles and
/// charts always count the signed-in person's items, so Recent, Queries and
/// Board keep the same summary Mine shows.
struct ProjectsMineStrip: View {
    @ObservedObject var model: ProjectsModel
    let header: AnyView?
    @AppStorage(DevMateGraphs.projectsChartsShownKey) private var showsWidgets = true

    var body: some View {
        VStack(spacing: 0) {
            if model.mode == .mine, let header { header }
            ProjectsTileBar(model: model, showsWidgets: $showsWidgets)
            if let tile = model.tile { ProjectsTileFilterBar(model: model, tile: tile) }
            if showsWidgets { ProjectsWidgetStrip(model: model) }
            Divider()
        }
    }
}

/// One tile per filter, each with its count. Choosing one filters Mine to it;
/// choosing it again clears it. The tiles share the width, and scroll only
/// when the window is too narrow for them all.
struct ProjectsTileBar: View {
    @ObservedObject var model: ProjectsModel
    @Binding var showsWidgets: Bool
    @Environment(\.devMateGraphsButtonHidden) private var graphsButtonHidden
    @Environment(\.devMateFontScale) private var scale

    var body: some View {
        let stats = model.tileStats
        let graphs = model.tileGraphs(stats)
        let tiles = WorkItemTile.allCases.filter { $0 != .issues || stats.count(.issues) > 0 }
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                row(tiles, stats, graphs, shown: Set(tiles))
                // Too narrow for one row of graphs: two rows keep them all.
                VStack(spacing: 8) {
                    row(Array(tiles.prefix(4)), stats, graphs, shown: Set(tiles))
                    if tiles.count > 4 { row(Array(tiles.dropFirst(4)), stats, graphs, shown: Set(tiles)) }
                }
                ScrollView(.horizontal) { row(tiles, stats, graphs, shown: [.assignedToMe]).padding(.vertical, 2) }
                    .scrollIndicators(.hidden)
            }
            if !graphsButtonHidden {
                Button {
                    showsWidgets.toggle()
                } label: {
                    Image(systemName: showsWidgets ? "chevron.up" : "chart.pie")
                }
                .buttonStyle(.borderless)
                .help(showsWidgets ? "Hide the charts" : "Show the charts")
                .accessibilityLabel(showsWidgets ? "Hide charts" : "Show charts")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func row(_ tiles: [WorkItemTile], _ stats: WorkItemStats, _ graphs: [WorkItemTile: DevTileGraph],
                     shown: Set<WorkItemTile>) -> some View {
        DevTileRow {
            ForEach(tiles) { tile in
                let isOn = model.tile == tile
                let hasGraph = shown.contains(tile)
                DevMetricTile(tile.title, value: stats.count(tile), detail: tile == .assignedToMe ? model.currentPlanText() : nil,
                              graph: hasGraph ? graphs[tile] ?? .none : .none, isOn: isOn,
                              help: isOn ? "Show everything again" : "Show only \(tile.title.lowercased())") {
                    model.tile = isOn ? nil : tile
                }
                .devTileShare(minimum: (tile == .assignedToMe ? 330 : hasGraph ? 166 : 136) * CGFloat(scale),
                              weight: tile == .assignedToMe ? 2 : 1)
            }
        }
    }
}

/// "Showing X" with Clear Filter, so a filtered Mine says why it is short.
struct ProjectsTileFilterBar: View {
    @ObservedObject var model: ProjectsModel
    let tile: WorkItemTile

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(.tint)
            Text("Showing \(tile.title)").devFont(.callout, weight: .semibold)
            Button("Clear Filter") { model.tile = nil }
                .buttonStyle(.link)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.08))
    }
}

/// The rows a bar chart draws: each label with its own count, in order, and
/// the bar's share of the largest. One row per label, so a label can never
/// sit beside another row's bar.
struct ProjectsBarRow: Identifiable, Equatable {
    let label: String
    let count: Int
    let fraction: Double
    let index: Int
    var id: String { label }

    static func rows(_ counts: [WorkItemStats.Count], limit: Int) -> [ProjectsBarRow] {
        let shown = Array(counts.prefix(limit))
        let top = max(1, shown.map(\.count).max() ?? 1)
        return shown.enumerated().map { index, count in
            ProjectsBarRow(label: count.label, count: count.count, fraction: Double(count.count) / Double(top), index: index)
        }
    }
}

/// How the charts share the width: every card takes one unit of at least
/// `minUnitWidth`, the cards split into the fewest even rows, and each row
/// spans the whole width. Pure, so the tests and the view agree.
enum ProjectsWidgetLayout {
    static let spacing: CGFloat = 12
    static let minUnitWidth: CGFloat = 240
    /// The most rows a top list shows; the row's tallest card sets how many
    /// fit beside it.
    static let listRows = 8

    static func rows(cards: Int, width: CGFloat) -> [[Int]] {
        let units = WidgetRowLayout.unitsPerRow(width: width, spacing: spacing, minUnitWidth: minUnitWidth)
        return WidgetRowPacking.rows(spans: Array(repeating: 1, count: cards), unitsPerRow: units,
                                     fullRow: WidgetRowLayout.fullRow)
    }
}

/// By project, By Type and the rollup as labelled
/// bars, and the top lists, laid out across the whole width and reflowed as
/// the window changes.
struct ProjectsWidgetStrip: View {
    @ObservedObject var model: ProjectsModel

    var body: some View {
        let kinds = model.kindCounts
        let projects = model.projectCounts
        let rollup = model.rollupCounts
        let lists = model.topLists(limit: ProjectsWidgetLayout.listRows)
        if !(projects.isEmpty && kinds.isEmpty && lists.isEmpty) {
            WidgetRowLayout(spacing: ProjectsWidgetLayout.spacing, minUnitWidth: ProjectsWidgetLayout.minUnitWidth) {
                if !projects.isEmpty {
                    widget("By \(model.vocabulary.container)") {
                        bars(projects, chosen: model.chosenProject) { model.chosenProject = $0 }
                    }
                }
                if !kinds.isEmpty {
                    widget("By Type") {
                        bars(kinds, chosen: model.query.kinds.count == 1 ? model.query.kinds.first : nil) {
                            model.query.kinds = $0.map { [$0] } ?? []
                        }
                    }
                }
                if !rollup.isEmpty, let type = model.configuration.rollupType {
                    widget("By \(type)") { bars(rollup, chosen: model.query.rollup) { model.query.rollup = $0 } }
                }
                ForEach(lists) { list in widget(list.title) { topList(list) } }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
    }

    private func widget<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).devFont(.caption, weight: .semibold).foregroundStyle(.secondary)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    /// Label, bar and count on one grid row each. A row is a button that
    /// narrows the list to what it counts, and clicking it again shows
    /// everything.
    private func bars(_ counts: [WorkItemStats.Count], chosen: String?,
                      choose: @escaping (String?) -> Void) -> some View {
        let limit = ProjectsWidgetLayout.listRows
        // The chosen row always shows, even when it is not among the largest.
        var shown = Array(counts.prefix(limit))
        if let chosen, !shown.contains(where: { $0.label == chosen }), let row = counts.first(where: { $0.label == chosen }) {
            shown[shown.count - 1] = row
        }
        return VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                ForEach(ProjectsBarRow.rows(shown, limit: limit)) { row in
                    let isChosen = chosen == row.label
                    GridRow {
                        Text(row.label).devFont(.caption, weight: isChosen ? .semibold : nil).lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: 220, alignment: .leading)
                        GeometryReader { proxy in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.accentColor.opacity(chosen != nil && !isChosen ? 0.35 : 1))
                                .frame(width: max(3, proxy.size.width * row.fraction))
                                .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(minWidth: 40, maxWidth: .infinity)
                        .frame(height: 12)
                        Text("\(row.count)").devFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .fixedSize()
                            .gridColumnAlignment(.trailing)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { choose(isChosen ? nil : row.label) }
                    .help(isChosen ? "Show everything again" : "Show only \(row.label)")
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(row.label), \(row.count)")
                    .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { choose(isChosen ? nil : row.label) }
                }
            }
            if counts.count > shown.count {
                Text("and \(counts.count - shown.count) more").devFont(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func topList(_ list: WidgetList) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(list.items) { item in
                Button { model.openLightbox(item.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.title).devFont(.caption).lineLimit(1).truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: "#\(item.number) \(item.title)"))
            }
            if list.total > list.items.count {
                Button("Show all \(list.total)") { model.tile = list.tile }
                    .buttonStyle(.link).devFont(.caption)
            }
        }
    }
}

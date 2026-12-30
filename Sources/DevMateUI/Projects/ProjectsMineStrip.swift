import Charts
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

    var body: some View {
        let stats = model.tileStats
        let tiles = WorkItemTile.allCases.filter { $0 != .issues || stats.count(.issues) > 0 }
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    ForEach(tiles) { tile in button(tile, count: stats.count(tile), fills: true) }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(tiles) { tile in button(tile, count: stats.count(tile), fills: false) }
                    }
                    .padding(.vertical, 2)
                }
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

    private func button(_ tile: WorkItemTile, count: Int, fills: Bool) -> some View {
        let isOn = model.tile == tile
        return Button {
            model.tile = isOn ? nil : tile
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(count)").appFont(fixed: 20, weight: .semibold).monospacedDigit()
                Text(tile.title).devFont(.caption).lineLimit(1)
            }
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minWidth: 112, maxWidth: fills ? .infinity : nil, alignment: .leading)
            .background(isOn ? Color.accentColor : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(tile.title), \(count)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(isOn ? "Show everything again" : "Show only \(tile.title.lowercased())")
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

/// By State as a donut with its legend, By Type and the rollup as labelled
/// bars, and the top lists, laid out across the whole width and reflowed as
/// the window changes.
struct ProjectsWidgetStrip: View {
    @ObservedObject var model: ProjectsModel

    var body: some View {
        let states = model.stateCounts
        let kinds = model.kindCounts
        let rollup = model.rollupCounts
        let lists = model.topLists(limit: ProjectsWidgetLayout.listRows)
        if !(states.isEmpty && kinds.isEmpty && lists.isEmpty) {
            WidgetRowLayout(spacing: ProjectsWidgetLayout.spacing, minUnitWidth: ProjectsWidgetLayout.minUnitWidth) {
                if !states.isEmpty { widget("By \(model.vocabulary.state)") { stateDonut(states) } }
                if !kinds.isEmpty { widget("By Type") { bars(kinds, filtersKind: true) } }
                if !rollup.isEmpty, let type = model.configuration.rollupType {
                    widget("By \(type)") { bars(rollup, filtersKind: false) }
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

    private func stateDonut(_ counts: [WorkItemStats.Count]) -> some View {
        let shown = Array(counts.prefix(8))
        return HStack(alignment: .center, spacing: 12) {
            Chart(shown) { count in
                SectorMark(angle: .value("Items", count.count), innerRadius: .ratio(0.6), angularInset: 1)
                    .foregroundStyle(by: .value("State", count.label))
            }
            .chartForegroundStyleScale(domain: shown.map(\.label),
                                       range: shown.indices.map { DevChartPalette.color(at: $0) })
            .chartLegend(.hidden)
            .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 3) {
                if let current = model.currentPlanText() {
                    Text("Current: \(current)").devFont(.caption).lineLimit(1).foregroundStyle(.secondary)
                }
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, count in
                    HStack(spacing: 6) {
                        Circle().fill(DevChartPalette.color(at: index)).frame(width: 8, height: 8)
                        Text(count.label).devFont(.caption).lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(count.count)").devFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: 240, alignment: .leading)
            Spacer(minLength: 0)
        }
    }

    /// Label, bar and count on one grid row each. A bar of By Type is a
    /// button that narrows the list to that type, and clicking it again
    /// shows every type.
    private func bars(_ counts: [WorkItemStats.Count], filtersKind: Bool) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(ProjectsBarRow.rows(counts, limit: ProjectsWidgetLayout.listRows)) { row in
                let chosen = filtersKind && model.query.kinds == [row.label]
                GridRow {
                    Text(row.label).devFont(.caption).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(chosen ? Color.accentColor : Color.primary)
                        .frame(maxWidth: 160, alignment: .leading)
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.accentColor.opacity(filtersKind && !model.query.kinds.isEmpty && !chosen ? 0.35 : 1))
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
                .onTapGesture {
                    guard filtersKind else { return }
                    model.query.kinds = chosen ? [] : [row.label]
                }
                .help(filtersKind ? (chosen ? "Show every type again" : "Show only \(row.label)") : row.label)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(row.label), \(row.count)")
                .accessibilityAddTraits(filtersKind ? .isButton : [])
            }
        }
    }

    private func topList(_ list: WidgetList) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(list.items) { item in
                Button { model.openLightbox(item.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "\(item.number)").devFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                        Text(item.title).devFont(.caption).lineLimit(1).truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.title)
            }
            if list.total > list.items.count {
                Button("Show all \(list.total)") { model.tile = list.tile }
                    .buttonStyle(.link).devFont(.caption)
            }
        }
    }
}

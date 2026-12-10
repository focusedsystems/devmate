import Charts
import DevMateCore
import SwiftUI

/// What sits above Mine's list: the app's own header, the tiles, the filter
/// bar a tile leaves behind, and the widgets.
struct ProjectsMineStrip: View {
    @ObservedObject var model: ProjectsModel
    let header: AnyView?
    @AppStorage(DevMateGraphs.projectsChartsShownKey) private var showsWidgets = true

    var body: some View {
        VStack(spacing: 0) {
            if let header { header }
            ProjectsTileBar(model: model, showsWidgets: $showsWidgets)
            if let tile = model.tile { ProjectsTileFilterBar(model: model, tile: tile) }
            if showsWidgets { ProjectsWidgetStrip(model: model) }
            Divider()
        }
    }
}

/// One tile per filter, each with its count. Choosing one filters Mine to it;
/// choosing it again clears it.
struct ProjectsTileBar: View {
    @ObservedObject var model: ProjectsModel
    @Binding var showsWidgets: Bool
    @Environment(\.devMateGraphsButtonHidden) private var graphsButtonHidden

    var body: some View {
        let stats = model.tileStats
        let tiles = WorkItemTile.allCases.filter { $0 != .issues || stats.count(.issues) > 0 }
        HStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(tiles) { tile in
                        let isOn = model.tile == tile
                        Button {
                            model.tile = isOn ? nil : tile
                        } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("\(stats.count(tile))").appFont(fixed: 20, weight: .semibold).monospacedDigit()
                                Text(tile.title).devFont(.caption).lineLimit(1)
                            }
                            .foregroundStyle(isOn ? Color.white : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .frame(minWidth: 96, alignment: .leading)
                            .background(isOn ? Color.accentColor : Color.primary.opacity(0.07),
                                        in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(tile.title), \(stats.count(tile))")
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .help(isOn ? "Show everything again" : "Show only \(tile.title.lowercased())")
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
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

/// By State as a donut, By Type as bars, the rollup, and the top lists.
struct ProjectsWidgetStrip: View {
    @ObservedObject var model: ProjectsModel

    var body: some View {
        let states = model.stateCounts
        let kinds = model.kindCounts
        let rollup = model.rollupCounts
        let lists = model.topLists()
        if !(states.isEmpty && kinds.isEmpty && lists.isEmpty) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    if !states.isEmpty { widget("By \(model.vocabulary.state)") { stateDonut(states) } }
                    if kinds.count > 0 { widget("By Type") { bars(kinds) } }
                    if !rollup.isEmpty, let type = model.configuration.rollupType { widget("By \(type)") { bars(rollup) } }
                    ForEach(lists) { list in widget(list.title) { topList(list) } }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func widget<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).devFont(.caption, weight: .semibold).foregroundStyle(.secondary)
            content()
        }
        .padding(10)
        .frame(width: 250, height: 150, alignment: .topLeading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func stateDonut(_ counts: [WorkItemStats.Count]) -> some View {
        HStack(spacing: 10) {
            Chart(counts.prefix(8)) { count in
                SectorMark(angle: .value("Items", count.count), innerRadius: .ratio(0.6), angularInset: 1)
                    .foregroundStyle(by: .value("State", count.label))
            }
            .chartLegend(.hidden)
            .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 2) {
                if let current = model.currentPlanText() {
                    Text("Current: \(current)").devFont(.caption).lineLimit(1).foregroundStyle(.secondary)
                }
                ForEach(counts.prefix(5)) { count in
                    Text("\(count.count)  \(count.label)").devFont(.caption).lineLimit(1).monospacedDigit()
                }
            }
        }
    }

    private func bars(_ counts: [WorkItemStats.Count]) -> some View {
        Chart(counts.prefix(5)) { count in
            BarMark(x: .value("Items", count.count), y: .value("Name", count.label))
                .foregroundStyle(Color.accentColor)
                .annotation(position: .trailing) { Text("\(count.count)").devFont(.caption).monospacedDigit() }
        }
        .chartXAxis(.hidden)
        .chartYAxis { AxisMarks { _ in AxisValueLabel().font(.caption) } }
    }

    private func topList(_ list: WidgetList) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(list.items) { item in
                Button { model.openLightbox(item.id) } label: {
                    Text("\(item.number)  \(item.title)").devFont(.caption).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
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

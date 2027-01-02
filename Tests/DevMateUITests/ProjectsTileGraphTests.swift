import DevMateCore
import SwiftUI
import XCTest
@testable import DevMateUI

@MainActor
final class ProjectsTileGraphTests: XCTestCase {
    private func item(_ number: Int, state: String = "Active", created: Date? = nil, updated: Date? = nil, due: Date? = nil) -> WorkItem {
        var item = WorkItem(container: "alpha", number: number, title: "Item \(number)", stateName: state, people: [WorkPerson(id: "me")],
                            createdAt: created, updatedAt: updated)
        item.dueDate = due
        return item
    }

    private func model(_ items: [WorkItem]) -> ProjectsModel {
        struct Host: ProjectsProvider {
            var vocabulary: ProjectsVocabulary { .generic }
            var features: ProjectFeatures { [] }
            func items(in container: String) async throws -> [WorkItem] { [] }
            func item(container: String, number: Int) async throws -> WorkItem { throw ProjectsProviderError("No such item.") }
        }
        let model = ProjectsModel(provider: Host(), configuration: ProjectsConfiguration(containers: ["alpha"]),
                                  defaults: UserDefaults(suiteName: "devmate.tests." + UUID().uuidString)!)
        model.setPersonForTesting("me")
        model.items = items
        model.mode = .mine
        return model
    }

    private func bars(_ graph: DevTileGraph?) -> [Int] { if case .bars(let bars)? = graph { bars.map(\.count) } else { [] } }

    func testEachWeekTileIsTheSumOfItsDays() {
        let calendar = Calendar.current
        let now = calendar.date(bySettingHour: 15, minute: 0, second: 0, of: Date())!
        func day(_ ago: Int, hour: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: -ago, to: now)!)!
        }
        // The seventh day back is out, even in the hours a rolling week has.
        let items = [item(1, created: day(0, hour: 1)), item(2, created: day(0, hour: 14)), item(3, created: day(2, hour: 23)),
                     item(4, created: day(6, hour: 0)), item(5, created: day(7, hour: 23)), item(6)]
        let stats = WorkItemStats(items, now: now)
        let drawn = bars(model(items).tileGraphs(stats, now: now)[.newThisWeek])
        XCTAssertEqual(drawn, [1, 0, 0, 0, 1, 0, 2])
        XCTAssertEqual(drawn.reduce(0, +), stats.count(.newThisWeek))
    }

    func testLateAndQuietItemsAreGroupedByAge() {
        let now = Date()
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
        let items = [item(1, updated: ago(1), due: ago(2)), item(2, updated: ago(31), due: ago(10)), item(3, updated: ago(70), due: ago(40)),
                     item(4, updated: ago(200), due: ago(100)), item(5, updated: ago(0), due: ago(-3))]
        let stats = WorkItemStats(items, now: now)
        let graphs = model(items).tileGraphs(stats, now: now)
        XCTAssertEqual(bars(graphs[.overdue]), [1, 1, 2])
        XCTAssertEqual(bars(graphs[.stale]), [1, 1, 1])
        XCTAssertEqual(bars(graphs[.stale]).reduce(0, +), stats.count(.stale))
    }

    func testStatesFollowTheWorkAndFilterTheList() {
        let states = ["Active", "Active", "Active", "New", "New", "Resolved", "Testing", "Testing", "Waiting"]
        let model = model(states.enumerated().map { item($0.offset + 1, state: $0.element) })
        XCTAssertEqual(model.stateSegments.map { "\($0.label) \($0.count)" }, ["New 2", "Active 3", "Testing 2", "Other 2"])
        XCTAssertNotEqual(model.stateSegments[1].color, model.stateSegments[2].color)
        for segment in model.stateSegments {
            model.chooseState(segment.label)
            XCTAssertEqual(model.chosenState, segment.label)
            XCTAssertEqual(model.visible.count, segment.count, segment.label)
            model.chooseState(segment.label)
            XCTAssertEqual(model.visible.count, states.count)
        }
    }

    func testEmptyTilesDrawNothing() {
        let graphs = model([item(1)]).tileGraphs(WorkItemStats([item(1)]))
        XCTAssertEqual(bars(graphs[.overdue]), [])
        XCTAssertNil(graphs[.blocked])
    }

    func testATileCanShowTextAndReadItInFull() {
        let bars: DevTileGraph = .bars([.init("M", name: "Monday", count: 59_200_000, text: "59.2M"), .init("T", name: "Tuesday", count: 7)])
        let tile = DevMetricTile("Tokens", value: "59.2M", spokenValue: "59,200,000", graph: bars) {}
        XCTAssertEqual(tile.spokenLabel, "Tokens, 59,200,000")
        XCTAssertEqual(tile.spoken, "Monday 59.2M, Tuesday 7")
        XCTAssertEqual(DevMetricTile("Share", value: "16%") {}.spokenLabel, "Share, 16%")
        XCTAssertEqual(DevMetricTile("Items", value: 1_200) {}.spokenLabel, "Items, \(1_200.formatted())")
    }

    func testSmallPartsStayInsideTheBar() {
        for counts in [[99, 1], [1, 400, 1, 1], [5, 5], [1], [0, 3]] {
            let widths = SegmentGraph.widths(counts, in: 200)
            XCTAssertEqual(widths.reduce(0, +) + CGFloat(counts.count - 1) * 2, 200, accuracy: 0.01, "\(counts)")
            XCTAssertGreaterThanOrEqual(widths.min() ?? 0, 4, "\(counts)")
        }
        XCTAssertEqual(SegmentGraph.widths([5, 5], in: 202), [100, 100])
    }

    func testCrowdedBarLabelsAreThinnedOut() {
        XCTAssertEqual(BarGraph.labelStep(["M", "T", "W"], pitch: 12), 1)
        XCTAssertEqual(BarGraph.labelStep(["10", "11", "12"], pitch: 12), 2)
        XCTAssertEqual(BarGraph.labelStep(["<1w", "1-4w", ">4w"], pitch: 28), 1)
    }

    func testARowAsksForWhatItsTilesNeed() {
        func width(_ value: String, detail: String? = nil) -> CGFloat {
            NSHostingView(rootView: DevTileRow { DevMetricTile("Tokens", value: value, detail: detail) {} }.fixedSize()).fittingSize.width
        }
        XCTAssertGreaterThan(width("1,234,567,890"), width("7") + 40)
        // A long name can be cut short, so it does not take the row.
        XCTAssertEqual(width("7", detail: String(repeating: "name ", count: 60)), DevTileRow.mostForContent)
    }

    func testALongLegendKeepsTheTilesPadding() {
        let parts = (1...4).map { DevTileGraph.Segment("Example part \($0)", count: 1_000 * $0, color: .pink) }
        let tile = DevMetricTile("Kinds", value: 10_000, graph: .segments(parts, chosen: nil) { _ in }) {}
        func width(_ view: some View) -> CGFloat { NSHostingView(rootView: view.fixedSize()).fittingSize.width }
        let needed = width(tile)
        XCTAssertGreaterThan(needed, DevTileRow.mostForContent, "the legend has to be long enough to matter")
        XCTAssertGreaterThanOrEqual(width(DevTileRow { tile }) + 0.5, needed)
    }
}

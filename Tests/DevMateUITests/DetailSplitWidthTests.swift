@testable import DevMateUI
import SwiftUI
import XCTest

final class DetailSplitWidthTests: XCTestCase {
    private typealias Split = DetailSplitView<EmptyView, EmptyView>

    func testTheListOpensAtAQuarterOfTheWidth() {
        let detail = Split.detailWidth(total: 1600, fraction: 0, fit: 300, minLeading: 340, minTrailing: 480)
        XCTAssertEqual(1600 - detail, 400)
    }

    func testTheListOpensWideEnoughForItsFilterRows() {
        let detail = Split.detailWidth(total: 1160, fraction: 0, fit: 372, minLeading: 340, minTrailing: 480)
        XCTAssertEqual(1160 - detail, 372)
    }

    func testTheListNeverOpensBelowItsMinimum() {
        let detail = Split.detailWidth(total: 1000, fraction: 0, fit: 0, minLeading: 340, minTrailing: 480)
        XCTAssertEqual(1000 - detail, 340)
    }

    func testADraggedWidthIsKept() {
        let detail = Split.detailWidth(total: 1600, fraction: 0.5, fit: 400, minLeading: 340, minTrailing: 480)
        XCTAssertEqual(detail, 800)
    }

    func testTheDetailKeepsItsMinimumInANarrowWindow() {
        let detail = Split.detailWidth(total: 700, fraction: 0, fit: 400, minLeading: 340, minTrailing: 480)
        XCTAssertEqual(detail, 480)
    }
}

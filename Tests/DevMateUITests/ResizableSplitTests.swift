import XCTest
@testable import DevMateUI

final class ResizableSplitTests: XCTestCase {
    func testStartsAtFortyFivePercent() {
        XCTAssertEqual(ResizableSplit<EmptyViewStub, EmptyViewStub>.defaultFraction, 0.45)
    }

    func testClampKeepsBothPanesTheirMinimum() {
        typealias Split = ResizableSplit<EmptyViewStub, EmptyViewStub>
        XCTAssertEqual(Split.clamped(0.01, height: 600), Double(Split.minimumPane / 600), accuracy: 0.0001)
        XCTAssertEqual(Split.clamped(0.99, height: 600), 1 - Double(Split.minimumPane / 600), accuracy: 0.0001)
        XCTAssertEqual(Split.clamped(0.5, height: 600), 0.5)
        XCTAssertEqual(Split.clamped(0.9, height: 200), 0.45, "a pane too short to split keeps the default")
    }
}

import SwiftUI
typealias EmptyViewStub = EmptyView

import AppKit
import SwiftUI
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

    /// The divider dragged down, up and reset in a window that is never shown.
    /// Such a window delivers no events of its own, so the press goes to the
    /// view the hit test finds, and the drag to that same view, as AppKit does.
    @MainActor
    func testDraggingTheDividerMovesItBothWays() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let host = NSHostingView(rootView: ResizableSplit { Color.gray } bottom: { Color.blue })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 809), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        func settle() {
            for _ in 0..<3 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        }
        func handle(in view: NSView) -> SplitHandle.HandleView? {
            (view as? SplitHandle.HandleView) ?? view.subviews.lazy.compactMap(handle(in:)).first
        }
        func centre() throws -> CGFloat {
            let view = try XCTUnwrap(handle(in: host))
            return view.convert(NSPoint(x: 0, y: view.bounds.midY), to: nil).y
        }
        var pressed: NSView?
        func send(_ type: NSEvent.EventType, _ y: CGFloat, clicks: Int = 1) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 200, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
            switch type {
            case .leftMouseDown:
                let root = try XCTUnwrap(host.superview)
                pressed = host.hitTest(root.convert(event.locationInWindow, from: nil))
                XCTAssertTrue(pressed is SplitHandle.HandleView, "the press went to \(String(describing: pressed))")
                pressed?.mouseDown(with: event)
            case .leftMouseDragged: pressed?.mouseDragged(with: event)
            default: pressed?.mouseUp(with: event)
            }
            settle()
        }
        settle()
        let start = try centre()
        try send(.leftMouseDown, start)
        for step in 1...15 {
            try send(.leftMouseDragged, start - CGFloat(step) * 10)
            XCTAssertEqual(try centre(), start - CGFloat(step) * 10, accuracy: 1, "it stays under the pointer")
        }
        for step in 1...25 { try send(.leftMouseDragged, start - 150 + CGFloat(step) * 10) }
        XCTAssertEqual(try centre(), start + 100, accuracy: 1, "and back up in the same drag")
        try send(.leftMouseDragged, start + 2000)
        XCTAssertEqual(try centre(), 809 - 120, accuracy: 8, "the file list keeps its minimum")
        try send(.leftMouseDragged, start + 100)
        try send(.leftMouseUp, start + 100)
        XCTAssertEqual(try centre(), start + 100, accuracy: 1, "kept after the release")
        try send(.leftMouseDown, start + 100, clicks: 2)
        XCTAssertEqual(try centre(), start, accuracy: 1, "a double-click resets it")
    }
}

typealias EmptyViewStub = EmptyView

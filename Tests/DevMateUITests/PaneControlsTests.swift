import AppKit
@testable import DevMateUI
import XCTest

/// A window that is never shown, with the key state the test gives it.
private final class StubWindow: NSWindow {
    var stubKey = false
    override var isKeyWindow: Bool { stubKey }
    override var canBecomeKey: Bool { true }
}

/// An empty table refuses the keyboard; this one takes it, as a list with rows does.
private final class StubList: NSTableView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor
final class PaneControlsTests: XCTestCase {
    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                       context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                       isARepeat: false, keyCode: 3))
    }

    func testOnlyPaneWithoutSearchLeavesSearchToTheApp() {
        XCTAssertTrue(DevMateControlsPlacement.pane.showsOwnSearch)
        XCTAssertFalse(DevMateControlsPlacement.paneWithoutSearch.showsOwnSearch)
        XCTAssertTrue(DevMateControlsPlacement.windowToolbar.showsOwnSearch)
    }

    func testOnlyPlainCommandFIsFind() throws {
        XCTAssertTrue(FindableSearchField.isFind(try key("f", .command)))
        XCTAssertFalse(FindableSearchField.isFind(try key("f", [.command, .shift])))
        XCTAssertFalse(FindableSearchField.isFind(try key("f", [.command, .option])))
        XCTAssertFalse(FindableSearchField.isFind(try key("k", .command)))
        XCTAssertFalse(FindableSearchField.isFind(try key("f", [])))
    }

    func testFindIsLeftToViewsWithTheirOwn() {
        let editor = NSTextView()
        XCTAssertFalse(FindableSearchField.yieldsFind(editor))
        XCTAssertFalse(FindableSearchField.yieldsFind(NSView()))
        editor.isFieldEditor = true
        XCTAssertTrue(FindableSearchField.yieldsFind(editor))
        XCTAssertTrue(FindableSearchField.yieldsFind(NSTableView()))
        XCTAssertTrue(FindableSearchField.yieldsFind(nil))
    }

    /// The run view is a sheet, so its window is key and not the one the
    /// search field is in. Command-F there must reach the app's Find in Log,
    /// even though a list, which the search field would act for, has the keyboard.
    func testFindIsLeftToASheetOverTheField() throws {
        let window = StubWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                                backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = try XCTUnwrap(window.contentView)
        let field = FindableSearchField(frame: NSRect(x: 10, y: 250, width: 200, height: 24))
        field.takesFind = true
        let list = StubList(frame: NSRect(x: 10, y: 10, width: 200, height: 200))
        content.addSubview(field)
        content.addSubview(list)
        XCTAssertTrue(window.makeFirstResponder(list))
        XCTAssertTrue(window.firstResponder === list)
        let find = try key("f", .command)

        XCTAssertFalse(window.performKeyEquivalent(with: find))
        XCTAssertTrue(window.firstResponder === list)

        window.stubKey = true
        XCTAssertTrue(window.performKeyEquivalent(with: find))
        XCTAssertNotNil(field.currentEditor())
    }

    func testReturnSubmitsTheTypedText() {
        var text = ""
        var submitted: [String] = []
        let coordinator = GlassSearchField.Coordinator()
        coordinator.parent = GlassSearchField(text: .init(get: { text }, set: { text = $0 }), prompt: "Filter",
                                              onSubmit: { submitted.append(text) })
        let field = NSSearchField()
        field.stringValue = "example"
        XCTAssertTrue(coordinator.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(submitted, ["example"])
    }

    func testReturnIsLeftToAFieldWithNothingToSubmit() {
        let coordinator = GlassSearchField.Coordinator()
        coordinator.parent = GlassSearchField(text: .constant(""), prompt: "Filter")
        XCTAssertFalse(coordinator.control(NSSearchField(), textView: NSTextView(),
                                           doCommandBy: #selector(NSResponder.insertNewline(_:))))
    }
}

import AppKit
@testable import DevMateUI
import XCTest

@MainActor
final class PaneControlsTests: XCTestCase {
    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                       context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                       isARepeat: false, keyCode: 3))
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

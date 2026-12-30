import AppKit
import XCTest
@testable import DevMateCore

/// HTML to model to attributed text and back, and what editing the attributed
/// text does to its markers.
final class RichBodyCodecTests: XCTestCase {

    private func parse(_ html: String) -> RichBody {
        try! XCTUnwrap(RichBody.parse(html, webRoot: nil), html)
    }

    func testAttributedRoundTripIsStableForEveryConstructRichTextCanHold() {
        var checked = 0
        for (name, html) in RichBodyRoundTripTests.corpus {
            let first = parse(html)
            guard first.editingBlockers(for: .richText).isEmpty else { continue }
            checked += 1
            let lines = try! XCTUnwrap(first.lines, name)
            XCTAssertEqual(RichBody(lines: lines), first, "lines changed the model for \(name)")

            let text = try! XCTUnwrap(RichBodyCodec.attributedString(for: first, baseSize: 13), name)
            let back = RichBodyCodec.body(from: text)
            XCTAssertEqual(back, first, "attributed text changed the model for \(name):\n\(text.string)")
            XCTAssertEqual(back.html, first.html, "HTML changed through attributed text for \(name)")
        }
        XCTAssertGreaterThanOrEqual(checked, 20)
    }

    func testATableIsCarriedThroughUntouchedWhileTheTextAroundItIsEdited() {
        let first = parse(RichBodyRoundTripTests.statusComment)
        XCTAssertEqual(first.editingBlockers(for: .richText), [])
        let text = NSMutableAttributedString(attributedString: RichBodyCodec.attributedString(for: first, baseSize: 13)!)
        XCTAssertTrue(text.string.contains("Table, 3 rows by 2 columns"))
        XCTAssertEqual(RichBodyCodec.body(from: text), first)

        // Edit the paragraph above the table; the table block must come back identical.
        let range = (text.string as NSString).range(of: "Status:")
        RichBodyCodec.toggleInline(.italic, in: text, range: range, baseSize: 13)
        let after = RichBodyCodec.body(from: text)
        guard case .table(let before)? = first.blocks.last, case .table(let kept)? = after.blocks.last else {
            return XCTFail("the table is missing")
        }
        XCTAssertEqual(kept, before)
        XCTAssertNotEqual(after, first)
        XCTAssertTrue(after.html.contains("<table>"))
    }

    func testListAndQuoteCommandsLeaveATableAlone() {
        let first = parse("<p>a</p><table><tr><th>x</th></tr><tr><td>1</td></tr></table><p>b</p>")
        let text = NSMutableAttributedString(attributedString: RichBodyCodec.attributedString(for: first, baseSize: 13)!)
        let all = NSRange(location: 0, length: text.length)
        _ = RichBodyCodec.toggleList(ordered: true, in: text, selection: all, baseSize: 13)
        _ = RichBodyCodec.toggleQuote(in: text, selection: all, baseSize: 13)
        _ = RichBodyCodec.setBlock(heading: 2, in: text, selection: all, baseSize: 13)
        guard case .table(let table)? = RichBodyCodec.body(from: text).blocks.compactMap({ block -> RichBody.Block? in
            if case .table = block { return block }
            return nil
        }).first else { return XCTFail("the table is missing") }
        guard case .table(let original)? = first.blocks.dropFirst().first else { return XCTFail("no table") }
        XCTAssertEqual(table, original)
    }

    func testTypingNextToATableUsesAnEmptyLineAboveOrBelow() {
        let first = parse("<table><tr><th>x</th></tr><tr><td>1</td></tr></table>")
        let text = NSMutableAttributedString(attributedString: RichBodyCodec.attributedString(for: first, baseSize: 13)!)
        RichBodyCodec.insertParagraph(nextToBlockAt: 0, above: true, in: text, baseSize: 13)
        RichBodyCodec.insertParagraph(nextToBlockAt: text.length - 1, above: false, in: text, baseSize: 13)
        let body = RichBodyCodec.body(from: text)
        XCTAssertEqual(body.blocks.count, 3)
        XCTAssertEqual(body.blocks.first, .paragraph([]))
        XCTAssertEqual(body.blocks.last, .paragraph([]))
    }

    func testDescriptionShapeRoundTripsThroughAttributedText() {
        let first = parse(RichBodyRoundTripTests.descriptionSample)
        let text = RichBodyCodec.attributedString(for: first, baseSize: 13)!
        XCTAssertTrue(text.string.contains("1.\t"))
        XCTAssertTrue(text.string.contains("3.\t"))
        XCTAssertEqual(RichBodyCodec.body(from: text), first)
    }

    func testEmptyBodyAndBlankLines() {
        let empty = RichBody(blocks: [])
        XCTAssertEqual(RichBodyCodec.body(from: RichBodyCodec.attributedString(for: empty, baseSize: 13)!), empty)
        let blank = parse("<p>a</p><p><br></p><p>b</p>")
        XCTAssertEqual(RichBodyCodec.body(from: RichBodyCodec.attributedString(for: blank, baseSize: 13)!), blank)
    }

    // MARK: Markers

    func testMarkersNumberEachListAndRestartAfterABreak() {
        typealias Level = RichBodyLine.ListLevel
        let ordered = [Level(ordered: true)]
        let nested = [Level(ordered: true), Level(ordered: false)]
        let markers = RichBodyCodec.markers(for: [ordered, nested, nested, ordered, [], ordered, [Level(ordered: true, start: 5)]])
        XCTAssertEqual(markers, ["1.", "\u{25E6}", "\u{25E6}", "2.", nil, "1.", "5."])
    }

    func testRefreshingMarkersRestoresDeletedAndWrongOnes() {
        let body = parse("<ol><li>one</li><li>two</li><li>three</li></ol>")
        let text = NSMutableAttributedString(attributedString: RichBodyCodec.attributedString(for: body, baseSize: 13)!)
        // Remove the second marker and break the third.
        let second = (text.string as NSString).range(of: "2.\t")
        text.deleteCharacters(in: second)
        let third = (text.string as NSString).range(of: "3.\t")
        text.replaceCharacters(in: third, with: NSAttributedString(string: "9.\t", attributes: text.attributes(at: third.location, effectiveRange: nil)))
        XCTAssertTrue(RichBodyCodec.refreshMarkers(in: text, baseSize: 13))
        XCTAssertEqual(text.string, "1.\tone\n2.\ttwo\n3.\tthree")
        XCTAssertEqual(RichBodyCodec.body(from: text), body)
        XCTAssertFalse(RichBodyCodec.refreshMarkers(in: text, baseSize: 13))
    }

    // MARK: Text from other apps

    func testRichTextFromAnotherAppKeepsOnlyInlineFormattingAndSafeLinks() {
        let text = NSMutableAttributedString()
        let manager = NSFontManager.shared
        let base = NSFont.systemFont(ofSize: 20)
        text.append(NSAttributedString(string: "plain ", attributes: [.font: base, .foregroundColor: NSColor.red]))
        text.append(NSAttributedString(string: "bold", attributes: [.font: manager.convert(base, toHaveTrait: .boldFontMask)]))
        text.append(NSAttributedString(string: " ", attributes: [.font: base]))
        text.append(NSAttributedString(string: "good", attributes: [.link: URL(string: "https://example.org/x")!]))
        text.append(NSAttributedString(string: " ", attributes: [.font: base]))
        text.append(NSAttributedString(string: "bad", attributes: [.link: "javascript:alert(1)"]))
        text.append(NSAttributedString(string: "\n", attributes: [.font: base]))
        text.append(NSAttributedString(string: "second", attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue]))
        let body = RichBodyCodec.body(from: text)
        XCTAssertEqual(body.blocks.count, 2)
        guard case .paragraph(let first) = body.blocks[0] else { return XCTFail("no paragraph") }
        XCTAssertEqual(first.first(where: { $0.style.contains(.bold) })?.text, "bold")
        XCTAssertEqual(first.compactMap(\.link), [URL(string: "https://example.org/x")!])
        XCTAssertFalse(body.html.contains("javascript"))
        XCTAssertEqual(body.blocks[1], .paragraph([RichBody.Run("second", style: .underline)]))
    }

    func testTypedAddressesBecomeLinksWhenTheTextIsRead() {
        let text = NSAttributedString(string: "see https://example.org/page now")
        let body = RichBodyCodec.body(from: text)
        guard case .paragraph(let runs) = body.blocks[0] else { return XCTFail("no paragraph") }
        XCTAssertEqual(runs.compactMap(\.link), [URL(string: "https://example.org/page")!])
    }
}

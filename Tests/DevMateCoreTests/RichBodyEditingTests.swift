import AppKit
import XCTest
@testable import DevMateCore

/// The Format commands acting on editor text.
final class RichBodyEditingTests: XCTestCase {

    private func storage(_ html: String) -> NSMutableAttributedString {
        let body = RichBody.parse(html, webRoot: nil)!
        return NSMutableAttributedString(attributedString: RichBodyCodec.attributedString(for: body, baseSize: 13)!)
    }

    private func body(_ storage: NSAttributedString) -> RichBody { RichBodyCodec.body(from: storage) }
    private func run(_ text: String, _ style: RichBody.Style = [], link: URL? = nil) -> RichBody.Run {
        RichBody.Run(text, style: style, link: link)
    }

    func testBoldItalicCodeStrikeUnderlineToggleOnASelection() {
        let text = storage("<p>one two three</p>")
        let two = (text.string as NSString).range(of: "two")
        for (style, expected) in [(RichBody.Style.bold, "bold"), (.italic, "italic"), (.code, "code"),
                                  (.strikethrough, "strike"), (.underline, "underline")] {
            XCTAssertTrue(RichBodyCodec.toggleInline(style, in: text, range: two, baseSize: 13), expected)
            guard case .paragraph(let runs) = body(text).blocks[0] else { return XCTFail("no paragraph") }
            XCTAssertTrue(runs.contains { $0.text == "two" && $0.style.contains(style) }, expected)
            XCTAssertFalse(RichBodyCodec.toggleInline(style, in: text, range: two, baseSize: 13), expected)
            XCTAssertEqual(body(text), RichBody.parse("<p>one two three</p>", webRoot: nil), "\(expected) did not toggle off")
        }
    }

    func testStylesCombineAndSurviveTheRoundTrip() {
        let text = storage("<p>one two three</p>")
        let two = (text.string as NSString).range(of: "two")
        RichBodyCodec.toggleInline(.bold, in: text, range: two, baseSize: 13)
        RichBodyCodec.toggleInline(.italic, in: text, range: two, baseSize: 13)
        RichBodyCodec.toggleInline(.code, in: text, range: two, baseSize: 13)
        XCTAssertEqual(body(text).html, "<p>one <strong><em><code>two</code></em></strong> three</p>")
    }

    func testLinksAcceptOnlySafeTargets() {
        let text = storage("<p>go here now</p>")
        let here = (text.string as NSString).range(of: "here")
        XCTAssertFalse(RichBodyCodec.setLink(URL(string: "javascript:alert(1)"), in: text, range: here))
        XCTAssertTrue(RichBodyCodec.setLink(URL(string: "https://example.org/x"), in: text, range: here))
        XCTAssertEqual(body(text).html, "<p>go <a href=\"https://example.org/x\">here</a> now</p>")
        XCTAssertTrue(RichBodyCodec.setLink(nil, in: text, range: here))
        XCTAssertEqual(body(text).html, "<p>go here now</p>")
    }

    func testHeadingsAndCodeBlocksAndBackToParagraph() {
        let text = storage("<p>Title</p><p>body</p>")
        let first = NSRange(location: 0, length: 0)
        RichBodyCodec.setBlock(heading: 2, in: text, selection: first, baseSize: 13)
        XCTAssertEqual(body(text).html, "<h2>Title</h2><p>body</p>")
        RichBodyCodec.setBlock(heading: nil, in: text, selection: first, baseSize: 13)
        XCTAssertEqual(body(text).html, "<p>Title</p><p>body</p>")
        RichBodyCodec.setBlock(heading: nil, code: true, in: text, selection: NSRange(location: 0, length: text.length), baseSize: 13)
        XCTAssertEqual(body(text).html, "<pre><code>Title\nbody</code></pre>")
        RichBodyCodec.setBlock(heading: nil, in: text, selection: NSRange(location: 0, length: text.length), baseSize: 13)
        XCTAssertEqual(body(text).html, "<p>Title</p><p>body</p>")
    }

    func testListsToggleOnOffAndNumberAcrossTheDocument() {
        let text = storage("<p>intro</p><p>one</p><p>two</p><p>three</p>")
        let selection = NSRange(location: (text.string as NSString).range(of: "one").location,
                                length: (text.string as NSString).range(of: "three").upperBound - (text.string as NSString).range(of: "one").location)
        RichBodyCodec.toggleList(ordered: true, in: text, selection: selection, baseSize: 13)
        XCTAssertEqual(text.string, "intro\n1.\tone\n2.\ttwo\n3.\tthree")
        XCTAssertEqual(body(text).html, "<p>intro</p><ol><li>one</li><li>two</li><li>three</li></ol>")
        RichBodyCodec.toggleList(ordered: false, in: text, selection: NSRange(location: (text.string as NSString).range(of: "two").location, length: 0), baseSize: 13)
        XCTAssertEqual(body(text).html, "<p>intro</p><ol><li>one</li></ol><ul><li>two</li></ul><ol><li>three</li></ol>")
        RichBodyCodec.toggleList(ordered: true, in: text, selection: NSRange(location: 0, length: text.length), baseSize: 13)
        XCTAssertEqual(body(text).html, "<ol><li>intro</li><li>one</li><li>two</li><li>three</li></ol>")
        RichBodyCodec.toggleList(ordered: true, in: text, selection: NSRange(location: 0, length: text.length), baseSize: 13)
        XCTAssertEqual(text.string, "intro\none\ntwo\nthree")
    }

    func testIndentAndOutdentNestListItems() {
        let text = storage("<ul><li>a</li><li>b</li><li>c</li></ul>")
        let b = (text.string as NSString).range(of: "b")
        RichBodyCodec.changeListLevel(by: 1, in: text, selection: NSRange(location: b.location, length: 0), baseSize: 13)
        XCTAssertEqual(body(text).html, "<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>")
        RichBodyCodec.changeListLevel(by: -1, in: text, selection: NSRange(location: (text.string as NSString).range(of: "b").location, length: 0), baseSize: 13)
        XCTAssertEqual(body(text).html, "<ul><li>a</li><li>b</li><li>c</li></ul>")
        for _ in 0..<10 {
            RichBodyCodec.changeListLevel(by: 1, in: text, selection: NSRange(location: 0, length: text.length), baseSize: 13)
        }
        XCTAssertLessThanOrEqual(RichBodyCodec.lines(from: text).map(\.list.count).max() ?? 0, RichBodyCodec.maxListDepth)
    }

    func testQuoteToggles() {
        let text = storage("<p>a</p><p>b</p>")
        RichBodyCodec.toggleQuote(in: text, selection: NSRange(location: 0, length: text.length), baseSize: 13)
        XCTAssertEqual(body(text).html, "<blockquote><p>a</p><p>b</p></blockquote>")
        RichBodyCodec.toggleQuote(in: text, selection: NSRange(location: 0, length: text.length), baseSize: 13)
        XCTAssertEqual(body(text).html, "<p>a</p><p>b</p>")
    }

    func testParagraphFactsForKeyHandling() {
        let level = RichBodyLine.ListLevel(ordered: true)
        let text = NSMutableAttributedString(attributedString: RichBodyCodec.attributedString(for: [
            RichBodyLine(list: [level], runs: [RichBody.Run("one")]), RichBodyLine(list: [level]),
        ], baseSize: 13))
        let first = RichBodyCodec.paragraph(in: text, at: 2)
        XCTAssertEqual(first.list, [RichBodyLine.ListLevel(ordered: true)])
        XCTAssertFalse(first.textIsEmpty)
        let second = RichBodyCodec.paragraph(in: text, at: text.length)
        XCTAssertTrue(second.textIsEmpty)
        XCTAssertEqual(second.list.count, 1)
    }

    func testHostileSelectionsNeverCrash() {
        let text = storage("<p>abc</p>")
        for selection in [NSRange(location: 0, length: 0), NSRange(location: 3, length: 0), NSRange(location: 99, length: 5), NSRange(location: 0, length: 99)] {
            let clamped = NSIntersectionRange(selection, NSRange(location: 0, length: text.length))
            _ = RichBodyCodec.toggleInline(.bold, in: text, range: clamped, baseSize: 13)
            _ = RichBodyCodec.setBlock(heading: 1, in: text, selection: clamped, baseSize: 13)
            _ = RichBodyCodec.toggleList(ordered: false, in: text, selection: clamped, baseSize: 13)
        }
        XCTAssertFalse(text.string.isEmpty)
    }
}

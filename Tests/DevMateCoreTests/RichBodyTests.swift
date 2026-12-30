import XCTest
@testable import DevMateCore

/// A comment's HTML as formatted blocks: headings, inline styles, tables,
/// lists, and what happens to hostile or broken input.
final class RichBodyTests: XCTestCase {

    private typealias Run = RichBody.Run
    private let webRoot = URL(string: "https://app.example.org")!

    private func parse(_ html: String) -> RichBody {
        guard let body = RichBody.parse(html, webRoot: webRoot) else {
            XCTFail("parse returned nil")
            return RichBody(blocks: [])
        }
        return body
    }

    private func text(_ runs: [Run]) -> String { runs.map(\.text).joined() }

    /// Invented sample in the shape of a formatted status comment.
    private let sample = """
    <h2>Rollout summary</h2>
    <p><strong>Status:</strong> the <code>sync-agent</code> change is <strong>ready for review</strong>.
    See the <a href="https://docs.example.org/guide">guide</a>.</p>
    <h3>Expected impact</h3>
    <table>
      <thead><tr><th>Area</th><th>Expected impact</th></tr></thead>
      <tbody>
        <tr><td><strong>Sign-in</strong></td><td>About <code>2s</code> faster on the <em>first</em> launch after an update, including machines that were asleep for a long time</td></tr>
        <tr><td><strong>Search</strong></td><td>No change</td></tr>
        <tr><td><strong>Sync</strong></td><td>Runs hourly instead of daily</td></tr>
        <tr><td><strong>Reports</strong></td><td>Adds a <strong>new</strong> column</td></tr>
        <tr><td><strong>Prompts</strong></td><td>Fewer</td></tr>
        <tr><td><strong>Logs</strong></td><td>Kept for 30 days</td></tr>
        <tr><td><strong>Updates</strong></td><td>Staged overnight</td></tr>
      </tbody>
    </table>
    """

    // MARK: - Headings, paragraphs, inline styles

    func testSampleCommentKeepsItsStructure() {
        let body = parse(sample)
        XCTAssertEqual(body.blocks.count, 4)

        guard case .heading(let level, let title) = body.blocks[0] else { return XCTFail("first block is not a heading") }
        XCTAssertEqual(level, 2)
        XCTAssertEqual(text(title), "Rollout summary")

        guard case .paragraph(let runs) = body.blocks[1] else { return XCTFail("second block is not a paragraph") }
        XCTAssertEqual(runs, [
            Run("Status:", style: .bold),
            Run(" the "),
            Run("sync-agent", style: .code),
            Run(" change is "),
            Run("ready for review", style: .bold),
            Run(". See the "),
            Run("guide", link: URL(string: "https://docs.example.org/guide")),
            Run("."),
        ])

        guard case .heading(3, _) = body.blocks[2] else { return XCTFail("third block is not an h3") }
        guard case .table = body.blocks[3] else { return XCTFail("fourth block is not a table") }
    }

    func testSampleTableHasHeaderAndSevenRows() {
        guard case .table(let table) = parse(sample).blocks[3] else { return XCTFail("no table") }
        XCTAssertEqual(table.columnCount, 2)
        XCTAssertEqual(table.headerRowCount, 1)
        XCTAssertEqual(table.rows.count, 8)
        XCTAssertEqual(table.rows[0].cells.map(\.text), ["Area", "Expected impact"])
        XCTAssertTrue(table.rows[0].cells.allSatisfy(\.isHeader))
        XCTAssertFalse(table.rows[1].isHeader)
        XCTAssertEqual(table.rows[1].cells[0].runs, [Run("Sign-in", style: .bold)])
    }

    func testInlineStylesNestInsideTableCells() {
        guard case .table(let table) = parse(sample).blocks[3] else { return XCTFail("no table") }
        XCTAssertEqual(table.rows[1].cells[1].runs, [
            Run("About "),
            Run("2s", style: .code),
            Run(" faster on the "),
            Run("first", style: .italic),
            Run(" launch after an update, including machines that were asleep for a long time"),
        ])
        XCTAssertEqual(table.rows[4].cells[1].runs, [
            Run("Adds a "),
            Run("new", style: .bold),
            Run(" column"),
        ])
    }

    func testStylesCombineAndNest() {
        let body = parse("<p><b>bold <i>and italic</i></b> <del><code>gone</code></del></p>")
        XCTAssertEqual(body.blocks, [.paragraph([
            Run("bold", style: .bold),
            Run(" "),
            Run("and italic", style: [.bold, .italic]),
            Run(" "),
            Run("gone", style: [.strikethrough, .code]),
        ])])
    }

    func testInlineCSSStyleCountsAsFormatting() {
        let body = parse(#"<p><span style="font-weight: 700; text-decoration: underline">loud</span> <span style="font-style:italic">slanted</span></p>"#)
        XCTAssertEqual(body.blocks, [.paragraph([
            Run("loud", style: [.bold, .underline]),
            Run(" "),
            Run("slanted", style: .italic),
        ])])
    }

    func testLineBreaksAndWhitespaceCollapse() {
        let body = parse("<p>One<br>Two\n   spread   out<br/><br/>Three</p>")
        XCTAssertEqual(body.plainText, "One\nTwo spread out\n\nThree")
    }

    func testEntitiesAreDecodedOnce() {
        let body = parse("<p>Fish &amp; chips &lt;b&gt; &amp;lt; &#8217;</p>")
        XCTAssertEqual(body.plainText, "Fish & chips <b> &lt; ’")
    }

    func testBareAddressesBecomeLinksButNotInsideCode() {
        let body = parse("<p>Visit https://example.org/help or <code>https://example.org/raw</code></p>")
        guard case .paragraph(let runs) = body.blocks[0] else { return XCTFail("no paragraph") }
        XCTAssertEqual(runs.first(where: { $0.link != nil })?.text, "https://example.org/help")
        XCTAssertEqual(runs.filter { $0.link != nil }.count, 1)
    }

    func testRelativeLinkResolvesAgainstWebRootAndOnlySafeSchemesLink() {
        let body = parse(#"<p><a href="/start/home">home</a> <a href="javascript:alert(1)">bad</a> <a href="file:///etc/hosts">file</a></p>"#)
        guard case .paragraph(let runs) = body.blocks[0] else { return XCTFail("no paragraph") }
        XCTAssertEqual(runs.first?.link, URL(string: "https://app.example.org/start/home"))
        XCTAssertEqual(runs.filter { $0.link != nil }.count, 1)
        XCTAssertEqual(body.plainText, "home bad file")
    }

    // MARK: - Lists, quotes, code, rules

    func testBulletedAndNumberedLists() {
        let body = parse("<ul><li>one</li><li>two <b>bold</b></li></ul><ol start=\"3\"><li>three</li><li>four</li></ol>")
        XCTAssertEqual(body.blocks.count, 2)
        guard case .list(let bullets) = body.blocks[0], case .list(let numbers) = body.blocks[1] else {
            return XCTFail("expected two lists")
        }
        XCTAssertFalse(bullets.ordered)
        XCTAssertEqual(bullets.items.count, 2)
        XCTAssertEqual(bullets.items[1], [.paragraph([Run("two "), Run("bold", style: .bold)])])
        XCTAssertTrue(numbers.ordered)
        XCTAssertEqual(numbers.start, 3)
        XCTAssertEqual(body.plainText, "• one\n• two bold\n\n3. three\n4. four")
    }

    func testNestedListsAndUnclosedItems() {
        let body = parse("<ul><li>outer<ul><li>inner a<li>inner b</ul><li>next</ul>")
        guard case .list(let outer) = body.blocks[0] else { return XCTFail("no list") }
        XCTAssertEqual(outer.items.count, 2)
        guard case .list(let inner) = outer.items[0][1] else { return XCTFail("no nested list") }
        XCTAssertEqual(inner.items.count, 2)
    }

    func testBlockQuoteCodeBlockAndRule() {
        let body = parse("<blockquote><p>quoted</p></blockquote><pre><code>line 1\n  line 2 &lt;tag&gt;\n</code></pre><hr>")
        XCTAssertEqual(body.blocks, [
            .quote([.paragraph([Run("quoted")])]),
            .codeBlock("line 1\n  line 2 <tag>"),
            .rule,
        ])
    }

    // MARK: - Tables

    func testColumnAlignmentSpansAndRaggedRows() {
        let html = """
        <table>
          <tr><th align="left">Name</th><th style="text-align: right">Count</th></tr>
          <tr><td>alpha</td><td>1</td></tr>
          <tr><td colspan="2">wide</td></tr>
          <tr><td>beta</td></tr>
        </table>
        """
        guard case .table(let table) = parse(html).blocks[0] else { return XCTFail("no table") }
        XCTAssertEqual(table.columnCount, 2)
        XCTAssertEqual(table.headerRowCount, 1)
        XCTAssertEqual(table.rows[1].cells.map(\.alignment), [.leading, .trailing])
        XCTAssertEqual(table.rows[2].cells[0].columnSpan, 2)
        XCTAssertEqual(table.rows[3].cells.count, 1)
    }

    func testTableWithoutHeaderCellsHasNoHeaderRow() {
        guard case .table(let table) = parse("<table><tr><td>a</td><td>b</td></tr></table>").blocks[0] else {
            return XCTFail("no table")
        }
        XCTAssertEqual(table.headerRowCount, 0)
    }

    func testTableCopiesAsTabSeparatedText() {
        guard case .table(let table) = parse("<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>x<br>y</td></tr></table>").blocks[0] else {
            return XCTFail("no table")
        }
        XCTAssertEqual(table.tabSeparated, "A\tB\n1\tx y")
    }

    func testUnclosedCellsAndRowsStillMakeATable() {
        guard case .table(let table) = parse("<table><tr><td>a<td>b<tr><td>c<td>d</table>").blocks[0] else {
            return XCTFail("no table")
        }
        XCTAssertEqual(table.rows.map { $0.cells.map(\.text) }, [["a", "b"], ["c", "d"]])
    }

    func testOversizedTableFallsBackToItsText() {
        let cells = (0..<60).map { "<td>c\($0)</td>" }.joined()
        let body = parse("<table><tr>\(cells)</tr></table>")
        XCTAssertFalse(body.blocks.contains { if case .table = $0 { return true } else { return false } })
        XCTAssertTrue(body.plainText.contains("c0"))
        XCTAssertTrue(body.plainText.contains("c59"))
    }

    // MARK: - Hostile and broken input

    func testScriptAndStyleAreDroppedWithTheirContents() {
        let body = parse(#"<p>Hello</p><script>document.write("<img src='https://evil.example/x.png'>")</script><style>p{display:none}</style><p>World</p>"#)
        XCTAssertEqual(body.plainText, "Hello\n\nWorld")
        XCTAssertTrue(body.images.isEmpty)
    }

    func testUnterminatedScriptDropsTheRest() {
        let body = parse("<p>Before</p><script>alert(1)<p>After</p>")
        XCTAssertEqual(body.plainText, "Before")
    }

    func testEventHandlersAndUnsafeImageSourcesAreIgnored() {
        let body = parse(#"<p onclick="alert(1)">Hi <img src="javascript:alert(1)" onerror="alert(2)"><img src="file:///etc/passwd"></p>"#)
        XCTAssertEqual(body.plainText, "Hi")
        XCTAssertTrue(body.images.isEmpty)
    }

    func testImagesKeepTheirSourceAndSplitTheParagraph() {
        let body = parse(#"<p>Before<img src="https://app.example.org/a.png" alt="A chart">After</p>"#)
        XCTAssertEqual(body.blocks.count, 3)
        XCTAssertEqual(body.images.count, 1)
        XCTAssertEqual(body.images.first?.alt, "A chart")
        XCTAssertEqual(body.images.first?.remoteURL, URL(string: "https://app.example.org/a.png"))
    }

    func testUnknownTagsShowTheirText() {
        let body = parse("<p>Keep <blink>this</blink> and <custom-widget>that</custom-widget> <frobnicate x=1>too</frobnicate></p>")
        XCTAssertEqual(body.plainText, "Keep this and that too")
    }

    func testMalformedMarkupNeverLosesTextOrCrashes() {
        let inputs = [
            "<p>unclosed <b>bold",
            "</div></p></b>stray closers",
            "<b><i>crossed</b></i>",
            "a < b and c > d",
            "<a href=\"https://example.org/x>broken quote</a> tail",
            "<<<>>>",
            "<",
            "<p",
            "<!-- never closed",
            "<table><tr><td>cell",
            "<td>orphan</td><tr>row</tr>",
            "",
        ]
        for html in inputs {
            XCTAssertNotNil(RichBody.parse(html, webRoot: webRoot), html)
        }
        XCTAssertEqual(parse("<p>unclosed <b>bold").plainText, "unclosed bold")
        XCTAssertEqual(parse("a < b and c > d").plainText, "a < b and c > d")
        XCTAssertEqual(parse("</div></p></b>stray closers").plainText, "stray closers")
        XCTAssertTrue(parse("").isEmpty)
    }

    func testRunawayNestingAndHugeInputAreRefused() {
        let deep = String(repeating: "<div>", count: 200) + "x" + String(repeating: "</div>", count: 200)
        XCTAssertNil(RichBody.parse(deep, webRoot: webRoot))

        let wide = String(repeating: "<b>x</b>", count: 12_000)
        XCTAssertNil(RichBody.parse(wide, webRoot: webRoot))

        let huge = String(repeating: "x", count: RichBody.maxInputLength + 1)
        XCTAssertNil(RichBody.parse(huge, webRoot: webRoot))
    }

    func testStrayCloseTagCannotEscapeATableCell() {
        guard case .table(let table) = parse("<table><tr><td><b>one</div></b></td><td>two</td></tr></table>").blocks[0] else {
            return XCTFail("no table")
        }
        XCTAssertEqual(table.rows[0].cells.map(\.text), ["one", "two"])
    }

    // MARK: - Hardening

    func testHugeOrNegativeListStartFallsBackToOne() {
        for start in ["9223372036854775807", "-5", "99999999999999999999", "1000001"] {
            let body = parse("<ol start=\"\(start)\"><li>a</li><li>b</li></ol>")
            guard case .list(let list) = body.blocks[0] else { return XCTFail("no list") }
            XCTAssertEqual(list.start, 1, start)
            XCTAssertEqual(body.plainText, "1. a\n2. b")
        }
        guard case .list(let ok) = parse("<ol start=\"0\"><li>a</li></ol>").blocks[0] else { return XCTFail("no list") }
        XCTAssertEqual(ok.start, 0)
    }

    func testLongRunsOfUnclosedAngleBracketsStayFast() {
        let limit = RichBody.maxInputLength
        let inputs = [
            String(repeating: "<", count: limit),
            String(repeating: "<a", count: limit / 2),
            String(repeating: "<a ", count: limit / 3) + ">",
            String(repeating: "<a '>", count: limit / 5),
            String(repeating: "</", count: limit / 2),
            "<a " + String(repeating: " ", count: limit - 10) + ">",
        ]
        for html in inputs {
            let started = Date()
            let body = RichBody.parse(html, webRoot: webRoot)
            XCTAssertLessThan(Date().timeIntervalSince(started), 2.0, "slow input starting \(html.prefix(8))")
            if let body { _ = body.plainText }
        }
    }

    func testFirstRowOfBoldCellsIsAHeader() {
        guard case .table(let table) = parse("<table><tr><td><strong>Name</strong></td><td><b>Value</b></td></tr><tr><td>a</td><td>1</td></tr></table>").blocks[0] else {
            return XCTFail("no table")
        }
        XCTAssertEqual(table.headerRowCount, 1)
        XCTAssertTrue(table.rows[0].cells.allSatisfy(\.isHeader))
        XCTAssertFalse(table.rows[1].isHeader)
    }

    func testBoldFirstColumnAloneIsNotAHeader() {
        guard case .table(let table) = parse("<table><tr><td><b>a</b></td><td>1</td></tr><tr><td><b>b</b></td><td>2</td></tr></table>").blocks[0] else {
            return XCTFail("no table")
        }
        XCTAssertEqual(table.headerRowCount, 0)
    }

    // MARK: - Description shapes

    private let descriptionSample = """
    <p>Hello team,</p>
    <p>Thanks for the update. The steps are below.</p>
    <div>https://help.example.org/steps</div>
    <p>Please follow these in order:</p>
    <ol>
      <li><strong>Back up</strong> the laptop before starting.</li>
      <li>Open <strong>Settings</strong>, then choose Updates.</li>
      <li>Install the pending update.</li>
      <li>Restart when asked.</li>
      <li>Confirm that <strong>everything</strong> still opens.</li>
    </ol>
    <p>If anything looks wrong, <strong>stop and reply here</strong>.</p>
    <div>Kind regards,<br>Sample Person<br>Help Desk<br>555-0100</div>
    """

    func testDescriptionKeepsParagraphsListUrlAndSignature() {
        let body = parse(descriptionSample)
        XCTAssertEqual(body.blocks.count, 7)
        guard case .list(let list) = body.blocks[4] else { return XCTFail("no list after the paragraph") }
        XCTAssertTrue(list.ordered)
        XCTAssertEqual(list.items.count, 5)
        XCTAssertEqual(list.items[0], [.paragraph([Run("Back up", style: .bold), Run(" the laptop before starting.")])])
        guard case .paragraph(let urlRuns) = body.blocks[2] else { return XCTFail("no url paragraph") }
        XCTAssertEqual(urlRuns, [Run("https://help.example.org/steps", link: URL(string: "https://help.example.org/steps"))])
        guard case .paragraph(let signature) = body.blocks[6] else { return XCTFail("no signature") }
        XCTAssertEqual(text(signature), "Kind regards,\nSample Person\nHelp Desk\n555-0100")
    }

    func testDescriptionPlainTextNumbersItemsAndSeparatesBlocks() {
        let plain = parse(descriptionSample).plainText
        XCTAssertTrue(plain.contains("Please follow these in order:\n\n1. Back up the laptop before starting.\n2. Open Settings, then choose Updates.\n3. Install"))
        XCTAssertTrue(plain.contains("5. Confirm that everything still opens.\n\nIf anything looks wrong"))
        XCTAssertTrue(plain.hasSuffix("Kind regards,\nSample Person\nHelp Desk\n555-0100"))
        XCTAssertTrue(plain.contains("Hello team,\n\nThanks for the update."))
        XCTAssertEqual(RichBody.plainText(fromHTML: descriptionSample), plain)
    }

    func testParagraphsAsPAndAsDivBothSeparate() {
        XCTAssertEqual(parse("<p>One</p><p>Two</p>").blocks, [.paragraph([Run("One")]), .paragraph([Run("Two")])])
        XCTAssertEqual(parse("<div>One</div><div>Two</div>").blocks, [.paragraph([Run("One")]), .paragraph([Run("Two")])])
        XCTAssertEqual(parse("<div>One</div>loose text<div>Two</div>").blocks.count, 3)
    }

    func testListItemsDirectlyAfterTextAreNotGluedTogether() {
        let body = parse("<p>Intro.</p><ol><li>Donation.</li><li>A device that works.</li></ol>")
        XCTAssertEqual(body.plainText, "Intro.\n\n1. Donation.\n2. A device that works.")
        XCTAssertEqual(parse("Intro.<ol><li>One</li><li>Two</li></ol>After").plainText, "Intro.\n\n1. One\n2. Two\n\nAfter")
    }

    func testFallbackPlainTextNeverGluesBlocksOrItems() {
        let html = "<p>Intro.</p><ol><li>Donation.</li><li>A device.</li></ol><div>After</div>Tail<br>Line &amp; more"
        XCTAssertEqual(RichBody.fallbackPlainText(html), "Intro.\n\n• Donation.\n• A device.\n\nAfter\nTail\nLine & more")
    }
}

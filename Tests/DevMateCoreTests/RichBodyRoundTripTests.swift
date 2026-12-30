import XCTest
@testable import DevMateCore

/// Every construct survives HTML to model to Markdown (or HTML again) and
/// back, with invented content.
final class RichBodyRoundTripTests: XCTestCase {

    static let statusComment = """
    <h2>Rollout summary</h2>
    <p><strong>Status:</strong> the <code>sync-agent</code> change is <strong>ready for review</strong>.
    See the <a href="https://docs.example.org/guide">guide</a>.</p>
    <h3>Expected impact</h3>
    <table>
      <thead><tr><th>Area</th><th align="right">Expected impact</th></tr></thead>
      <tbody>
        <tr><td><strong>Sign-in</strong></td><td align="right">About <code>2s</code> faster on the <em>first</em> launch</td></tr>
        <tr><td><strong>Sync</strong></td><td align="right">Runs <strong>hourly</strong> instead of daily</td></tr>
      </tbody>
    </table>
    """

    static let descriptionSample = """
    <p>Hello team,</p>
    <p>Thanks for the update. The steps are below.</p>
    <div>https://help.example.org/steps</div>
    <p>Please follow these in order:</p>
    <ol>
      <li><strong>Back up</strong> the laptop before starting.</li>
      <li>Open <strong>Settings</strong>, then choose Updates.</li>
      <li>Install the pending update.</li>
    </ol>
    <p>If anything looks wrong, <strong>stop and reply here</strong>.</p>
    <div>Kind regards,<br>Sample Person<br>Help Desk</div>
    """

    static let corpus: [(String, String)] = [
        ("status comment", statusComment),
        ("description", descriptionSample),
        ("styles", "<p><strong>bold</strong> <em>italic</em> <s>gone</s> <code>code</code> <strong><em>both</em></strong> plain</p>"),
        ("adjacent styles", "<p><strong>bold</strong><em>italic</em>tail <em>one</em><strong>two</strong></p>"),
        ("bold across code", "<p><strong>lead <code>code</code> end</strong> after</p>"),
        ("link styles", #"<p>a <a href="https://example.org/x"><strong>bold link</strong></a> and <a href="mailto:someone@example.org">mail</a></p>"#),
        ("link with parentheses", #"<p><a href="https://example.org/a_(b)">paren</a></p>"#),
        ("bare url", "<p>Visit https://example.org/help or write someone@example.org today</p>"),
        ("headings", "<h1>One</h1><h2>Two</h2><h3>Three</h3><h4>Four</h4><h5>Five</h5><h6>Six</h6>"),
        ("nested lists", "<ul><li>outer<ul><li>inner a</li><li>inner b<ol><li>deep</li></ol></li></ul></li><li>next</li></ul>"),
        ("ordered start", "<ol start=\"4\"><li>four</li><li>five</li></ol>"),
        ("two paragraphs in an item", "<ul><li>first<p>second</p></li></ul>"),
        ("quote", "<blockquote><p>quoted <strong>text</strong></p><p>second</p></blockquote>"),
        ("quote with list", "<blockquote><p>intro</p><ul><li>a</li><li>b</li></ul></blockquote>"),
        ("code block", "<pre><code>line 1\n  indented &lt;tag&gt;\n\nafter blank</code></pre>"),
        ("code with backticks", "<p><code>a`b</code></p><pre><code>```\nfence\n```</code></pre>"),
        ("rule", "<p>above</p><hr><p>below</p>"),
        ("blank lines", "<p>First</p><p><br></p><p>Second</p>"),
        ("line breaks", "<p>one<br>two<br>three</p>"),
        ("special characters", "<p>Use * and _ and # and [x](y) and &lt;b&gt; &amp; 1. not a list \\ back | pipe ~~ tilde `tick`</p>"),
        ("line start characters", "<p># not heading</p><p>- not item</p><p>1. not item</p><p>&gt; not quote</p><p>+ plus</p>"),
        ("table with alignment", "<table><thead><tr><th>Left</th><th align=\"center\">Mid</th><th align=\"right\">Right</th></tr></thead><tbody><tr><td>a | b</td><td><em>c</em></td><td>3</td></tr></tbody></table>"),
        ("plain paragraphs", "<p>One</p><p>Two &amp; three</p>"),
        ("unicode", "<p>Café ☕ — “quoted” 日本語</p>"),
    ]

    private func parse(_ html: String) -> RichBody {
        try! XCTUnwrap(RichBody.parse(html, webRoot: nil), html)
    }

    // MARK: HTML to model to HTML

    func testHTMLRoundTripIsStableForEveryConstruct() {
        for (name, html) in Self.corpus {
            let first = parse(html)
            let written = first.html
            let second = parse(written)
            XCTAssertEqual(second, first, "model changed through HTML for \(name)")
            XCTAssertEqual(second.html, written, "HTML not stable for \(name)")
        }
    }

    func testWrittenHTMLUsesOnlySafeTags() {
        let allowed: Set<String> = ["p", "br", "strong", "em", "s", "u", "code", "pre", "a", "ul", "ol", "li", "blockquote",
                                    "h1", "h2", "h3", "h4", "h5", "h6", "hr", "table", "caption", "thead", "tbody", "tr", "th", "td"]
        let regex = try! NSRegularExpression(pattern: "</?([a-zA-Z0-9]+)")
        for (name, html) in Self.corpus {
            let written = parse(html).html
            let ns = written as NSString
            for match in regex.matches(in: written, range: NSRange(location: 0, length: ns.length)) {
                XCTAssertTrue(allowed.contains(ns.substring(with: match.range(at: 1))), "\(name): \(written)")
            }
        }
    }

    func testHostileTextIsEscapedNotWrittenAsMarkup() {
        let body = RichBody(blocks: [
            .paragraph([RichBody.Run("<script>alert(1)</script> & \"quotes\" <img src=x onerror=y>")]),
            .paragraph([RichBody.Run("click", link: URL(string: "https://example.org/?a=1&b=2"))]),
            .codeBlock("</pre><script>x</script>"),
        ])
        let html = body.html
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<img"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertEqual(parse(html), body)
    }

    func testUnsafeLinkSchemesAreNeverWritten() {
        let body = RichBody(blocks: [.paragraph([RichBody.Run("x", link: URL(string: "javascript:alert(1)"))])])
        XCTAssertFalse(body.html.contains("href"))
        XCTAssertFalse(body.html.contains("javascript"))
    }

    // MARK: Markdown

    func testMarkdownRoundTripIsStableForEveryConstruct() {
        for (name, html) in Self.corpus {
            let first = parse(html)
            let blockers = first.editingBlockers(for: .markdown)
            XCTAssertTrue(blockers.isEmpty, "\(name) unexpectedly blocked: \(blockers)")
            let markdown = first.markdown
            guard let back = RichBody.parse(markdown: markdown) else { return XCTFail("\(name): no parse") }
            XCTAssertEqual(back, first, "model changed through Markdown for \(name):\n\(markdown)")
            XCTAssertEqual(back.html, first.html, "HTML changed through Markdown for \(name)")
            XCTAssertEqual(back.markdown, markdown, "Markdown not stable for \(name)")
        }
    }

    func testMarkdownWritesPlainAddressesWithoutBrackets() {
        let body = parse("<p>Visit https://example.org/help_page or write someone@example.org today</p><p><a href=\"https://example.org/x\">https://example.org/x</a>.</p>")
        XCTAssertEqual(body.markdown, "Visit https://example.org/help_page or write someone@example.org today\n\n[https://example.org/x](https://example.org/x).")
        XCTAssertEqual(RichBody.parse(markdown: body.markdown), body)
        let odd = parse("<p>See https://example.org/_a_/b~~c~~ and first_last@example.org</p>")
        XCTAssertEqual(RichBody.parse(markdown: odd.markdown), odd)
        XCTAssertEqual(RichBody.parse(markdown: "_https://example.org/x_"), parse("<p><em>https://example.org/x</em></p>"))
    }

    func testMarkdownReadsCommonHandWrittenSyntax() {
        let source = """
        # Title

        Some *emphasis*, __strong__ text, `code`, ~~gone~~ and a [link](https://example.org/a "title").
        A second line in the same paragraph.

        * one
        * two
          * nested

        3) three
        4) four

        > quoted
        > still quoted

        ```swift
        let x = 1
        ```

        ***

        | Name | Count |
        |:-----|------:|
        | alpha | 1 |
        | beta | 2 |
        """
        let body = RichBody.parse(markdown: source)!
        XCTAssertEqual(body.blocks.count, 8)
        guard case .heading(1, let title) = body.blocks[0] else { return XCTFail("no heading") }
        XCTAssertEqual(title, [RichBody.Run("Title")])
        guard case .paragraph(let runs) = body.blocks[1] else { return XCTFail("no paragraph") }
        XCTAssertTrue(runs.contains(RichBody.Run("emphasis", style: .italic)))
        XCTAssertTrue(runs.contains(RichBody.Run("strong", style: .bold)))
        XCTAssertTrue(runs.contains(RichBody.Run("code", style: .code)))
        XCTAssertTrue(runs.contains(RichBody.Run("gone", style: .strikethrough)))
        XCTAssertTrue(runs.contains(RichBody.Run("link", link: URL(string: "https://example.org/a"))))
        XCTAssertTrue(runs.map(\.text).joined().contains("link. A second line"))
        guard case .list(let bullets) = body.blocks[2], case .list(let numbers) = body.blocks[3] else { return XCTFail("lists") }
        XCTAssertEqual(bullets.items.count, 2)
        guard case .list(let nested) = bullets.items[1][1] else { return XCTFail("nested list") }
        XCTAssertEqual(nested.items.count, 1)
        XCTAssertTrue(numbers.ordered)
        XCTAssertEqual(numbers.start, 3)
        guard case .quote = body.blocks[4] else { return XCTFail("quote") }
        XCTAssertEqual(body.blocks[5], .codeBlock("let x = 1"))
        XCTAssertEqual(body.blocks[6], .rule)
        guard case .table(let table) = body.blocks[7] else { return XCTFail("table") }
        XCTAssertEqual(table.rows.count, 3)
        XCTAssertEqual(table.rows[1].cells.map(\.alignment), [.leading, .trailing])
    }

    func testMarkdownNeverTreatsTypedTagsAsHTML() {
        let body = RichBody.parse(markdown: "<script>alert(1)</script> and <img src=x onerror=y> and <b>bold</b>")!
        XCTAssertEqual(body.plainText, "<script>alert(1)</script> and <img src=x onerror=y> and <b>bold</b>")
        XCTAssertFalse(body.html.contains("<script"))
        XCTAssertFalse(body.html.contains("<img"))
    }

    func testMarkdownLinksKeepOnlySafeSchemes() {
        let body = RichBody.parse(markdown: "[bad](javascript:alert(1)) [ok](https://example.org) [rel](/path)")!
        guard case .paragraph(let runs) = body.blocks[0] else { return XCTFail("no paragraph") }
        XCTAssertEqual(runs.compactMap(\.link), [URL(string: "https://example.org")!])
        XCTAssertEqual(body.plainText, "bad ok rel")
    }

    func testMarkdownHandlesBrokenAndHostileInput() {
        let inputs = ["", "**", "***a", "[", "[a](", "[a](b", "```", "> > > > >", "|", "| a |\n|---|", "- \n- \n-",
                      String(repeating: "> ", count: 200) + "deep", String(repeating: "- ", count: 200) + "deep",
                      String(repeating: "*a ", count: 5_000), String(repeating: "[", count: 5_000),
                      String(repeating: "`", count: 5_000), String(repeating: "_a", count: 5_000)]
        for input in inputs {
            let started = Date()
            XCTAssertNotNil(RichBody.parse(markdown: input))
            XCTAssertLessThan(Date().timeIntervalSince(started), 2.0, "slow: \(input.prefix(12))")
        }
        XCTAssertNil(RichBody.parse(markdown: String(repeating: "x", count: RichBody.maxMarkdownLength + 1)))
    }

    func testHostileMarkdownLinesFinishQuicklyAndReadAsText() {
        let cases: [(String, String)] = [
            ("link starts", String(repeating: "[a](", count: 100_000)),
            ("link starts with titles", String(repeating: "[a](b \"", count: 40_000)),
            ("link destinations in angle brackets", String(repeating: "[a](<", count: 100_000)),
            ("open brackets", String(repeating: "[", count: 100_000)),
            ("asterisk line", String(repeating: "*", count: 50_000)),
            ("emphasis openers", String(repeating: "*a ", count: 50_000)),
            ("underscore and tilde", String(repeating: "_a ~~b ", count: 20_000)),
            ("unclosed backticks", String(repeating: "`", count: 100_000)),
            ("backtick pairs of different lengths", String(repeating: "``a`b", count: 40_000)),
            ("backticks around links", String(repeating: "`[a](", count: 40_000)),
            ("autolinks", String(repeating: "<http:a", count: 40_000)),
        ]
        for (name, input) in cases {
            let started = Date()
            let runs = RichMarkdownReader.inlineRuns(input)
            XCTAssertLessThan(Date().timeIntervalSince(started), 2.0, "slow inline: \(name)")
            XCTAssertFalse(runs.isEmpty, name)
            let limited = String(input.prefix(RichBody.maxMarkdownLength))
            let parseStarted = Date()
            let body = RichBody.parse(markdown: limited)
            XCTAssertLessThan(Date().timeIntervalSince(parseStarted), 2.0, "slow parse: \(name)")
            XCTAssertNotNil(body, name)
        }
        // A line past a limit is plain text, not half-parsed markup.
        let stars = RichMarkdownReader.inlineRuns(String(repeating: "*", count: 50_000))
        XCTAssertEqual(stars.map(\.text).joined(), String(repeating: "*", count: 50_000))
        XCTAssertTrue(stars.allSatisfy { $0.style.isEmpty && $0.link == nil })
        let crowded = RichMarkdownReader.inlineRuns(String(repeating: "*a ", count: 5_000))
        XCTAssertTrue(crowded.allSatisfy { $0.style.isEmpty })
        // Ordinary emphasis and links are unaffected.
        let normal = RichMarkdownReader.inlineRuns("a *b* and [c](https://example.org/x) and `d`")
        XCTAssertTrue(normal.contains(RichBody.Run("b", style: .italic)))
        XCTAssertTrue(normal.contains(RichBody.Run("c", link: URL(string: "https://example.org/x"))))
        XCTAssertTrue(normal.contains(RichBody.Run("d", style: .code)))
    }

    // MARK: What comments need

    func testUnderlineAndImagesSurviveMarkdown() {
        let html = #"<p>a <strong><u>b</u></strong> c</p><p><img src="https://app.example.org/a(1).png" alt="A [chart]"></p>"#
        let body = parse(html)
        XCTAssertEqual(body.markdown, "a **<ins>b</ins>** c\n\n![A \\[chart\\]](https://app.example.org/a\\(1\\).png)")
        XCTAssertEqual(RichBody.parse(markdown: body.markdown), body)
        XCTAssertEqual(parse(body.html), body)
        XCTAssertEqual(RichBody.parse(markdown: "<u>x</u> y")?.html, "<p><u>x</u> y</p>")
    }

    func testItemNumbersAndNamesWithUnderscoresAreNotEscaped() {
        let body = RichBody(blocks: [.paragraph([RichBody.Run("#12 needs @some_one and _this_")])])
        XCTAssertEqual(body.markdown, "#12 needs @some_one and \\_this\\_")
        XCTAssertEqual(RichBody.parse(markdown: body.markdown), body)
        XCTAssertEqual(RichBody(blocks: [.paragraph([RichBody.Run("# not a heading")])]).markdown, "\\# not a heading")
    }

    func testLineBreaksAreKeptWhenAsked() {
        let source = "one\ntwo\n\n```\na\nb\n```\n- x\n- y"
        XCTAssertEqual(RichBody.parse(markdown: source, keepsLineBreaks: true)?.html,
                       "<p>one<br>two</p><pre><code>a\nb</code></pre><ul><li>x</li><li>y</li></ul>")
        XCTAssertEqual(RichBody.parse(markdown: "one\ntwo")?.html, "<p>one two</p>")
    }

    // MARK: Blockers

    func testBodiesThatEitherModeCannotHoldSayWhy() {
        func blockers(_ html: String, _ mode: RichBody.EditMode) -> [String] { parse(html).editingBlockers(for: mode) }
        XCTAssertEqual(blockers(#"<p><img src="https://app.example.org/a.png"></p>"#, .markdown), [])
        XCTAssertEqual(blockers(#"<p><img src="https://app.example.org/a.png"></p>"#, .richText), ["an image"])
        XCTAssertEqual(blockers("<p><u>under</u></p>", .markdown), [])
        XCTAssertEqual(blockers("<p><u>under</u></p>", .richText), [])
        XCTAssertEqual(blockers("<table><tr><td>a</td></tr></table>", .richText), [])
        XCTAssertEqual(blockers("<ul><li>a<table><tr><td>b</td></tr></table></li></ul>", .richText),
                       ["a list item with more than one paragraph", "a table inside a list item"])
        XCTAssertTrue(blockers("<table><tr><td>a</td></tr><tr><td>b</td></tr></table>", .markdown).contains("a table without exactly one header row"))
        XCTAssertTrue(blockers("<table><tr><th>a</th><td colspan=\"2\">b</td></tr></table>", .markdown).contains("a table cell that spans columns"))
        XCTAssertTrue(blockers("<ul><li>a</li></ul><ul><li>b</li></ul>", .markdown).contains("two lists in a row"))
        XCTAssertTrue(blockers("<ul><li><p>a</p><p>b</p></li></ul>", .richText).contains("a list item with more than one paragraph"))
        XCTAssertTrue(blockers("<pre>a</pre><pre>b</pre>", .richText).contains("two code blocks in a row"))
        XCTAssertTrue(blockers("<h2><strong>x</strong></h2>", .richText).contains("bold text inside a heading"))
        XCTAssertEqual(blockers(Self.descriptionSample, .richText), [])
        XCTAssertEqual(blockers(Self.descriptionSample, .markdown), [])
    }
}

import Foundation

/// A comment as formatted blocks: headings, paragraphs
/// with bold, italic and code runs, lists, quotes, code blocks, tables and
/// images.
///
/// The input is another person's HTML or Markdown, so the parser never
/// executes or loads anything: `script`, `style` and similar elements are
/// dropped with their contents, an unknown tag shows only its text, and links
/// are limited to http(s) and mailto.
///
/// `parse` returns nil when the input is too large or too deeply nested to
/// trust; the caller then shows the plain rendering.
public struct RichBody: Equatable, Sendable {

    public let blocks: [Block]

    public init(blocks: [Block]) {
        self.blocks = blocks
    }

    public var isEmpty: Bool { blocks.isEmpty }

    /// Every image in the body, in reading order, including those inside
    /// lists and quotes.
    public var images: [RichBodyImage] {
        var found: [RichBodyImage] = []
        func collect(_ blocks: [Block]) {
            for block in blocks {
                switch block {
                case .image(let image): found.append(image)
                case .quote(let inner): collect(inner)
                case .list(let list): list.items.forEach(collect)
                default: break
                }
            }
        }
        collect(blocks)
        return found
    }

    /// The text alone, laid out the way a plain-text copy should read.
    public var plainText: String {
        blocks.map { Self.text(of: $0) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // MARK: - Model

    public enum Block: Equatable, Sendable {
        case paragraph([Run])
        case heading(level: Int, [Run])
        case codeBlock(String)
        case list(List)
        case quote([Block])
        case table(Table)
        case rule
        case image(RichBodyImage)
    }

    public struct Style: OptionSet, Equatable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1 << 0)
        public static let italic = Style(rawValue: 1 << 1)
        public static let code = Style(rawValue: 1 << 2)
        public static let strikethrough = Style(rawValue: 1 << 3)
        public static let underline = Style(rawValue: 1 << 4)
    }

    /// A stretch of text with one style and, optionally, one link target.
    public struct Run: Equatable, Sendable {
        public var text: String
        public var style: Style
        public var link: URL?

        public init(_ text: String, style: Style = [], link: URL? = nil) {
            self.text = text
            self.style = style
            self.link = link
        }
    }

    public struct List: Equatable, Sendable {
        public let ordered: Bool
        public let start: Int
        public let items: [[Block]]

        public init(ordered: Bool, start: Int = 1, items: [[Block]]) {
            self.ordered = ordered
            self.start = start
            self.items = items
        }
    }

    public enum Alignment: Equatable, Sendable {
        case leading, center, trailing
    }

    public struct Cell: Equatable, Sendable {
        public let runs: [Run]
        public let isHeader: Bool
        public let alignment: Alignment
        public let columnSpan: Int

        public init(runs: [Run], isHeader: Bool = false, alignment: Alignment = .leading, columnSpan: Int = 1) {
            self.runs = runs
            self.isHeader = isHeader
            self.alignment = alignment
            self.columnSpan = columnSpan
        }

        public var text: String { runs.map(\.text).joined() }
    }

    public struct Row: Equatable, Sendable {
        public let cells: [Cell]
        public let isHeader: Bool

        public init(cells: [Cell], isHeader: Bool = false) {
            self.cells = cells
            self.isHeader = isHeader
        }
    }

    public struct Table: Equatable, Sendable {
        public let caption: [Run]
        public let rows: [Row]
        public let columnCount: Int

        public init(caption: [Run] = [], rows: [Row], columnCount: Int) {
            self.caption = caption
            self.rows = rows
            self.columnCount = columnCount
        }

        public var headerRowCount: Int { rows.prefix(while: \.isHeader).count }

        /// Tab-separated rows, which Numbers, Excel and a text editor all
        /// paste as a grid. Line breaks inside a cell become spaces.
        public var tabSeparated: String {
            rows.map { row in
                row.cells.map { $0.text.replacingOccurrences(of: "\n", with: " ") }
                    .joined(separator: "\t")
            }
            .joined(separator: "\n")
        }
    }

    // MARK: - Plain text

    private static func text(of block: Block) -> String {
        switch block {
        case .paragraph(let runs), .heading(_, let runs):
            return runs.map(\.text).joined()
        case .codeBlock(let code):
            return code
        case .list(let list):
            var lines: [String] = []
            for (index, item) in list.items.enumerated() {
                let marker = list.ordered ? "\(list.start + index). " : "• "
                let body = item.map { text(of: $0) }.filter { !$0.isEmpty }.joined(separator: "\n")
                let indent = String(repeating: " ", count: marker.count)
                let parts = body.components(separatedBy: "\n")
                for (lineIndex, line) in parts.enumerated() {
                    lines.append((lineIndex == 0 ? marker : indent) + line)
                }
            }
            return lines.joined(separator: "\n")
        case .quote(let inner):
            return inner.map { text(of: $0) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                .components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
        case .table(let table):
            return table.tabSeparated
        case .rule:
            return "---"
        case .image(let image):
            return image.alt ?? ""
        }
    }

    // MARK: - Parsing

    /// Longest HTML the parser will take, in characters.
    public static let maxInputLength = 200_000

    /// Numbers an ordered list may start from; anything else starts at 1.
    public static let maxListStart = 0...1_000_000

    /// Parse `html`, resolving relative links and image sources against
    /// `webRoot`. Nil when the input is too large, too deep or too busy to
    /// trust.
    public static func parse(_ html: String, webRoot: URL?) -> RichBody? {
        guard html.count <= maxInputLength else { return nil }
        var dom = DOMBuilder()
        dom.run(html)
        if dom.failed { return nil }

        let context = BlockWalker.Context(webRoot: webRoot)
        var out: [Block] = []
        var pending: [Run] = []
        BlockWalker.walk(dom.root.children, style: [], link: nil, context: context, out: &out, pending: &pending)
        BlockWalker.flush(&pending, into: &out)
        return RichBody(blocks: out)
    }

    // MARK: - Plain text from HTML

    /// A body as plain text for copying, quoting, previews and the editing
    /// box: paragraphs, headings and tables separated by blank lines, list
    /// items one per line with their numbers or bullets, `<br>` as a line
    /// break. Uses the formatted parse, and the line-based fallback when the
    /// input is too large or deep for it.
    public static func plainText(fromHTML html: String, webRoot: URL? = nil) -> String {
        if let body = parse(html, webRoot: webRoot) { return body.plainText }
        return fallbackPlainText(html)
    }

    /// Flatten HTML without building blocks: every closing block tag and
    /// `<br>` ends a line, list items start with a bullet, then tags go and
    /// entities decode. Blocks never run together.
    public static func fallbackPlainText(_ html: String) -> String {
        var text = html
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        text = text.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: options)
        text = text.replacingOccurrences(of: "<(ul|ol)(\\s[^>]*)?>", with: "\n", options: options)
        text = text.replacingOccurrences(of: "<li(\\s[^>]*)?>", with: "• ", options: options)
        text = text.replacingOccurrences(of: "</(p|div|li|tr|h[1-6]|ul|ol|table|blockquote|pre)\\s*>", with: "\n", options: options)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = RichHTMLText.decodeEntities(text.replacingOccurrences(of: "&nbsp;", with: "\u{00A0}"))
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        text = text.replacingOccurrences(of: "[ \\t]+\n", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let hardBreak: Character = "\u{2028}"
}

// MARK: - DOM

private final class Node {
    let tag: String
    let attrs: String
    var text: String
    var children: [Node] = []

    init(tag: String, attrs: String = "", text: String = "") {
        self.tag = tag
        self.attrs = attrs
        self.text = text
    }

    static let textTag = "#text"
    var isText: Bool { tag == Node.textTag }
}

/// A forgiving HTML reader: it builds a tree from whatever it is given and
/// never throws. Unmatched, misnested and unknown tags all produce some tree.
private struct DOMBuilder {
    static let voidTags: Set<String> = [
        "br", "hr", "img", "input", "meta", "link", "col", "wbr", "area", "base", "embed", "source", "track", "param",
    ]
    /// Elements whose contents are never shown and may not be parsed as markup.
    static let skippedTags: Set<String> = ["script", "style", "template", "head", "title", "noscript"]
    static let maxDepth = 64
    static let maxNodes = 20_000

    let root = Node(tag: "#root")
    var stack: [Node] = []
    var nodeCount = 0
    var failed = false
    var gtCache: String.Index?
    var gtCache_from = "".startIndex
    var noMoreGreaterThan = false
    var quoteBudget = 1_000_000

    init() { stack = [root] }

    private var top: Node { stack[stack.count - 1] }

    mutating func run(_ html: String) {
        var index = html.startIndex
        let end = html.endIndex
        while index < end, !failed {
            guard html[index] == "<" else {
                let next = html[index...].firstIndex(of: "<") ?? end
                appendText(String(html[index..<next]))
                index = next
                continue
            }
            let afterLT = html.index(after: index)
            guard afterLT < end else {
                appendText("<")
                break
            }
            let c = html[afterLT]
            if c == "!" {
                if html[index...].hasPrefix("<!--") {
                    index = html.range(of: "-->", range: index..<end)?.upperBound ?? end
                } else {
                    index = html[index...].firstIndex(of: ">").map { html.index(after: $0) } ?? end
                }
            } else if c == "?" {
                index = html[index...].firstIndex(of: ">").map { html.index(after: $0) } ?? end
            } else if c == "/" {
                let nameStart = html.index(after: afterLT)
                guard nameStart < end, html[nameStart].isASCIILetter, let close = tagEnd(in: html, from: nameStart) else {
                    appendText("<")
                    index = afterLT
                    continue
                }
                let name = tagName(html[nameStart..<close])
                closeTag(name)
                index = html.index(after: close)
            } else if c.isASCIILetter {
                guard let close = tagEnd(in: html, from: afterLT) else {
                    appendText("<")
                    index = afterLT
                    continue
                }
                let body = html[afterLT..<close]
                let name = tagName(body)
                // Attribute values are read with regular expressions; a bounded
                // string keeps that linear.
                let attrs = String(body.dropFirst(name.count).prefix(4_000))
                let selfClosing = body.hasSuffix("/")
                let afterTag = html.index(after: close)
                if Self.skippedTags.contains(name) {
                    index = selfClosing ? afterTag : skipRaw(name, in: html, from: afterTag)
                } else {
                    openTag(name, attrs: attrs, selfClosing: selfClosing)
                    index = afterTag
                }
            } else {
                appendText("<")
                index = afterLT
            }
        }
    }

    // MARK: Tokens

    private func tagName(_ body: Substring) -> String {
        body.prefix(while: { $0.isASCIILetter || $0.isNumber }).lowercased()
    }

    /// The first `>` at or after `from`, found without rescanning: a search
    /// that has already passed `from` and found its `>` is reused, and one
    /// that found none means no later position will either. Total work over
    /// a document stays linear however many `<` it holds.
    private mutating func nextGreaterThan(in html: String, from: String.Index) -> String.Index? {
        if noMoreGreaterThan { return nil }
        if let cached = gtCache, from >= gtCache_from, from <= cached { return cached }
        guard let found = html[from...].firstIndex(of: ">") else {
            noMoreGreaterThan = true
            return nil
        }
        gtCache = found
        gtCache_from = from
        return found
    }

    /// The `>` that ends the tag starting at `from`, skipping any inside a
    /// quoted attribute value. Quote scanning is limited per tag and across
    /// the document; past either limit, or when quotes are unbalanced, the
    /// first `>` ends the tag, so a stray apostrophe can't swallow the
    /// document or make the scan quadratic.
    private mutating func tagEnd(in html: String, from: String.Index) -> String.Index? {
        guard let plain = nextGreaterThan(in: html, from: from) else { return nil }
        guard quoteBudget > 0 else { return plain }
        var quote: Character?
        var index = from
        var scanned = 0
        while index < html.endIndex, scanned < 2_000 {
            let c = html[index]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == ">" {
                quoteBudget -= scanned
                return index
            }
            index = html.index(after: index)
            scanned += 1
        }
        quoteBudget -= scanned
        return plain
    }

    /// Past the closing tag of a skipped element, or the end of the input
    /// when it never closes, so an unterminated `<script>` drops the rest
    /// rather than showing it.
    private func skipRaw(_ name: String, in html: String, from: String.Index) -> String.Index {
        guard let close = html.range(of: "</" + name, options: .caseInsensitive, range: from..<html.endIndex) else {
            return html.endIndex
        }
        guard let gt = html[close.upperBound...].firstIndex(of: ">") else { return html.endIndex }
        return html.index(after: gt)
    }

    // MARK: Tree

    private mutating func appendText(_ raw: String) {
        guard !raw.isEmpty else { return }
        let text = RichHTMLText.decodeEntities(raw.replacingOccurrences(of: "&nbsp;", with: "\u{00A0}"))
        if let last = top.children.last, last.isText {
            last.text += text
            return
        }
        guard count() else { return }
        top.children.append(Node(tag: Node.textTag, text: text))
    }

    private mutating func count() -> Bool {
        nodeCount += 1
        if nodeCount > Self.maxNodes { failed = true }
        return !failed
    }

    private mutating func openTag(_ name: String, attrs: String, selfClosing: Bool) {
        closeImplied(for: name)
        guard count() else { return }
        let node = Node(tag: name, attrs: attrs)
        top.children.append(node)
        if Self.voidTags.contains(name) || selfClosing { return }
        if stack.count >= Self.maxDepth {
            failed = true
            return
        }
        stack.append(node)
    }

    private mutating func closeTag(_ name: String) {
        guard !Self.voidTags.contains(name) else { return }
        // Don't let a stray close tag reach out of a table cell, list item or
        // quote and cut off its parent. Structural tags may close the
        // unclosed items inside them, which HTML allows.
        let barriers: Set<String>
        switch name {
        case "ul", "ol": barriers = ["table", "td", "th", "blockquote"]
        case "table": barriers = ["blockquote"]
        case "tr", "thead", "tbody", "tfoot": barriers = ["table"]
        case "td", "th": barriers = ["tr", "table"]
        case "li": barriers = ["ul", "ol"]
        default: barriers = ["td", "th", "table", "li", "blockquote"]
        }
        var index = stack.count - 1
        while index >= 1 {
            let tag = stack[index].tag
            if tag == name {
                stack.removeSubrange(index...)
                return
            }
            if barriers.contains(tag) { return }
            index -= 1
        }
    }

    /// HTML closes some elements implicitly: a new `<li>` ends the open one,
    /// a new `<tr>` ends the open row, a block ends an open paragraph.
    private mutating func closeImplied(for name: String) {
        switch name {
        case "li": popIfOpen(["li"], barrier: ["ul", "ol"])
        case "td", "th": popIfOpen(["td", "th"], barrier: ["tr", "table"])
        case "tr": popIfOpen(["tr"], barrier: ["table"])
        case "thead", "tbody", "tfoot": popIfOpen(["thead", "tbody", "tfoot"], barrier: ["table"])
        case "p", "div", "ul", "ol", "table", "pre", "blockquote", "hr", "h1", "h2", "h3", "h4", "h5", "h6",
             "section", "article", "dl", "figure":
            popIfOpen(["p"], barrier: ["td", "th", "li", "blockquote", "div", "table"])
        default: break
        }
    }

    private mutating func popIfOpen(_ targets: Set<String>, barrier: Set<String>) {
        var index = stack.count - 1
        while index >= 1 {
            let tag = stack[index].tag
            if targets.contains(tag) {
                stack.removeSubrange(index...)
                return
            }
            if barrier.contains(tag) { return }
            index -= 1
        }
    }
}

private extension Character {
    var isASCIILetter: Bool {
        guard let ascii = asciiValue else { return false }
        return (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122)
    }
}

// MARK: - Blocks

private enum BlockWalker {
    typealias Block = RichBody.Block
    typealias Run = RichBody.Run
    typealias Style = RichBody.Style

    struct Context {
        let webRoot: URL?
    }

    static let blockContainers: Set<String> = [
        "p", "div", "section", "article", "aside", "header", "footer", "main", "nav", "figure", "figcaption",
        "details", "summary", "address", "center", "form", "fieldset", "legend", "dl", "dt", "dd", "body", "html",
        "hgroup", "li", "tr", "thead", "tbody", "tfoot", "td", "th", "caption", "colgroup",
    ]

    static func walk(_ nodes: [Node], style: Style, link: URL?, context: Context,
                     out: inout [Block], pending: inout [Run]) {
        for node in nodes {
            if node.isText {
                pending.append(Run(node.text, style: style, link: link))
                continue
            }
            let tag = node.tag
            if let (innerStyle, innerLink) = inline(tag, attrs: node.attrs, style: style, link: link, context: context) {
                walk(node.children, style: innerStyle, link: innerLink, context: context, out: &out, pending: &pending)
                continue
            }
            switch tag {
            case "br":
                pending.append(Run(String(RichBody.hardBreak), style: style, link: link))
            case "img":
                flush(&pending, into: &out)
                if let image = image(node, context: context) { out.append(.image(image)) }
            case "hr":
                flush(&pending, into: &out)
                out.append(.rule)
            case "h1", "h2", "h3", "h4", "h5", "h6":
                flush(&pending, into: &out)
                let level = Int(tag.dropFirst()) ?? 2
                let runs = finalize(collectInline(node.children, style: style, link: link, context: context))
                if !runs.isEmpty { out.append(.heading(level: level, runs)) }
            case "pre":
                flush(&pending, into: &out)
                let code = preformatted(node)
                if !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.codeBlock(code)) }
            case "ul", "ol":
                flush(&pending, into: &out)
                if let list = list(node, ordered: tag == "ol", style: style, link: link, context: context) {
                    out.append(.list(list))
                }
            case "blockquote":
                flush(&pending, into: &out)
                var inner: [Block] = []
                var innerPending: [Run] = []
                walk(node.children, style: style, link: link, context: context, out: &inner, pending: &innerPending)
                flush(&innerPending, into: &inner)
                if !inner.isEmpty { out.append(.quote(inner)) }
            case "table":
                flush(&pending, into: &out)
                if let table = table(node, style: style, link: link, context: context) {
                    out.append(.table(table))
                } else {
                    walk(node.children, style: style, link: link, context: context, out: &out, pending: &pending)
                    flush(&pending, into: &out)
                }
            case _ where blockContainers.contains(tag):
                flush(&pending, into: &out)
                let before = out.count
                walk(node.children, style: style, link: link, context: context, out: &out, pending: &pending)
                flush(&pending, into: &out)
                // A paragraph holding only a line break is a deliberate blank line.
                if out.count == before, isBlankLine(node) { out.append(.paragraph([])) }
            default:
                // An unknown tag shows only its text.
                walk(node.children, style: style, link: link, context: context, out: &out, pending: &pending)
            }
        }
    }

    /// A `<p>` that is empty or holds only whitespace, non-breaking spaces and
    /// line breaks, or a `<div>` that holds a line break or non-breaking
    /// space and nothing else. Editors write these for a blank line.
    static func isBlankLine(_ node: Node) -> Bool {
        guard node.tag == "p" || node.tag == "div" else { return false }
        var sawBreak = false
        for child in node.children {
            if child.isText {
                guard child.text.allSatisfy({ isCollapsible($0) || $0 == "\u{00A0}" }) else { return false }
                if child.text.contains("\u{00A0}") { sawBreak = true }
            } else if child.tag == "br" {
                sawBreak = true
            } else {
                return false
            }
        }
        return node.tag == "p" || sawBreak
    }

    static func flush(_ pending: inout [Run], into out: inout [Block]) {
        let runs = finalize(pending)
        pending = []
        if !runs.isEmpty { out.append(.paragraph(runs)) }
    }

    // MARK: Inline

    /// The style and link in force inside `tag`, or nil when `tag` is not an
    /// inline formatting element.
    static func inline(_ tag: String, attrs: String, style: Style, link: URL?, context: Context) -> (Style, URL?)? {
        var style = style
        var link = link
        switch tag {
        case "b", "strong": style.insert(.bold)
        case "i", "em", "cite", "dfn", "var": style.insert(.italic)
        case "u", "ins": style.insert(.underline)
        case "s", "strike", "del": style.insert(.strikethrough)
        case "code", "kbd", "samp", "tt": style.insert(.code)
        case "a":
            if let href = RichHTMLText.attribute("href", in: attrs) {
                link = RichLinkDetector.linkTarget(RichHTMLText.decodeEntities(href), webRoot: context.webRoot)
            }
        case "span", "font", "mark", "small", "big", "sub", "sup", "abbr", "acronym", "label", "q", "time",
             "bdi", "bdo", "data", "wbr", "ruby", "rt", "rp":
            break
        default:
            return nil
        }
        style.formUnion(cssStyle(attrs))
        return (style, link)
    }

    /// Formatting an inline `style` attribute asks for. Editors that paste
    /// from other apps write bold and italic this way instead of with tags.
    static func cssStyle(_ attrs: String) -> Style {
        guard let css = RichHTMLText.attribute("style", in: attrs)?.lowercased() else { return [] }
        var style: Style = []
        for declaration in css.split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let value = parts[1]
            switch parts[0] {
            case "font-weight":
                if value == "bold" || value == "bolder" || (Int(value).map { $0 >= 600 } ?? false) { style.insert(.bold) }
            case "font-style":
                if value == "italic" || value == "oblique" { style.insert(.italic) }
            case "text-decoration", "text-decoration-line":
                if value.contains("underline") { style.insert(.underline) }
                if value.contains("line-through") { style.insert(.strikethrough) }
            default:
                break
            }
        }
        return style
    }

    /// Inline content of `nodes`, for a heading or a table cell: block
    /// elements inside become line breaks, list items get a bullet.
    static func collectInline(_ nodes: [Node], style: Style, link: URL?, context: Context) -> [Run] {
        var runs: [Run] = []
        collectInline(nodes, style: style, link: link, context: context, into: &runs)
        return runs
    }

    private static func collectInline(_ nodes: [Node], style: Style, link: URL?, context: Context,
                                      into runs: inout [Run]) {
        func ensureBreak() {
            guard let last = runs.last, !last.text.hasSuffix(String(RichBody.hardBreak)) else { return }
            runs.append(Run(String(RichBody.hardBreak)))
        }
        for node in nodes {
            if node.isText {
                runs.append(Run(node.text, style: style, link: link))
                continue
            }
            if let (innerStyle, innerLink) = inline(node.tag, attrs: node.attrs, style: style, link: link, context: context) {
                collectInline(node.children, style: innerStyle, link: innerLink, context: context, into: &runs)
                continue
            }
            switch node.tag {
            case "br":
                runs.append(Run(String(RichBody.hardBreak)))
            case "img":
                break
            case "td", "th":
                collectInline(node.children, style: style, link: link, context: context, into: &runs)
                runs.append(Run(" "))
            case "li":
                ensureBreak()
                runs.append(Run("• "))
                collectInline(node.children, style: style, link: link, context: context, into: &runs)
                ensureBreak()
            default:
                let isBlock = blockContainers.contains(node.tag)
                    || ["h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "table", "pre", "blockquote"].contains(node.tag)
                if isBlock { ensureBreak() }
                collectInline(node.children, style: style, link: link, context: context, into: &runs)
                if isBlock { ensureBreak() }
            }
        }
    }

    // MARK: Whitespace and links

    private static func isCollapsible(_ c: Character) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\r\n" || c == "\u{0C}"
    }

    /// Collapse whitespace the way a browser does, turn hard breaks into
    /// newlines, trim both ends, link bare web and email addresses, and merge
    /// neighbours that share a style. Empty when nothing visible is left.
    static func finalize(_ runs: [Run]) -> [Run] {
        var collapsed: [Run] = []
        var atLineStart = true
        var afterSpace = false
        for run in runs {
            var text = ""
            for c in run.text {
                if c == RichBody.hardBreak {
                    // No space dangles at the end of a line.
                    if afterSpace {
                        if text.last == " " {
                            text.removeLast()
                        } else if let last = collapsed.last, last.text.hasSuffix(" ") {
                            collapsed[collapsed.count - 1].text.removeLast()
                        }
                    }
                    text.append("\n")
                    atLineStart = true
                    afterSpace = false
                } else if isCollapsible(c) {
                    if !atLineStart, !afterSpace {
                        text.append(" ")
                        afterSpace = true
                    }
                } else {
                    text.append(c)
                    atLineStart = false
                    afterSpace = false
                }
            }
            if !text.isEmpty { collapsed.append(Run(text, style: run.style, link: run.link)) }
        }
        // Newlines at either end are not content.
        while let first = collapsed.first {
            let trimmed = String(first.text.drop(while: { $0 == "\n" }))
            if trimmed.isEmpty { collapsed.removeFirst(); continue }
            collapsed[0].text = trimmed
            break
        }
        while let last = collapsed.last {
            var text = last.text
            while text.last == "\n" || text.last == " " { text.removeLast() }
            if text.isEmpty { collapsed.removeLast(); continue }
            collapsed[collapsed.count - 1].text = text
            break
        }
        guard collapsed.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return []
        }

        var linked: [Run] = []
        for run in collapsed {
            if run.link != nil || run.style.contains(.code) {
                linked.append(run)
            } else {
                for piece in RichLinkDetector.runs(in: run.text) {
                    linked.append(Run(piece.text, style: run.style, link: piece.link))
                }
            }
        }
        return canonicalRuns(linked)
    }

    /// Runs in their one canonical form: whitespace at the edge of a styled
    /// or linked run sits outside it as plain text (Markdown cannot style a
    /// space, and a space inside a link underlines it), empty runs are gone
    /// and neighbours with the same style and link are merged.
    static func canonicalRuns(_ runs: [Run]) -> [Run] {
        func isEdge(_ c: Character) -> Bool { c == " " || c == "\n" }
        var split: [Run] = []
        for run in runs where !run.text.isEmpty {
            if run.style.isEmpty, run.link == nil {
                split.append(run)
                continue
            }
            let leading = String(run.text.prefix(while: isEdge))
            if leading.count == run.text.count {
                split.append(Run(run.text))
                continue
            }
            var core = String(run.text.dropFirst(leading.count))
            var trailing = ""
            while let last = core.last, isEdge(last) {
                trailing.insert(last, at: trailing.startIndex)
                core.removeLast()
            }
            if !leading.isEmpty { split.append(Run(leading)) }
            split.append(Run(core, style: run.style, link: run.link))
            if !trailing.isEmpty { split.append(Run(trailing)) }
        }
        var merged: [Run] = []
        for run in split {
            if let last = merged.last, last.style == run.style, last.link == run.link {
                merged[merged.count - 1].text += run.text
            } else {
                merged.append(run)
            }
        }
        return merged
    }

    // MARK: Elements

    static func image(_ node: Node, context: Context) -> RichBodyImage? {
        let shown = RichHTMLText.attribute("src", in: node.attrs)
            .flatMap { RichImageResolver.resolve(RichHTMLText.decodeEntities($0), webRoot: context.webRoot) }
        // Some uploaders write a thumbnail in `src` and the original in
        // `data-image-url`; the original is the one to show.
        let full = RichHTMLText.attribute("data-image-url", in: node.attrs)
            .flatMap { RichImageResolver.resolve(RichHTMLText.decodeEntities($0), webRoot: context.webRoot) }
        guard let source = full ?? shown else { return nil }
        let alt = RichHTMLText.attribute("alt", in: node.attrs)
            .map { RichHTMLText.decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        return RichBodyImage(source: source, fallback: source == shown ? nil : shown, alt: alt)
    }

    /// The text of a `<pre>`, line breaks and indentation intact.
    static func preformatted(_ node: Node) -> String {
        func gather(_ nodes: [Node], into text: inout String) {
            for child in nodes {
                if child.isText {
                    text += child.text
                } else if child.tag == "br" {
                    text += "\n"
                } else {
                    gather(child.children, into: &text)
                }
            }
        }
        var text = ""
        gather(node.children, into: &text)
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        if text.hasPrefix("\n") { text.removeFirst() }
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    static func list(_ node: Node, ordered: Bool, style: Style, link: URL?, context: Context) -> RichBody.List? {
        var items: [[Block]] = []
        for child in node.children {
            var inner: [Block] = []
            var pending: [Run] = []
            if child.tag == "li" {
                walk(child.children, style: style, link: link, context: context, out: &inner, pending: &pending)
            } else if child.isText, child.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            } else {
                walk([child], style: style, link: link, context: context, out: &inner, pending: &pending)
            }
            flush(&pending, into: &inner)
            if !inner.isEmpty { items.append(inner) }
        }
        guard !items.isEmpty else { return nil }
        // A hostile `start` near Int.max would overflow the item numbering.
        var start = 1
        if ordered, let parsed = RichHTMLText.attribute("start", in: node.attrs).flatMap({ Int($0) }),
           RichBody.maxListStart.contains(parsed) {
            start = parsed
        }
        return RichBody.List(ordered: ordered, start: start, items: items)
    }

    // MARK: Tables

    static let maxTableRows = 500
    static let maxTableColumns = 50

    static func table(_ node: Node, style: Style, link: URL?, context: Context) -> RichBody.Table? {
        var rowNodes: [(node: Node, inHead: Bool)] = []
        var caption: [Run] = []
        func gather(_ nodes: [Node], inHead: Bool) {
            for child in nodes {
                switch child.tag {
                case "tr": rowNodes.append((child, inHead))
                case "thead": gather(child.children, inHead: true)
                case "tbody", "tfoot": gather(child.children, inHead: false)
                case "caption": caption = finalize(collectInline(child.children, style: style, link: link, context: context))
                default: break
                }
            }
        }
        gather(node.children, inHead: false)
        guard !rowNodes.isEmpty, rowNodes.count <= maxTableRows else { return nil }

        struct RawCell {
            let runs: [Run]
            let isHeader: Bool
            let alignment: RichBody.Alignment?
            let span: Int
        }
        var rawRows: [(cells: [RawCell], header: Bool)] = []
        for (rowNode, inHead) in rowNodes {
            var cells: [RawCell] = []
            for cell in rowNode.children where cell.tag == "td" || cell.tag == "th" {
                let span = min(max(RichHTMLText.attribute("colspan", in: cell.attrs).flatMap { Int($0) } ?? 1, 1), maxTableColumns)
                cells.append(RawCell(
                    runs: finalize(collectInline(cell.children, style: style, link: link, context: context)),
                    isHeader: cell.tag == "th",
                    alignment: alignment(of: cell.attrs),
                    span: span
                ))
            }
            guard !cells.isEmpty else { continue }
            rawRows.append((cells, inHead || cells.allSatisfy(\.isHeader)))
        }
        guard !rawRows.isEmpty else { return nil }
        // A first row made only of bold cells is a header written without
        // `<th>`, which editors commonly produce.
        if rawRows.count > 1, !rawRows[0].header,
           rawRows[0].cells.allSatisfy({ !$0.runs.isEmpty && $0.runs.allSatisfy { $0.style.contains(.bold) } }) {
            rawRows[0].header = true
        }
        let columnCount = rawRows.map { $0.cells.reduce(0) { $0 + $1.span } }.max() ?? 0
        guard columnCount > 0, columnCount <= maxTableColumns else { return nil }

        // A column takes the first alignment any of its cells states.
        var columnAlignment = [RichBody.Alignment?](repeating: nil, count: columnCount)
        for row in rawRows {
            var column = 0
            for cell in row.cells {
                if cell.span == 1, column < columnCount, columnAlignment[column] == nil {
                    columnAlignment[column] = cell.alignment
                }
                column += cell.span
            }
        }

        // Only the rows at the top that are headers count as the header.
        var leadingHeader = true
        var rows: [RichBody.Row] = []
        for row in rawRows {
            leadingHeader = leadingHeader && row.header
            var column = 0
            var cells: [RichBody.Cell] = []
            for cell in row.cells {
                let resolved = cell.alignment ?? (column < columnCount ? columnAlignment[column] : nil) ?? .leading
                cells.append(RichBody.Cell(runs: cell.runs, isHeader: cell.isHeader || leadingHeader,
                                              alignment: resolved, columnSpan: cell.span))
                column += cell.span
            }
            rows.append(RichBody.Row(cells: cells, isHeader: leadingHeader))
        }
        return RichBody.Table(caption: caption, rows: rows, columnCount: columnCount)
    }

    static func alignment(of attrs: String) -> RichBody.Alignment? {
        var value = RichHTMLText.attribute("align", in: attrs)?.lowercased()
        if let css = RichHTMLText.attribute("style", in: attrs)?.lowercased() {
            for declaration in css.split(separator: ";") {
                let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, parts[0] == "text-align" { value = parts[1] }
            }
        }
        switch value {
        case "right", "end": return .trailing
        case "center": return .center
        case "left", "start", "justify": return .leading
        default: return nil
        }
    }
}

extension RichBody {
    /// Collapse whitespace, link bare addresses and put runs in canonical form.
    static func finalizeRuns(_ runs: [Run]) -> [Run] { BlockWalker.finalize(runs) }
}

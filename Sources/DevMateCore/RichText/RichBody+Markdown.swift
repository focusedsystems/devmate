import Foundation

// MARK: - Markdown out

extension RichBody {

    /// The body as Markdown: headings, bold, italic, strikethrough, inline
    /// code, code blocks, links, ordered and unordered lists with nesting,
    /// block quotes, rules and pipe tables. `parse(markdown:)` reads it back
    /// to the same body for everything `editingBlockers(for: .markdown)`
    /// does not list.
    public var markdown: String {
        RichMarkdownWriter.lines(blocks).joined(separator: "\n")
    }

    /// Longest Markdown the parser will take, in characters.
    public static let maxMarkdownLength = 200_000

    /// Parse Markdown into a body. Nil when the input is too large. Text
    /// that is not Markdown syntax is plain text; nothing is ever treated as
    /// HTML, so a tag typed in Markdown stays text.
    /// `keepsLineBreaks` reads every line break as one, as hosts do in a comment.
    public static func parse(markdown: String, keepsLineBreaks: Bool = false) -> RichBody? {
        guard markdown.count <= maxMarkdownLength else { return nil }
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n").map(RichMarkdownReader.expandTabs)
        if keepsLineBreaks { lines = RichMarkdownReader.keepingLineBreaks(lines) }
        return RichBody(blocks: RichMarkdownReader.blocks(lines[...], depth: 0))
    }
}

// MARK: - Writer

enum RichMarkdownWriter {

    typealias Block = RichBody.Block
    typealias Run = RichBody.Run

    static func lines(_ blocks: [Block]) -> [String] {
        var out: [String] = []
        for block in blocks {
            let rendered = lines(block)
            if rendered.isEmpty { continue }
            if !out.isEmpty { out.append("") }
            out += rendered
        }
        return out
    }

    static func lines(_ block: Block) -> [String] {
        switch block {
        case .paragraph(let runs):
            return runs.isEmpty ? ["&nbsp;"] : inline(runs).components(separatedBy: "\n")
        case .heading(let level, let runs):
            return [String(repeating: "#", count: min(max(level, 1), 6)) + " " + inline(runs).replacingOccurrences(of: "\n", with: " ")]
        case .codeBlock(let code):
            var longest = 0, current = 0
            for c in code { if c == "`" { current += 1; longest = max(longest, current) } else { current = 0 } }
            let fence = String(repeating: "`", count: max(3, longest + 1))
            return [fence] + code.components(separatedBy: "\n") + [fence]
        case .list(let list):
            return listLines(list)
        case .quote(let inner):
            return lines(inner).map { $0.isEmpty ? ">" : "> " + $0 }
        case .table(let table):
            return tableLines(table)
        case .rule:
            return ["---"]
        case .image(let image):
            guard let url = image.remoteURL, let source = RichHTMLWriter.safeLink(url) else { return [] }
            let alt = escape((image.alt ?? "").replacingOccurrences(of: "\n", with: " "), atLineStart: false, inTable: false)
            return ["![\(alt)](\(destination(source)))"]
        }
    }

    private static func listLines(_ list: RichBody.List) -> [String] {
        var out: [String] = []
        for (index, item) in list.items.enumerated() {
            let marker = list.ordered ? "\(list.start + index). " : "- "
            let indent = String(repeating: " ", count: marker.count)
            var body: [String] = []
            for (blockIndex, block) in item.enumerated() {
                let rendered = lines(block)
                if rendered.isEmpty { continue }
                if blockIndex > 0 {
                    // A nested list follows its paragraph directly; other
                    // blocks are separated by a blank line.
                    if case .list = block {} else { body.append("") }
                }
                body += rendered
            }
            if body.isEmpty { body = [""] }
            out.append(marker + body[0])
            for line in body.dropFirst() { out.append(line.isEmpty ? "" : indent + line) }
        }
        return out
    }

    private static func tableLines(_ table: RichBody.Table) -> [String] {
        func row(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        guard let header = table.rows.first else { return [] }
        let columns = table.columnCount
        var alignments = [RichBody.Alignment](repeating: .leading, count: columns)
        for (i, cell) in header.cells.enumerated() where i < columns { alignments[i] = cell.alignment }
        let rule = alignments.map { alignment -> String in
            switch alignment {
            case .leading: return "---"
            case .center: return ":---:"
            case .trailing: return "---:"
            }
        }
        var out = [row(header.cells.map { cellText($0) }), row(rule)]
        for body in table.rows.dropFirst() { out.append(row(body.cells.map { cellText($0) })) }
        return out
    }

    private static func cellText(_ cell: RichBody.Cell) -> String {
        let text = inline(cell.runs, inTable: true).replacingOccurrences(of: "\n", with: " ")
        return text.isEmpty ? " " : text
    }

    // MARK: Inline

    private enum Emphasis: CaseIterable {
        case bold, italic, strike

        var delimiter: String {
            switch self {
            case .bold: return "**"
            case .italic: return "*"
            case .strike: return "~~"
            }
        }
    }

    private static func emphasis(of style: RichBody.Style) -> [Emphasis] {
        var list: [Emphasis] = []
        if style.contains(.bold) { list.append(.bold) }
        if style.contains(.italic) { list.append(.italic) }
        if style.contains(.strikethrough) { list.append(.strike) }
        return list
    }

    /// Runs as Markdown. Emphasis is opened and closed in one fixed order so
    /// neighbouring runs share delimiters, and an emphasis that closes
    /// right before another opens is separated by an empty HTML comment so
    /// the delimiters cannot run together.
    static func inline(_ runs: [Run], inTable: Bool = false) -> String {
        var out = ""
        var open: [Emphasis] = []
        var atLineStart = true
        var lastWasCloser = false

        func closeAll(from count: Int) {
            while open.count > count {
                out += open.removeLast().delimiter
                lastWasCloser = true
            }
        }

        for (index, run) in runs.enumerated() {
            let target = emphasis(of: run.style)
            var common = 0
            while common < open.count, common < target.count, open[common] == target[common] { common += 1 }
            closeAll(from: common)
            for emphasis in target.dropFirst(common) {
                if lastWasCloser { out += "<!---->" }
                out += emphasis.delimiter
                open.append(emphasis)
                lastWasCloser = false
            }
            let neighbours = (index > 0 ? runs[index - 1].text.last : nil, index + 1 < runs.count ? runs[index + 1].text.first : nil)
            let segments = run.text.components(separatedBy: "\n")
            for (index, segment) in segments.enumerated() {
                if index > 0 {
                    out += "\\\n"
                    atLineStart = true
                }
                guard !segment.isEmpty else { continue }
                out += piece(segment, run: run, atLineStart: atLineStart, inTable: inTable,
                             bareAllowed: segments.count == 1 && isBoundary(neighbours.0) && isBoundary(neighbours.1))
                atLineStart = false
                lastWasCloser = false
            }
        }
        closeAll(from: 0)
        return out
    }

    /// A character that cannot run on into a bare address: a space, a line
    /// break, or nothing at all.
    private static func isBoundary(_ c: Character?) -> Bool {
        guard let c else { return true }
        return c == " " || c == "\n"
    }

    private static func piece(_ text: String, run: Run, atLineStart: Bool, inTable: Bool, bareAllowed: Bool) -> String {
        // An address that reads back as the same link needs no brackets.
        if bareAllowed, run.style.isEmpty, let link = run.link, let href = RichHTMLWriter.safeLink(link), href == text || href == "mailto:" + text {
            let detected = RichLinkDetector.runs(in: text)
            if detected.count == 1, detected[0].link == link {
                return escape(text, atLineStart: atLineStart, inTable: inTable)
            }
        }
        var content: String
        if run.style.contains(.code) {
            content = codeSpan(text, inTable: inTable)
        } else {
            content = escape(text, atLineStart: atLineStart && run.link == nil, inTable: inTable)
        }
        // Markdown has no underline of its own; the hosts that show Markdown
        // underline inserted text.
        if run.style.contains(.underline) { content = "<ins>\(content)</ins>" }
        if let link = run.link, let href = RichHTMLWriter.safeLink(link) {
            content = "[\(content)](\(destination(href)))"
        }
        return content
    }

    private static func destination(_ href: String) -> String {
        href.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(")
            .replacingOccurrences(of: ")", with: "\\)")
    }

    private static func codeSpan(_ text: String, inTable: Bool) -> String {
        var longest = 0, current = 0
        for c in text { if c == "`" { current += 1; longest = max(longest, current) } else { current = 0 } }
        let fence = String(repeating: "`", count: longest + 1)
        var body = inTable ? text.replacingOccurrences(of: "|", with: "\\|") : text
        if body.hasPrefix("`") || body.hasSuffix("`") || body.hasPrefix(" ") || body.hasSuffix(" ") { body = " " + body + " " }
        return fence + body + fence
    }

    /// Backslash-escape what Markdown would read as syntax, and a block
    /// marker at the start of a line.
    static func escape(_ text: String, atLineStart: Bool, inTable: Bool) -> String {
        var out = ""
        let chars = Array(text)
        var index = 0
        if atLineStart {
            if let first = chars.first, ">-+|=".contains(first) || (first == "#" && startsHeading(chars)) {
                out += "\\"
            } else {
                var digits = 0
                while digits < chars.count, chars[digits].isASCII, chars[digits].isNumber { digits += 1 }
                if digits > 0, digits < chars.count, chars[digits] == "." || chars[digits] == ")" {
                    out += String(chars[0..<digits]) + "\\"
                    index = digits
                }
            }
        }
        while index < chars.count {
            let c = chars[index]
            if "\\*`[]<~".contains(c) || (c == "&" && mayStartEntity(chars, index)) || (inTable && c == "|") || (c == "_" && !isInsideWord(chars, index)) { out += "\\" }
            out.append(c)
            index += 1
        }
        return out
    }
}

extension RichMarkdownWriter {
    /// Hashes only start a heading when a space follows, so `#12` stays the
    /// link to an item that it is.
    private static func startsHeading(_ chars: [Character]) -> Bool {
        let rest = chars.drop(while: { $0 == "#" })
        return rest.isEmpty || rest.first == " "
    }

    /// An ampersand before a space or a digit is only itself. At the end of a
    /// run the next one may complete an entity, so it is escaped there.
    private static func mayStartEntity(_ chars: [Character], _ index: Int) -> Bool {
        guard index + 1 < chars.count else { return true }
        return !(chars[index + 1].isWhitespace || chars[index + 1].isNumber)
    }

    /// An underscore between letters or digits is never emphasis.
    private static func isInsideWord(_ chars: [Character], _ index: Int) -> Bool {
        func isWord(_ at: Int) -> Bool { chars.indices.contains(at) && (chars[at].isLetter || chars[at].isNumber) }
        return isWord(index - 1) && isWord(index + 1)
    }
}

// MARK: - Reader

enum RichMarkdownReader {

    /// Marks each line break in a paragraph as one to keep, the way hosts
    /// read a comment.
    static func keepingLineBreaks(_ lines: [String]) -> [String] {
        var fenced = false
        return lines.map { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("```") || text.hasPrefix("~~~") {
                fenced.toggle()
                return line
            }
            return fenced || text.isEmpty || text.contains("|") ? line : line + "  "
        }
    }

    private static let imageLine = try? NSRegularExpression(pattern: #"^!\[((?:[^\]\\]|\\.)*)\]\(<?((?:[^()\s\\]|\\.)+)>?(?: +"[^"]*")?\)$"#)

    /// A paragraph that is one image and nothing else.
    private static func image(_ text: String) -> Block? {
        let line = text.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("!["), let imageLine else { return nil }
        let string = line as NSString
        guard let match = imageLine.firstMatch(in: line, range: NSRange(location: 0, length: string.length)) else { return nil }
        func plain(_ group: Int) -> String {
            string.substring(with: match.range(at: group)).replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
        }
        guard let source = RichImageResolver.resolve(plain(2), webRoot: nil), case .remote = source else { return nil }
        let alt = plain(1)
        return .image(RichBodyImage(source: source, alt: alt.isEmpty ? nil : alt))
    }

    typealias Block = RichBody.Block
    typealias Run = RichBody.Run
    typealias Style = RichBody.Style

    static let maxDepth = 24

    static func expandTabs(_ line: String) -> String {
        guard line.contains("\t") else { return line }
        var out = ""
        var column = 0
        for c in line {
            if c == "\t" {
                let spaces = 4 - column % 4
                out += String(repeating: " ", count: spaces)
                column += spaces
            } else {
                out.append(c)
                column += 1
            }
        }
        return out
    }

    // MARK: Line helpers

    private static func indent(_ line: Substring) -> Int { line.prefix(while: { $0 == " " }).count }
    private static func isBlank(_ line: Substring) -> Bool { line.allSatisfy { $0 == " " } }

    private static func stripIndent(_ line: Substring, _ count: Int) -> Substring {
        var n = 0
        var index = line.startIndex
        while n < count, index < line.endIndex, line[index] == " " {
            index = line.index(after: index)
            n += 1
        }
        return line[index...]
    }

    private static func fence(_ line: Substring) -> (char: Character, count: Int, rest: Substring)? {
        guard indent(line) <= 3 else { return nil }
        let body = line.drop(while: { $0 == " " })
        guard let first = body.first, first == "`" || first == "~" else { return nil }
        let count = body.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let rest = body.dropFirst(count)
        if first == "`", rest.contains("`") { return nil }
        return (first, count, rest)
    }

    private static func heading(_ line: Substring) -> (level: Int, text: Substring)? {
        guard indent(line) <= 3 else { return nil }
        let body = line.drop(while: { $0 == " " })
        let hashes = body.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = body.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.drop(while: { $0 == " " })
        // An optional closing run of hashes.
        var trimmed = text
        while trimmed.last == " " { trimmed = trimmed.dropLast() }
        let closing = trimmed.reversed().prefix(while: { $0 == "#" }).count
        if closing > 0 {
            let before = trimmed.dropLast(closing)
            if before.isEmpty || before.last == " " {
                text = before
                while text.last == " " { text = text.dropLast() }
                return (hashes, text)
            }
        }
        return (hashes, trimmed)
    }

    private static func isRule(_ line: Substring) -> Bool {
        guard indent(line) <= 3 else { return false }
        let body = line.filter { $0 != " " }
        guard let first = body.first, first == "-" || first == "*" || first == "_", body.count >= 3 else { return false }
        return body.allSatisfy { $0 == first }
    }

    private static func isQuote(_ line: Substring) -> Bool {
        indent(line) <= 3 && line.drop(while: { $0 == " " }).first == ">"
    }

    private struct ListMarker {
        let indent: Int
        let width: Int
        let ordered: Bool
        let number: Int
        let kind: Character
        let contentIndent: Int
        let rest: Substring
    }

    private static func listMarker(_ line: Substring) -> ListMarker? {
        let lead = indent(line)
        guard lead <= 3 else { return nil }
        let body = line.dropFirst(lead)
        guard let first = body.first else { return nil }
        var markerWidth = 0
        var ordered = false
        var number = 1
        var kind: Character = first
        if first == "-" || first == "+" || first == "*" {
            markerWidth = 1
        } else if first.isASCII, first.isNumber {
            let digits = body.prefix(while: { $0.isASCII && $0.isNumber })
            guard digits.count <= 9, digits.count < body.count else { return nil }
            let delimiter = body[body.index(body.startIndex, offsetBy: digits.count)]
            guard delimiter == "." || delimiter == ")" else { return nil }
            markerWidth = digits.count + 1
            ordered = true
            number = Int(digits) ?? 1
            kind = delimiter
        } else {
            return nil
        }
        let afterMarker = body.dropFirst(markerWidth)
        if !afterMarker.isEmpty, afterMarker.first != " " { return nil }
        let spaces = afterMarker.prefix(while: { $0 == " " }).count
        let rest = afterMarker.dropFirst(spaces)
        if rest.isEmpty {
            return ListMarker(indent: lead, width: markerWidth, ordered: ordered, number: number, kind: kind,
                              contentIndent: lead + markerWidth + 1, rest: rest)
        }
        let gap = spaces > 4 ? 1 : spaces
        let restStart = spaces > 4 ? afterMarker.dropFirst(1) : rest
        return ListMarker(indent: lead, width: markerWidth, ordered: ordered, number: number, kind: kind,
                          contentIndent: lead + markerWidth + gap, rest: restStart)
    }

    private static let delimiterRow = try? NSRegularExpression(pattern: #"^ {0,3}\|? *:?-+:? *(\| *:?-+:? *)*\|? *$"#)

    private static func isDelimiterRow(_ line: Substring) -> Bool {
        guard line.contains("-"), let delimiterRow else { return false }
        let text = String(line)
        return delimiterRow.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func splitCells(_ line: Substring) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        var inCode = false
        for c in line {
            if escaped {
                // Keep the escape for everything but a pipe, which the cell text no longer needs.
                if c == "|" { current.append("|") } else { current.append("\\"); current.append(c) }
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == "`" {
                inCode.toggle()
                current.append(c)
            } else if c == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(c)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current)
        var trimmed = cells.map { $0.trimmingCharacters(in: .whitespaces) }
        if line.drop(while: { $0 == " " }).first == "|", !trimmed.isEmpty { trimmed.removeFirst() }
        if line.last == "|", !(line.dropLast().last == "\\"), !trimmed.isEmpty { trimmed.removeLast() }
        return trimmed
    }

    private static func startsBlock(_ lines: ArraySlice<String>, at index: Int) -> Bool {
        let line = lines[index][...]
        if fence(line) != nil || heading(line) != nil || isRule(line) || isQuote(line) { return true }
        if let marker = listMarker(line), !marker.rest.isEmpty { return true }
        if line.contains("|"), index + 1 < lines.endIndex, isDelimiterRow(lines[index + 1][...]) { return true }
        return false
    }

    // MARK: Blocks

    static func blocks(_ lines: ArraySlice<String>, depth: Int) -> [Block] {
        var out: [Block] = []
        var index = lines.startIndex
        while index < lines.endIndex {
            let line = lines[index][...]
            if isBlank(line) {
                index += 1
                continue
            }
            if depth >= maxDepth {
                // Too deeply nested to trust: the rest is plain text.
                let text = lines[index...].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                out.append(paragraph(text))
                break
            }
            if let open = fence(line) {
                var code: [String] = []
                index += 1
                while index < lines.endIndex {
                    let candidate = lines[index][...]
                    if let close = fence(candidate), close.char == open.char, close.count >= open.count,
                       close.rest.allSatisfy({ $0 == " " }) {
                        index += 1
                        break
                    }
                    code.append(String(stripIndent(candidate, indent(line))))
                    index += 1
                }
                out.append(.codeBlock(code.joined(separator: "\n")))
                continue
            }
            if let heading = heading(line) {
                let runs = RichBody.finalizeRuns(inlineRuns(String(heading.text)))
                out.append(.heading(level: heading.level, runs))
                index += 1
                continue
            }
            if isRule(line) {
                out.append(.rule)
                index += 1
                continue
            }
            if isQuote(line) {
                var inner: [String] = []
                while index < lines.endIndex, isQuote(lines[index][...]) {
                    var body = lines[index][...].drop(while: { $0 == " " }).dropFirst()
                    if body.first == " " { body = body.dropFirst() }
                    inner.append(String(body))
                    index += 1
                }
                out.append(.quote(blocks(inner[...], depth: depth + 1)))
                continue
            }
            if let marker = listMarker(line), !(isRule(line)) {
                let (list, next) = readList(lines, from: index, first: marker, depth: depth)
                out.append(.list(list))
                index = next
                continue
            }
            if line.contains("|"), index + 1 < lines.endIndex, isDelimiterRow(lines[index + 1][...]) {
                let headerCells = splitCells(line)
                let delimiterCells = splitCells(lines[index + 1][...])
                if headerCells.count == delimiterCells.count, !headerCells.isEmpty {
                    var rows: [[String]] = []
                    var next = index + 2
                    while next < lines.endIndex, !isBlank(lines[next][...]), lines[next].contains("|") || !startsBlock(lines, at: next) {
                        var cells = splitCells(lines[next][...])
                        while cells.count < headerCells.count { cells.append("") }
                        rows.append(Array(cells.prefix(headerCells.count)))
                        next += 1
                        if rows.count >= 500 { break }
                    }
                    out.append(.table(table(header: headerCells, delimiter: delimiterCells, rows: rows)))
                    index = next
                    continue
                }
            }
            // A paragraph runs until a blank line or the start of another block.
            var text: [String] = []
            var next = index
            while next < lines.endIndex, !isBlank(lines[next][...]) {
                if next > index, startsBlock(lines, at: next) { break }
                text.append(lines[next])
                next += 1
            }
            out.append(paragraph(joinParagraph(text)))
            index = next
        }
        return out
    }

    /// Lines of a paragraph with its soft breaks as spaces and its hard
    /// breaks (a trailing backslash or two spaces) as line separators.
    private static func joinParagraph(_ lines: [String]) -> String {
        var out = ""
        for (index, raw) in lines.enumerated() {
            var line = Substring(raw)
            line = line.drop(while: { $0 == " " })
            var hard = false
            if index < lines.count - 1 {
                if line.hasSuffix("  ") { hard = true }
                var trimmed = line
                while trimmed.last == " " { trimmed = trimmed.dropLast() }
                if trimmed.last == "\\", (trimmed.reversed().prefix(while: { $0 == "\\" }).count % 2) == 1 {
                    hard = true
                    trimmed = trimmed.dropLast()
                }
                out += trimmed
                out += hard ? String(RichBody.hardBreakCharacter) : " "
            } else {
                var trimmed = line
                while trimmed.last == " " { trimmed = trimmed.dropLast() }
                out += trimmed
            }
        }
        return out
    }

    private static func paragraph(_ text: String) -> Block {
        if text.trimmingCharacters(in: .whitespaces) == "&nbsp;" { return .paragraph([]) }
        if let image = image(text) { return image }
        return .paragraph(RichBody.finalizeRuns(inlineRuns(text)))
    }

    private static func readList(_ lines: ArraySlice<String>, from start: Int, first: ListMarker, depth: Int)
        -> (RichBody.List, Int) {
        var items: [[Block]] = []
        var index = start
        var marker = first
        while true {
            var itemLines: [String] = [String(marker.rest)]
            var next = index + 1
            var pendingBlank = 0
            var ended = false
            while next < lines.endIndex {
                let line = lines[next][...]
                if isBlank(line) {
                    pendingBlank += 1
                    next += 1
                    continue
                }
                if indent(line) >= marker.contentIndent {
                    itemLines.append(contentsOf: Array(repeating: "", count: pendingBlank))
                    pendingBlank = 0
                    itemLines.append(String(stripIndent(line, marker.contentIndent)))
                    next += 1
                    continue
                }
                if pendingBlank == 0, !startsBlock(lines, at: next), listMarker(line) == nil {
                    // Lazy continuation of the item's paragraph.
                    itemLines.append(String(line.drop(while: { $0 == " " })))
                    next += 1
                    continue
                }
                ended = true
                break
            }
            _ = ended
            items.append(blocks(itemLines[...], depth: depth + 1))
            index = next
            guard index < lines.endIndex, let following = listMarker(lines[index][...]),
                  !isRule(lines[index][...]),
                  following.ordered == first.ordered, following.kind == first.kind else { break }
            marker = following
        }
        return (RichBody.List(ordered: first.ordered, start: min(max(first.number, 0), 1_000_000), items: items), index)
    }

    private static func table(header: [String], delimiter: [String], rows: [[String]]) -> RichBody.Table {
        let alignments = delimiter.map { cell -> RichBody.Alignment in
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":")
            if left && right { return .center }
            return right ? .trailing : .leading
        }
        func cell(_ text: String, _ index: Int, header: Bool) -> RichBody.Cell {
            RichBody.Cell(runs: RichBody.finalizeRuns(inlineRuns(text)), isHeader: header,
                             alignment: alignments[index], columnSpan: 1)
        }
        var out: [RichBody.Row] = [
            RichBody.Row(cells: header.enumerated().map { cell($1, $0, header: true) }, isHeader: true),
        ]
        for row in rows {
            out.append(RichBody.Row(cells: row.enumerated().map { cell($1, $0, header: false) }, isHeader: false))
        }
        return RichBody.Table(caption: [], rows: out, columnCount: header.count)
    }

    // MARK: Inline

    private enum Node {
        case text(String)
        case code(String)
        case link(runs: [Run], url: URL?)
        case delimiter(char: Character, count: Int, canOpen: Bool, canClose: Bool)
        case lineBreak
        case underline(Bool)
    }

    private struct Span {
        let from: Int
        let to: Int
        let style: Style
    }

    private static func isPunctuation(_ c: Character) -> Bool {
        c.isPunctuation || c.isSymbol
    }

    /// What one line of inline text may spend looking ahead: link brackets,
    /// code spans and link destinations share it, so hostile text cannot make
    /// the scan quadratic. Past it the rest of the line reads as plain text.
    final class ScanBudget {
        static let lookAhead = 100_000
        static let linkScan = 4_000
        static let maxDelimiters = 2_000

        var remaining = ScanBudget.lookAhead
        /// Backtick run lengths already known to have no closing run later on.
        var unclosed: Set<Int> = []

        func spend(_ count: Int = 1) -> Bool {
            remaining -= count
            return remaining >= 0
        }
    }

    /// Runs for inline Markdown text (soft breaks already spaces, hard
    /// breaks the line separator). Not yet whitespace-collapsed or linked:
    /// callers pass the result through `RichBody.finalizeRuns`.
    static func inlineRuns(_ text: String, depth: Int = 0, budget: ScanBudget = ScanBudget()) -> [Run] {
        let chars = Array(text)
        var nodes: [Node] = []
        var delimiterCharacters = 0
        var buffer = ""
        func flush() { if !buffer.isEmpty { nodes.append(.text(buffer)); buffer = "" } }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, chars[i + 1].isASCII, isPunctuation(chars[i + 1]) {
                buffer.append(chars[i + 1])
                i += 2
            } else if c == RichBody.hardBreakCharacter {
                flush()
                nodes.append(.lineBreak)
                i += 1
            } else if c == "h", let end = bareAddressEnd(chars, from: i) {
                // The marks inside a web address belong to the address.
                buffer += String(chars[i..<end])
                i = end
            } else if c == "`" {
                let run = chars[i...].prefix(while: { $0 == "`" }).count
                if let close = closingBackticks(chars, from: i + run, count: run, budget: budget) {
                    flush()
                    var body = String(chars[(i + run)..<close])
                    if body.count >= 2, body.hasPrefix(" "), body.hasSuffix(" "), !body.allSatisfy({ $0 == " " }) {
                        body = String(body.dropFirst().dropLast())
                    }
                    nodes.append(.code(body))
                    i = close + run
                } else {
                    buffer += String(repeating: "`", count: run)
                    i += run
                }
            } else if c == "<" {
                if hasPrefix(chars, at: i, "<!---->") {
                    i += 7
                } else if let tag = underlineTag(chars, at: i) {
                    flush()
                    nodes.append(.underline(tag.opens))
                    i += tag.length
                } else if let end = autolinkEnd(chars, from: i) {
                    flush()
                    let address = String(chars[(i + 1)..<end])
                    let url = RichLinkDetector.linkTarget(address, webRoot: nil)
                    nodes.append(.link(runs: [Run(address)], url: url))
                    i = end + 1
                } else {
                    buffer.append(c)
                    i += 1
                }
            } else if c == "[", depth < 8, budget.remaining > 0, let link = parseLink(chars, from: i, depth: depth, budget: budget) {
                flush()
                nodes.append(link.node)
                i = link.end
            } else if c == "*" || c == "_" || c == "~" {
                let run = chars[i...].prefix(while: { $0 == c }).count
                if c == "~", run != 2 {
                    buffer += String(repeating: c, count: run)
                    i += run
                    continue
                }
                let before = i > 0 ? chars[i - 1] : nil
                let after = i + run < chars.count ? chars[i + run] : nil
                let nextIsSpace = after.map { $0.isWhitespace } ?? true
                let prevIsSpace = before.map { $0.isWhitespace } ?? true
                var canOpen = !nextIsSpace
                var canClose = !prevIsSpace
                if c == "_" {
                    // An underscore inside a word is not emphasis.
                    canOpen = canOpen && (before.map { $0.isWhitespace || isPunctuation($0) } ?? true)
                    canClose = canClose && (after.map { $0.isWhitespace || isPunctuation($0) } ?? true)
                }
                guard canOpen || canClose else {
                    buffer += String(repeating: c, count: run)
                    i += run
                    continue
                }
                flush()
                delimiterCharacters += run
                nodes.append(.delimiter(char: c, count: run, canOpen: canOpen, canClose: canClose))
                i += run
            } else {
                buffer.append(c)
                i += 1
            }
        }
        flush()
        // A line crowded with delimiters is not emphasis; it reads as text.
        if delimiterCharacters > ScanBudget.maxDelimiters {
            nodes = nodes.map { node in
                if case .delimiter(let char, let count, _, _) = node { return .text(String(repeating: char, count: count)) }
                return node
            }
        }
        return assemble(nodes)
    }

    private static func underlineTag(_ chars: [Character], at index: Int) -> (opens: Bool, length: Int)? {
        for (tag, opens) in [("<ins>", true), ("</ins>", false), ("<u>", true), ("</u>", false)]
        where hasPrefix(chars, at: index, tag) { return (opens, tag.count) }
        return nil
    }

    private static func hasPrefix(_ chars: [Character], at index: Int, _ literal: String) -> Bool {
        let needle = Array(literal)
        guard index + needle.count <= chars.count else { return false }
        return Array(chars[index..<(index + needle.count)]) == needle
    }

    private static func closingBackticks(_ chars: [Character], from: Int, count: Int, budget: ScanBudget) -> Int? {
        if budget.unclosed.contains(count) { return nil }
        var i = from
        while i < chars.count {
            guard budget.spend() else { return nil }
            if chars[i] == "`" {
                let run = chars[i...].prefix(while: { $0 == "`" }).count
                if run == count { return i }
                i += run
            } else {
                i += 1
            }
        }
        // Nothing closes a run of this length anywhere after here.
        budget.unclosed.insert(count)
        return nil
    }

    /// Where a web address written without brackets stops, for one that
    /// starts here and not inside a word. Marks at its very end are left to
    /// close emphasis around it.
    private static func bareAddressEnd(_ chars: [Character], from: Int) -> Int? {
        guard hasPrefix(chars, at: from, "http://") || hasPrefix(chars, at: from, "https://") else { return nil }
        if from > 0, chars[from - 1].isLetter || chars[from - 1].isNumber { return nil }
        let stops: Set<Character> = ["<", ">", "*", "`", "[", "]", "(", ")", "\\"]
        var end = from
        while end < chars.count, !chars[end].isWhitespace, chars[end] != RichBody.hardBreakCharacter, !stops.contains(chars[end]) { end += 1 }
        while end > from, chars[end - 1] == "_" || chars[end - 1] == "~" { end -= 1 }
        return end
    }

    private static func autolinkEnd(_ chars: [Character], from: Int) -> Int? {
        guard from + 1 < chars.count else { return nil }
        var i = from + 1
        let scheme = chars[i...].prefix(while: { $0.isLetter }).count
        guard scheme > 0, i + scheme < chars.count, chars[i + scheme] == ":" else { return nil }
        let name = String(chars[i..<(i + scheme)]).lowercased()
        guard ["http", "https", "mailto"].contains(name) else { return nil }
        while i < chars.count {
            if chars[i] == ">" { return i }
            if chars[i].isWhitespace || chars[i] == "<" { return nil }
            i += 1
        }
        return nil
    }

    private static func parseLink(_ chars: [Character], from: Int, depth: Int, budget: ScanBudget) -> (node: Node, end: Int)? {
        var i = from + 1
        var nesting = 1
        while i < chars.count {
            guard budget.spend(), i - from <= ScanBudget.linkScan else { return nil }
            let c = chars[i]
            if c == "\\" { i += 2; continue }
            if c == "`" {
                let run = chars[i...].prefix(while: { $0 == "`" }).count
                if let close = closingBackticks(chars, from: i + run, count: run, budget: budget) { i = close + run } else { i += run }
                continue
            }
            if c == "[" { nesting += 1 }
            if c == "]" {
                nesting -= 1
                if nesting == 0 { break }
            }
            i += 1
        }
        guard i < chars.count, chars[i] == "]", i + 1 < chars.count, chars[i + 1] == "(" else { return nil }
        let textEnd = i
        var j = i + 2
        let destinationStart = j
        while j < chars.count, chars[j] == " " { j += 1 }
        var destination = ""
        if j < chars.count, chars[j] == "<" {
            j += 1
            while j < chars.count, chars[j] != ">", chars[j] != "<" {
                guard budget.spend(), j - destinationStart <= ScanBudget.linkScan else { return nil }
                destination.append(chars[j])
                j += 1
            }
            guard j < chars.count, chars[j] == ">" else { return nil }
            j += 1
        } else {
            var parens = 0
            while j < chars.count {
                guard budget.spend(), j - destinationStart <= ScanBudget.linkScan else { return nil }
                let c = chars[j]
                if c == "\\", j + 1 < chars.count, isPunctuation(chars[j + 1]) {
                    destination.append(chars[j + 1])
                    j += 2
                    continue
                }
                if c == " " { break }
                if c == "(" { parens += 1 }
                if c == ")" {
                    if parens == 0 { break }
                    parens -= 1
                }
                destination.append(c)
                j += 1
            }
        }
        while j < chars.count, chars[j] == " " { j += 1 }
        if j < chars.count, chars[j] == "\"" || chars[j] == "'" {
            let quote = chars[j]
            j += 1
            let titleStart = j
            while j < chars.count, chars[j] != quote {
                guard budget.spend(), j - titleStart <= ScanBudget.linkScan else { return nil }
                j += 1
            }
            guard j < chars.count else { return nil }
            j += 1
            while j < chars.count, chars[j] == " " { j += 1 }
        }
        guard j < chars.count, chars[j] == ")" else { return nil }
        let inner = inlineRuns(String(chars[(from + 1)..<textEnd]), depth: depth + 1, budget: budget)
        let url = RichLinkDetector.linkTarget(destination, webRoot: nil)
        return (.link(runs: inner, url: url), j + 1)
    }

    /// Pair up emphasis delimiters the way CommonMark does, then lay the
    /// nodes out as runs, each carrying the styles of the spans around it.
    private static func assemble(_ input: [Node]) -> [Run] {
        var nodes = input
        var spans: [Span] = []
        var closer = 0
        while closer < nodes.count {
            guard case .delimiter(let char, var closeCount, _, let canClose) = nodes[closer], canClose, closeCount > 0 else {
                closer += 1
                continue
            }
            var opener = closer - 1
            var found: Int?
            while opener >= 0 {
                if case .delimiter(let c, let n, let canOpen, _) = nodes[opener], c == char, canOpen, n > 0 {
                    found = opener
                    break
                }
                opener -= 1
            }
            guard let open = found, case .delimiter(_, var openCount, let openFlag, let openClose) = nodes[open] else {
                closer += 1
                continue
            }
            let use: Int
            let style: Style
            if char == "~" {
                use = 2
                style = .strikethrough
            } else if openCount >= 2, closeCount >= 2 {
                use = 2
                style = .bold
            } else {
                use = 1
                style = .italic
            }
            spans.append(Span(from: open, to: closer, style: style))
            openCount -= use
            closeCount -= use
            nodes[open] = .delimiter(char: char, count: openCount, canOpen: openFlag, canClose: openClose)
            nodes[closer] = .delimiter(char: char, count: closeCount, canOpen: false, canClose: closeCount > 0)
            if open + 1 < closer {
                for k in (open + 1)..<closer {
                    if case .delimiter(let c, let n, _, _) = nodes[k] {
                        nodes[k] = .delimiter(char: c, count: n, canOpen: false, canClose: false)
                    }
                }
            }
            if closeCount == 0 { closer += 1 }
        }

        func style(at index: Int) -> Style {
            var result: Style = []
            for span in spans where span.from < index && index < span.to { result.formUnion(span.style) }
            return result
        }
        var runs: [Run] = []
        var underlined = false
        for (index, node) in nodes.enumerated() {
            let around = underlined ? style(at: index).union(.underline) : style(at: index)
            switch node {
            case .text(let text):
                runs.append(Run(text, style: around))
            case .code(let text):
                runs.append(Run(text, style: around.union(.code)))
            case .delimiter(let char, let count, _, _):
                if count > 0 { runs.append(Run(String(repeating: char, count: count), style: around)) }
            case .lineBreak:
                runs.append(Run(String(RichBody.hardBreakCharacter), style: around))
            case .underline(let opens):
                underlined = opens
            case .link(let inner, let url):
                for run in inner {
                    runs.append(Run(run.text, style: run.style.union(around), link: url ?? run.link))
                }
            }
        }
        return runs
    }
}

extension RichBody {
    static var hardBreakCharacter: Character { hardBreak }
}

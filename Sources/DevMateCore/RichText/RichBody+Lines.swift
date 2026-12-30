import Foundation

/// A body as a flat list of lines, the shape a text editor holds: each line
/// is one paragraph of text with the quote depth and list nesting it sits in.
/// `RichBody` converts to and from it; the attributed-string codec
/// converts it to and from an editor's text.
public struct RichBodyLine: Equatable, Sendable {

    public enum Kind: Equatable, Sendable {
        case paragraph
        case heading(Int)
        case code
        case rule
        /// A block rich text cannot edit (a table), carried through untouched
        /// in `payload` and shown as one non-editable line.
        case opaque
    }

    public struct ListLevel: Equatable, Sendable {
        public var ordered: Bool
        public var start: Int

        public init(ordered: Bool, start: Int = 1) {
            self.ordered = ordered
            self.start = start
        }
    }

    public var kind: Kind
    public var quoteDepth: Int
    public var list: [ListLevel]
    public var runs: [RichBody.Run]
    public var payload: RichBody.Block?

    public init(kind: Kind = .paragraph, quoteDepth: Int = 0, list: [ListLevel] = [], runs: [RichBody.Run] = [],
                payload: RichBody.Block? = nil) {
        self.kind = kind
        self.quoteDepth = quoteDepth
        self.list = list
        self.runs = runs
        self.payload = payload
    }

    /// What an opaque line says in the editor.
    public var summary: String {
        guard case .table(let table)? = payload else { return "Block that can’t be edited here" }
        let rows = table.rows.count
        let columns = table.columnCount
        return "Table, \(rows) row\(rows == 1 ? "" : "s") by \(columns) column\(columns == 1 ? "" : "s"). Not editable here; kept as it is."
    }

    public var text: String { runs.map(\.text).joined() }
}

extension RichBody {

    /// The body as lines, or nil when it holds something lines cannot:
    /// `editingBlockers(for: .richText)` says what.
    public var lines: [RichBodyLine]? {
        guard editingBlockers(for: .richText).isEmpty else { return nil }
        var out: [RichBodyLine] = []
        Self.appendLines(blocks, quote: 0, list: [], to: &out)
        return out
    }

    private static func appendLines(_ blocks: [Block], quote: Int, list: [RichBodyLine.ListLevel], to out: inout [RichBodyLine]) {
        for block in blocks {
            switch block {
            case .paragraph(let runs):
                out.append(RichBodyLine(kind: .paragraph, quoteDepth: quote, list: list, runs: runs))
            case .heading(let level, let runs):
                out.append(RichBodyLine(kind: .heading(level), quoteDepth: quote, list: list, runs: runs))
            case .codeBlock(let code):
                for line in code.components(separatedBy: "\n") {
                    out.append(RichBodyLine(kind: .code, quoteDepth: quote, list: list,
                                           runs: line.isEmpty ? [] : [Run(line, style: .code)]))
                }
            case .rule:
                out.append(RichBodyLine(kind: .rule, quoteDepth: quote, list: list))
            case .quote(let inner):
                appendLines(inner, quote: quote + 1, list: list, to: &out)
            case .list(let value):
                let level = RichBodyLine.ListLevel(ordered: value.ordered, start: value.start)
                for item in value.items {
                    var rest = item[...]
                    if let first = rest.first, case .paragraph(let runs) = first {
                        out.append(RichBodyLine(kind: .paragraph, quoteDepth: quote, list: list + [level], runs: runs))
                        rest = rest.dropFirst()
                    } else {
                        out.append(RichBodyLine(kind: .paragraph, quoteDepth: quote, list: list + [level]))
                    }
                    appendLines(Array(rest), quote: quote, list: list + [level], to: &out)
                }
            case .table:
                out.append(RichBodyLine(kind: .opaque, quoteDepth: quote, list: list, payload: block))
            case .image:
                break
            }
        }
    }

    /// A body from lines, as an editor's text reads back. Consecutive code
    /// lines are one code block, consecutive quoted lines one quote, and
    /// list lines nest by their level; whitespace in text is collapsed and
    /// bare addresses are linked, the way parsed HTML is.
    public init(lines: [RichBodyLine]) {
        self.init(blocks: Self.blocks(from: lines[...], quote: 0))
    }

    private static func blocks(from lines: ArraySlice<RichBodyLine>, quote: Int) -> [Block] {
        var out: [Block] = []
        var index = lines.startIndex
        while index < lines.endIndex {
            let line = lines[index]
            if line.quoteDepth > quote {
                var end = index
                while end < lines.endIndex, lines[end].quoteDepth > quote { end += 1 }
                out.append(.quote(blocks(from: lines[index..<end], quote: quote + 1)))
                index = end
            } else if !line.list.isEmpty {
                var end = index
                while end < lines.endIndex, lines[end].quoteDepth == quote, !lines[end].list.isEmpty { end += 1 }
                var cursor = index
                let group = lines[index..<end]
                while cursor < end {
                    let (list, next) = readList(group, from: cursor, level: 0)
                    out.append(.list(list))
                    cursor = next
                }
                index = end
            } else {
                switch line.kind {
                case .paragraph:
                    out.append(.paragraph(tidy(line.runs)))
                    index += 1
                case .heading(let level):
                    out.append(.heading(level: min(max(level, 1), 6), tidy(line.runs)))
                    index += 1
                case .code:
                    var code: [String] = []
                    while index < lines.endIndex, lines[index].quoteDepth == quote, lines[index].list.isEmpty,
                          lines[index].kind == .code {
                        code.append(lines[index].text)
                        index += 1
                    }
                    out.append(.codeBlock(code.joined(separator: "\n")))
                case .rule:
                    out.append(.rule)
                    index += 1
                case .opaque:
                    if let payload = line.payload { out.append(payload) }
                    index += 1
                }
            }
        }
        return out
    }

    /// A line's runs as a paragraph's: line breaks marked for the whitespace
    /// pass, which collapses spaces, links bare addresses and merges runs.
    private static func tidy(_ runs: [Run]) -> [Run] {
        finalizeRuns(runs.map { Run($0.text.replacingOccurrences(of: "\n", with: String(hardBreak)), style: $0.style, link: $0.link) })
    }

    /// One list at nesting `level`, starting at `from`: its items, with the
    /// deeper lines after each item as that item's nested lists.
    private static func readList(_ lines: ArraySlice<RichBodyLine>, from: Int, level: Int) -> (List, Int) {
        let first = lines[from].list[level]
        var items: [[Block]] = []
        var index = from
        while index < lines.endIndex {
            let line = lines[index]
            guard line.list.count > level, line.list[level] == first else { break }
            if line.list.count == level + 1 {
                items.append([.paragraph(tidy(line.runs))])
                index += 1
            } else {
                // Deeper lines before any item at this level belong to an empty item.
                if items.isEmpty { items.append([.paragraph([])]) }
                var cursor = index
                while cursor < lines.endIndex, lines[cursor].list.count > level + 1, lines[cursor].list[level] == first {
                    let (nested, next) = readList(lines, from: cursor, level: level + 1)
                    items[items.count - 1].append(.list(nested))
                    cursor = next
                }
                index = cursor
                continue
            }
            // Nested lists after this item.
            var cursor = index
            while cursor < lines.endIndex, lines[cursor].list.count > level + 1, lines[cursor].list[level] == first {
                let (nested, next) = readList(lines, from: cursor, level: level + 1)
                items[items.count - 1].append(.list(nested))
                cursor = next
            }
            index = cursor
        }
        return (List(ordered: first.ordered, start: min(max(first.start, 0), 1_000_000), items: items), index)
    }
}

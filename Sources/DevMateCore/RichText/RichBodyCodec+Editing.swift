import AppKit
import Foundation

/// The editing commands behind the rich text editor's Format menu, written
/// against plain attributed text so they can be tested without a window.
extension RichBodyCodec {

    public static let maxListDepth = 5

    // MARK: Inline

    /// Add `style` to the selection, or remove it when every character in it
    /// already has it. Returns whether the selection now has the style.
    @discardableResult
    public static func toggleInline(_ style: RichBody.Style, in storage: NSMutableAttributedString,
                                    range: NSRange, baseSize: CGFloat) -> Bool {
        guard range.length > 0 else { return false }
        var allHave = true
        var pieces: [(NSRange, RichBody.Style, RichBodyLine.Kind, URL?)] = []
        storage.enumerateAttributes(in: range, options: []) { attributes, piece, _ in
            guard attributes[markerKey] == nil else { return }
            let kind = parseKind((attributes[blockKey] as? String) ?? "p")
            if kind == .code || kind == .rule || kind == .opaque { return }
            let current = Self.style(of: attributes, in: kind)
            if !current.contains(style) { allHave = false }
            pieces.append((piece, current, kind, link(of: attributes)))
        }
        for (piece, current, kind, url) in pieces {
            var updated = current
            if allHave { updated.remove(style) } else { updated.insert(style) }
            let attributes = inlineAttributes(RichBody.Run("", style: updated, link: url), kind: kind,
                                              quoted: (storage.attribute(quoteKey, at: piece.location, effectiveRange: nil) as? Int ?? 0) > 0,
                                              baseSize: baseSize)
            storage.addAttributes(attributes, range: piece)
            for key in [NSAttributedString.Key.underlineStyle, .strikethroughStyle, .backgroundColor] where attributes[key] == nil {
                storage.removeAttribute(key, range: piece)
            }
        }
        return !allHave
    }

    /// Set the link on the selection, or remove it when `url` is nil. Only
    /// http, https and mailto targets are accepted; returns false otherwise.
    @discardableResult
    public static func setLink(_ url: URL?, in storage: NSMutableAttributedString, range: NSRange) -> Bool {
        guard range.length > 0 else { return false }
        guard let url else {
            storage.removeAttribute(.link, range: range)
            return true
        }
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return false }
        storage.addAttribute(.link, value: url, range: range)
        return true
    }

    /// The link target at `index`, if any.
    public static func link(in storage: NSAttributedString, at index: Int) -> URL? {
        guard index >= 0, index < storage.length else { return nil }
        return link(of: storage.attributes(at: index, effectiveRange: nil))
    }

    // MARK: Paragraphs

    /// Rewrite the lines the selection touches. Returns the range the new
    /// text occupies, to select again. Markers are renumbered afterwards.
    @discardableResult
    public static func rewriteLines(in storage: NSMutableAttributedString, selection: NSRange, baseSize: CGFloat,
                                    _ transform: (inout [RichBodyLine]) -> Void) -> NSRange {
        let string = storage.string as NSString
        let paragraphs = string.paragraphRange(for: NSRange(location: min(selection.location, string.length),
                                                            length: min(selection.length, string.length - min(selection.location, string.length))))
        var content = paragraphs
        let hadTerminator = content.length > 0 && string.character(at: NSMaxRange(content) - 1) == 0x0A
        if hadTerminator { content.length -= 1 }
        var lines = lines(from: storage.attributedSubstring(from: content))
        transform(&lines)
        let replacement = NSMutableAttributedString(attributedString: attributedString(for: lines, baseSize: baseSize))
        // The paragraph's terminator is rewritten with the last new line, so
        // it carries that line's structure and not the old one's.
        if hadTerminator, let last = lines.last {
            var attributes = inlineAttributes(RichBody.Run(""), kind: last.kind == .opaque ? .paragraph : last.kind,
                                              quoted: last.quoteDepth > 0, baseSize: baseSize)
            attributes.merge(structureAttributes(for: last, baseSize: baseSize)) { _, new in new }
            replacement.append(NSAttributedString(string: "\n", attributes: attributes))
        }
        storage.replaceCharacters(in: hadTerminator ? paragraphs : content, with: replacement)
        refreshMarkers(in: storage, baseSize: baseSize)
        let selectable = hadTerminator ? max(replacement.length - (lines.isEmpty ? 0 : 1), 0) : replacement.length
        return NSRange(location: content.location, length: min(selectable, max(storage.length - content.location, 0)))
    }

    /// Make the selected lines a heading of `level`, a code block, or plain
    /// paragraphs (`level` nil, `code` false).
    public static func setBlock(heading level: Int?, code: Bool = false, in storage: NSMutableAttributedString,
                                selection: NSRange, baseSize: CGFloat) -> NSRange {
        rewriteLines(in: storage, selection: selection, baseSize: baseSize) { lines in
            var out: [RichBodyLine] = []
            for var line in lines {
                if line.kind == .rule || line.kind == .opaque { out.append(line); continue }
                line.list = []
                if code {
                    if line.kind == .code { out.append(line); continue }
                    for piece in line.text.components(separatedBy: "\n") {
                        var copy = line
                        copy.kind = .code
                        copy.runs = piece.isEmpty ? [] : [RichBody.Run(piece, style: .code)]
                        out.append(copy)
                    }
                } else if let level {
                    line.kind = .heading(level)
                    line.runs = line.runs.map {
                        var run = $0
                        run.text = run.text.replacingOccurrences(of: "\n", with: " ")
                        run.style.remove(.bold)
                        return run
                    }
                    out.append(line)
                } else {
                    if line.kind == .code { line.runs = line.runs.map { var run = $0; run.style.remove(.code); return run } }
                    line.kind = .paragraph
                    out.append(line)
                }
            }
            lines = out
        }
    }

    /// Turn the selected lines into a list of that kind, or take them out of
    /// the list when they are all in one already.
    public static func toggleList(ordered: Bool, in storage: NSMutableAttributedString,
                                  selection: NSRange, baseSize: CGFloat) -> NSRange {
        rewriteLines(in: storage, selection: selection, baseSize: baseSize) { lines in
            let allInList = !lines.isEmpty && lines.allSatisfy { $0.list.last?.ordered == ordered }
            for index in lines.indices where lines[index].kind != .opaque && lines[index].kind != .rule {
                if allInList {
                    lines[index].list.removeLast()
                } else {
                    if lines[index].kind != .paragraph {
                        lines[index].kind = .paragraph
                        lines[index].runs = lines[index].runs.map { var run = $0; run.style.remove(.code); return run }
                    }
                    if lines[index].list.isEmpty {
                        lines[index].list = [RichBodyLine.ListLevel(ordered: ordered)]
                    } else {
                        lines[index].list[lines[index].list.count - 1] = RichBodyLine.ListLevel(ordered: ordered)
                    }
                }
            }
        }
    }

    /// Indent (`delta` 1) or outdent (`delta` -1) the selected list items.
    public static func changeListLevel(by delta: Int, in storage: NSMutableAttributedString,
                                       selection: NSRange, baseSize: CGFloat) -> NSRange {
        rewriteLines(in: storage, selection: selection, baseSize: baseSize) { lines in
            for index in lines.indices where !lines[index].list.isEmpty && lines[index].kind != .opaque {
                if delta > 0, lines[index].list.count < maxListDepth {
                    lines[index].list.append(lines[index].list[lines[index].list.count - 1])
                } else if delta < 0 {
                    lines[index].list.removeLast()
                }
            }
        }
    }

    /// Quote the selected lines, or take them out of the quote when they
    /// are all quoted.
    public static func toggleQuote(in storage: NSMutableAttributedString, selection: NSRange,
                                   baseSize: CGFloat) -> NSRange {
        rewriteLines(in: storage, selection: selection, baseSize: baseSize) { lines in
            let allQuoted = !lines.isEmpty && lines.allSatisfy { $0.quoteDepth > 0 }
            for index in lines.indices where lines[index].kind != .opaque {
                lines[index].quoteDepth = allQuoted ? lines[index].quoteDepth - 1 : min(lines[index].quoteDepth + 1, 3)
            }
        }
    }

    /// Replace the selected lines' following position with a horizontal rule.
    public static func insertRule(in storage: NSMutableAttributedString, selection: NSRange,
                                  baseSize: CGFloat) -> NSRange {
        rewriteLines(in: storage, selection: selection, baseSize: baseSize) { lines in
            lines.append(RichBodyLine(kind: .rule))
            lines.append(RichBodyLine())
        }
    }

    /// Add an empty paragraph above or below the opaque line at `index`, the
    /// only way to type next to a block that cannot itself be edited.
    @discardableResult
    public static func insertParagraph(nextToBlockAt index: Int, above: Bool, in storage: NSMutableAttributedString,
                                       baseSize: CGFloat) -> NSRange {
        let info = paragraph(in: storage, at: index)
        return rewriteLines(in: storage, selection: NSRange(location: info.range.location, length: 0), baseSize: baseSize) { lines in
            let quote = lines.first?.quoteDepth ?? 0
            let blank = RichBodyLine(kind: .paragraph, quoteDepth: quote, list: [], runs: [])
            if above { lines.insert(blank, at: 0) } else { lines.append(blank) }
        }
    }

    // MARK: Paragraph facts for key handling

    /// What the paragraph at `index` is, for the editor's key handling.
    public struct ParagraphInfo: Equatable {
        public var range: NSRange
        public var kind: RichBodyLine.Kind
        public var quoteDepth: Int
        public var list: [RichBodyLine.ListLevel]
        /// Where the paragraph's text begins, after any list marker.
        public var textStart: Int
        public var textIsEmpty: Bool
    }

    public static func paragraph(in storage: NSAttributedString, at index: Int) -> ParagraphInfo {
        let string = storage.string as NSString
        let clamped = min(max(index, 0), string.length)
        var range = string.paragraphRange(for: NSRange(location: clamped, length: 0))
        if range.length > 0, string.character(at: NSMaxRange(range) - 1) == 0x0A { range.length -= 1 }
        var markerLength = 0
        while range.location + markerLength < NSMaxRange(range),
              storage.attribute(markerKey, at: range.location + markerLength, effectiveRange: nil) != nil {
            markerLength += 1
        }
        let line = lines(from: storage.attributedSubstring(from: range)).first ?? RichBodyLine()
        return ParagraphInfo(range: range, kind: line.kind, quoteDepth: line.quoteDepth, list: line.list,
                             textStart: range.location + markerLength,
                             textIsEmpty: range.length - markerLength == 0)
    }

    /// Typing attributes for a new empty line of the same structure as `info`.
    public static func typingAttributes(continuing info: ParagraphInfo, baseSize: CGFloat) -> [NSAttributedString.Key: Any] {
        var line = RichBodyLine(kind: info.kind, quoteDepth: info.quoteDepth, list: info.list)
        if case .heading = line.kind { line.kind = .paragraph }
        var attributes = inlineAttributes(RichBody.Run(""), kind: line.kind, quoted: line.quoteDepth > 0, baseSize: baseSize)
        attributes.merge(structureAttributes(for: line, baseSize: baseSize)) { _, new in new }
        return attributes
    }

    /// Typing attributes after toggling `style`, for a caret with no
    /// selection: the next characters typed get it, or lose it.
    public static func togglingTypingAttributes(_ attributes: [NSAttributedString.Key: Any],
                                                style toggled: RichBody.Style,
                                                baseSize: CGFloat) -> [NSAttributedString.Key: Any] {
        let kind = parseKind((attributes[blockKey] as? String) ?? "p")
        var style = Self.style(of: attributes, in: kind)
        if style.contains(toggled) { style.remove(toggled) } else { style.insert(toggled) }
        var result = attributes
        let inline = inlineAttributes(RichBody.Run("", style: style, link: nil), kind: kind,
                                      quoted: (attributes[quoteKey] as? Int ?? 0) > 0, baseSize: baseSize)
        for key in [NSAttributedString.Key.underlineStyle, .strikethroughStyle, .backgroundColor, .link] { result[key] = nil }
        result.merge(inline) { _, new in new }
        return result
    }

    /// Runs as text that takes the structure of the paragraph being typed in
    /// (`typing`), for pasting a phrase into a line.
    public static func inlineString(for runs: [RichBody.Run], continuing typing: [NSAttributedString.Key: Any],
                                    baseSize: CGFloat) -> NSAttributedString {
        let kind = parseKind((typing[blockKey] as? String) ?? "p")
        let quoted = (typing[quoteKey] as? Int ?? 0) > 0
        let result = NSMutableAttributedString()
        for run in runs {
            var attributes = inlineAttributes(run, kind: kind, quoted: quoted, baseSize: baseSize)
            for key in [blockKey, quoteKey, listKey, NSAttributedString.Key.paragraphStyle] { attributes[key] = typing[key] }
            result.append(NSAttributedString(string: run.text.replacingOccurrences(of: "\n", with: String(lineBreak)),
                                             attributes: attributes))
        }
        return result
    }
}

extension RichBody {

    /// The body with what rich text cannot hold turned into text it can:
    /// each table row becomes a paragraph of its cells, and images are
    /// dropped. For content pasted from other apps.
    public func flattenedForRichText() -> RichBody {
        func flatten(_ blocks: [Block]) -> [Block] {
            blocks.flatMap { block -> [Block] in
                switch block {
                case .table(let table):
                    return table.rows.map { row in
                        .paragraph(RichBody.finalizeRuns(row.cells.flatMap { cell in
                            cell.runs + [Run("  ")]
                        }))
                    }
                case .image:
                    return []
                case .quote(let inner):
                    return [.quote(flatten(inner))]
                case .list(let list):
                    return [.list(List(ordered: list.ordered, start: list.start, items: list.items.map(flatten)))]
                default:
                    return [block]
                }
            }
        }
        return RichBody(blocks: flatten(blocks))
    }
}

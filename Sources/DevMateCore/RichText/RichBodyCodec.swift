import AppKit
import Foundation

extension RichBodyLine.ListLevel {
    var encoded: String { ordered ? "o\(start)" : "u" }

    init?(encoded: Substring) {
        if encoded == "u" {
            self.init(ordered: false)
        } else if encoded.hasPrefix("o"), let start = Int(encoded.dropFirst()) {
            self.init(ordered: true, start: min(max(start, 0), 1_000_000))
        } else {
            return nil
        }
    }
}

/// Converts between a body's lines and the attributed text a rich text
/// editor holds, and back.
///
/// The structure lives in custom attributes on each paragraph (what kind of
/// line it is, its quote depth and its list nesting), and the inline
/// formatting lives in ordinary text attributes (font traits, underline,
/// strikethrough, link). Reading is deliberately tolerant: text without the
/// custom attributes, such as pasted rich text, reads as plain paragraphs
/// with whatever inline formatting it carries, and nothing else survives.
public enum RichBodyCodec {

    static let blockKey = NSAttributedString.Key("devmate.rich.block")
    static let quoteKey = NSAttributedString.Key("devmate.rich.quote")
    static let listKey = NSAttributedString.Key("devmate.rich.list")
    static let markerKey = NSAttributedString.Key("devmate.rich.marker")
    static let opaqueKey = NSAttributedString.Key("devmate.rich.opaque")

    static let lineBreak: Character = "\u{2028}"

    // MARK: Markers

    /// The marker for each line of a document, given each line's list
    /// nesting: nil outside lists, a bullet in unordered lists and a running
    /// number in ordered ones. A list restarts when a line's list at some
    /// level differs from the line before it.
    public static func markers(for paths: [[RichBodyLine.ListLevel]]) -> [String?] {
        var counters: [Int] = []
        var previous: [RichBodyLine.ListLevel] = []
        var out: [String?] = []
        let bullets = ["\u{2022}", "\u{25E6}", "\u{25AA}"]
        for path in paths {
            guard !path.isEmpty else {
                counters = []
                previous = []
                out.append(nil)
                continue
            }
            let depth = path.count
            let continues = previous.count >= depth && Array(previous[0..<depth]) == path
            counters = Array(counters.prefix(depth))
            while counters.count < depth { counters.append(path[counters.count].start) }
            if continues { counters[depth - 1] += 1 } else { counters[depth - 1] = path[depth - 1].start }
            let level = path[depth - 1]
            out.append(level.ordered ? "\(counters[depth - 1])." : bullets[min(depth - 1, bullets.count - 1)])
            previous = path
        }
        return out
    }

    // MARK: Fonts and paragraph looks

    static func font(for style: RichBody.Style, kind: RichBodyLine.Kind, baseSize: CGFloat) -> NSFont {
        var size = baseSize
        var bold = style.contains(.bold)
        if case .heading(let level) = kind {
            size = (baseSize * headingFactor(level)).rounded()
            bold = true
        }
        let mono = style.contains(.code) || kind == .code
        var font: NSFont = mono
            ? NSFont.monospacedSystemFont(ofSize: (size * 0.92).rounded(), weight: bold ? .bold : .regular)
            : NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        if style.contains(.italic) {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        return font
    }

    public static func headingFactor(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 1.45
        case 2: return 1.28
        case 3: return 1.12
        default: return 1.0
        }
    }

    static let quoteIndent: CGFloat = 16
    static let listIndent: CGFloat = 22

    static func paragraphStyle(for line: RichBodyLine, baseSize: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let quote = CGFloat(line.quoteDepth) * quoteIndent
        var firstLine = quote
        var rest = quote
        if !line.list.isEmpty {
            let marker = quote + CGFloat(line.list.count - 1) * listIndent + 4
            firstLine = marker
            rest = marker + listIndent
            style.tabStops = [NSTextTab(textAlignment: .left, location: rest)]
            style.defaultTabInterval = listIndent
            style.paragraphSpacing = 1
            style.paragraphSpacingBefore = 1
        } else {
            style.paragraphSpacing = (baseSize * 0.3).rounded()
            style.paragraphSpacingBefore = (baseSize * 0.3).rounded()
        }
        if case .heading = line.kind {
            style.paragraphSpacingBefore = (baseSize * 0.5).rounded()
        }
        if line.kind == .rule { style.alignment = .center }
        if line.kind == .opaque {
            style.paragraphSpacing = 6
            style.paragraphSpacingBefore = 6
        }
        style.firstLineHeadIndent = firstLine
        style.headIndent = rest
        return style
    }

    // MARK: Lines to attributed text

    /// Editor text for `lines`. `baseSize` is the body font size.
    public static func attributedString(for lines: [RichBodyLine], baseSize: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let markers = markers(for: lines.map(\.list))
        for (index, line) in lines.enumerated() {
            let paragraph = NSMutableAttributedString()
            if let marker = markers[index] {
                paragraph.append(NSAttributedString(string: marker + "\t", attributes: [
                    .font: NSFont.systemFont(ofSize: baseSize),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    markerKey: true,
                ]))
            }
            if line.kind == .opaque {
                paragraph.append(NSAttributedString(string: line.summary, attributes: [
                    .font: NSFont.systemFont(ofSize: max(baseSize - 1, 10)),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .backgroundColor: NSColor.labelColor.withAlphaComponent(0.07),
                    opaqueKey: RichOpaqueBox(line.payload),
                ]))
            } else if line.kind == .rule {
                paragraph.append(NSAttributedString(string: String(repeating: "\u{2500}", count: 24), attributes: [
                    .font: NSFont.systemFont(ofSize: baseSize),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ]))
            } else {
                for run in line.runs {
                    paragraph.append(NSAttributedString(
                        string: run.text.replacingOccurrences(of: "\n", with: String(lineBreak)),
                        attributes: inlineAttributes(run, kind: line.kind, quoted: line.quoteDepth > 0, baseSize: baseSize)))
                }
            }
            if index < lines.count - 1 {
                paragraph.append(NSAttributedString(string: "\n", attributes: inlineAttributes(
                    RichBody.Run(""), kind: line.kind, quoted: line.quoteDepth > 0, baseSize: baseSize)))
            }
            let range = NSRange(location: 0, length: paragraph.length)
            paragraph.addAttributes(structureAttributes(for: line, baseSize: baseSize), range: range)
            result.append(paragraph)
        }
        return result
    }

    /// The attributes a paragraph carries over its whole range: its look
    /// and the structure the reader takes back.
    static func structureAttributes(for line: RichBodyLine, baseSize: CGFloat) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            .paragraphStyle: paragraphStyle(for: line, baseSize: baseSize),
            blockKey: blockName(line.kind),
        ]
        if line.quoteDepth > 0 { attributes[quoteKey] = line.quoteDepth }
        if !line.list.isEmpty { attributes[listKey] = line.list.map(\.encoded).joined(separator: ",") }
        return attributes
    }

    static func blockName(_ kind: RichBodyLine.Kind) -> String {
        switch kind {
        case .paragraph: return "p"
        case .heading(let level): return "h\(level)"
        case .code: return "code"
        case .rule: return "rule"
        case .opaque: return "opaque"
        }
    }

    static func inlineAttributes(_ run: RichBody.Run, kind: RichBodyLine.Kind, quoted: Bool,
                                 baseSize: CGFloat) -> [NSAttributedString.Key: Any] {
        var style = run.style
        if kind == .code { style.insert(.code) }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(for: style, kind: kind, baseSize: baseSize),
            .foregroundColor: quoted ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]
        if style.contains(.code) {
            attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.1)
        }
        if style.contains(.underline) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link = run.link { attributes[.link] = link }
        return attributes
    }

    // MARK: Attributed text to lines

    /// Lines for editor text, one per paragraph.
    public static func lines(from text: NSAttributedString) -> [RichBodyLine] {
        let string = text.string as NSString
        var lines: [RichBodyLine] = []
        var location = 0
        repeat {
            var end = location
            while end < string.length, string.character(at: end) != 0x0A { end += 1 }
            let content = NSRange(location: location, length: end - location)
            // The terminator carries the paragraph's attributes when it has no text.
            let probe = content.length > 0 ? location : (end < string.length ? end : -1)
            lines.append(line(in: text, content: content, probe: probe))
            location = end + 1
        } while location <= string.length
        return lines
    }

    private static func line(in text: NSAttributedString, content: NSRange, probe: Int) -> RichBodyLine {
        var kind: RichBodyLine.Kind = .paragraph
        var quote = 0
        var list: [RichBodyLine.ListLevel] = []
        if probe >= 0 {
            let attributes = text.attributes(at: probe, effectiveRange: nil)
            if let name = attributes[blockKey] as? String { kind = parseKind(name) }
            quote = min(max((attributes[quoteKey] as? Int) ?? 0, 0), 8)
            if let encoded = attributes[listKey] as? String {
                list = encoded.split(separator: ",").prefix(8).compactMap { RichBodyLine.ListLevel(encoded: $0) }
            }
        }
        var runs: [RichBody.Run] = []
        var payload: RichBody.Block?
        if kind == .opaque, content.length > 0 {
            payload = (text.attribute(opaqueKey, at: content.location, effectiveRange: nil) as? RichOpaqueBox)?.block
        }
        if kind != .rule, kind != .opaque {
            text.enumerateAttributes(in: content, options: []) { attributes, range, _ in
                guard attributes[markerKey] == nil else { return }
                let piece = (text.string as NSString).substring(with: range)
                    .replacingOccurrences(of: String(lineBreak), with: "\n")
                guard !piece.isEmpty else { return }
                runs.append(RichBody.Run(piece, style: kind == .code ? .code : style(of: attributes, in: kind),
                                            link: kind == .code ? nil : link(of: attributes)))
            }
        }
        if kind == .code { runs = runs.isEmpty ? [] : [RichBody.Run(runs.map(\.text).joined(), style: .code)] }
        return RichBodyLine(kind: kind, quoteDepth: quote, list: list, runs: runs, payload: payload)
    }

    static func parseKind(_ name: String) -> RichBodyLine.Kind {
        switch name {
        case "code": return .code
        case "rule": return .rule
        case "opaque": return .opaque
        case _ where name.hasPrefix("h"):
            if let level = Int(name.dropFirst()), (1...6).contains(level) { return .heading(level) }
            return .paragraph
        default: return .paragraph
        }
    }

    static func style(of attributes: [NSAttributedString.Key: Any], in kind: RichBodyLine.Kind) -> RichBody.Style {
        var style: RichBody.Style = []
        if let font = attributes[.font] as? NSFont {
            let traits = NSFontManager.shared.traits(of: font)
            if traits.contains(.boldFontMask), !isHeading(kind) { style.insert(.bold) }
            if traits.contains(.italicFontMask) { style.insert(.italic) }
            if font.isFixedPitch { style.insert(.code) }
        }
        if let underline = attributes[.underlineStyle] as? Int, underline != 0, attributes[.link] == nil { style.insert(.underline) }
        if let strike = attributes[.strikethroughStyle] as? Int, strike != 0 { style.insert(.strikethrough) }
        return style
    }

    private static func isHeading(_ kind: RichBodyLine.Kind) -> Bool {
        if case .heading = kind { return true }
        return false
    }

    /// A link target worth keeping: http, https or mailto, never anything else.
    static func link(of attributes: [NSAttributedString.Key: Any]) -> URL? {
        let value = attributes[.link]
        let url = (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    // MARK: Whole bodies

    /// Editor text for a body, or nil when the body holds something the
    /// editor cannot (`editingBlockers(for: .richText)`).
    public static func attributedString(for body: RichBody, baseSize: CGFloat) -> NSAttributedString? {
        body.lines.map { attributedString(for: $0, baseSize: baseSize) }
    }

    /// The body the editor text holds. Rich text from other apps reads the
    /// same way: its inline formatting is kept and everything else is not.
    public static func body(from text: NSAttributedString) -> RichBody {
        let all = lines(from: text)
        // No text at all is an empty body, not one blank paragraph.
        if all == [RichBodyLine()] { return RichBody(blocks: []) }
        return RichBody(lines: all)
    }

    // MARK: Markers in a live document

    /// Make every list paragraph in `storage` start with the marker it
    /// should have: a number or bullet followed by a tab. Returns true when
    /// anything changed. Call it inside the text view's edit notification,
    /// with undo registration off, so keeping markers current is never an
    /// undo step of its own.
    @discardableResult
    public static func refreshMarkers(in storage: NSMutableAttributedString, baseSize: CGFloat) -> Bool {
        let string = storage.string as NSString
        var paragraphs: [(range: NSRange, path: [RichBodyLine.ListLevel])] = []
        var location = 0
        repeat {
            var end = location
            while end < string.length, string.character(at: end) != 0x0A { end += 1 }
            let range = NSRange(location: location, length: end - location)
            let probe = range.length > 0 ? location : (end < string.length ? end : -1)
            var path: [RichBodyLine.ListLevel] = []
            if probe >= 0, let encoded = storage.attributes(at: probe, effectiveRange: nil)[listKey] as? String {
                path = encoded.split(separator: ",").prefix(8).compactMap { RichBodyLine.ListLevel(encoded: $0) }
            }
            paragraphs.append((range, path))
            location = end + 1
        } while location <= string.length
        let expected = markers(for: paragraphs.map(\.path))
        var changed = false
        storage.beginEditing()
        for index in stride(from: paragraphs.count - 1, through: 0, by: -1) {
            let range = paragraphs[index].range
            var markerLength = 0
            while range.location + markerLength < NSMaxRange(range),
                  storage.attribute(markerKey, at: range.location + markerLength, effectiveRange: nil) != nil {
                markerLength += 1
            }
            let want = expected[index].map { $0 + "\t" }
            let have = markerLength > 0 ? string.substring(with: NSRange(location: range.location, length: markerLength)) : nil
            if want == have { continue }
            changed = true
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: baseSize),
                .foregroundColor: NSColor.secondaryLabelColor,
                markerKey: true,
            ]
            let probe = markerLength < range.length ? range.location + markerLength : range.location
            if probe < storage.length {
                let existing = storage.attributes(at: probe, effectiveRange: nil)
                for key in [blockKey, quoteKey, listKey, NSAttributedString.Key.paragraphStyle] { attributes[key] = existing[key] }
            }
            let replacement = want.map { NSAttributedString(string: $0, attributes: attributes) } ?? NSAttributedString()
            storage.replaceCharacters(in: NSRange(location: range.location, length: markerLength), with: replacement)
        }
        storage.endEditing()
        return changed
    }
}


/// Carries an untouched block through the editor's text as an attribute value.
final class RichOpaqueBox: NSObject {
    let block: RichBody.Block?
    init(_ block: RichBody.Block?) { self.block = block }
}

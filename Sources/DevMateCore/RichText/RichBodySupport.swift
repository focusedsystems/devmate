import Foundation

/// An image a body holds, by its web address or its own bytes.
public struct RichBodyImage: Equatable, Hashable, Sendable {
    public enum Source: Equatable, Hashable, Sendable {
        case inline(data: Data, mimeType: String)
        case remote(URL)
    }

    /// What to show: the full-size image when the HTML names one.
    public let source: Source
    /// The smaller image the HTML displays, when `source` is another one.
    public let fallback: Source?
    public let alt: String?

    public init(source: Source, fallback: Source? = nil, alt: String?) {
        self.source = source
        self.fallback = fallback
        self.alt = alt
    }

    public var remoteURL: URL? {
        if case .remote(let url) = source { return url }
        return nil
    }
}

/// A piece of plain text, with the address it names when it is one.
struct RichTextRun: Equatable, Sendable {
    var text: String
    var link: URL?

    init(_ text: String, link: URL? = nil) {
        self.text = text
        self.link = link
    }
}

enum RichImageResolver {
    /// An `<img src>` as something that could be shown, or nil: `cid:`,
    /// `file:`, `javascript:` and anything else that is not http(s) or an
    /// image's own bytes.
    static func resolve(_ rawSource: String, webRoot: URL?) -> RichBodyImage.Source? {
        let source = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return nil }
        if source.lowercased().hasPrefix("data:") { return inline(source) }
        if source.hasPrefix("//") { return remote(URL(string: "https:" + source)) }
        let encoded = source.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? source
        if let url = URL(string: source) ?? URL(string: encoded), let scheme = url.scheme?.lowercased() {
            return scheme == "http" || scheme == "https" ? remote(url) : nil
        }
        guard let webRoot else { return nil }
        return remote(URL(string: encoded, relativeTo: RichLinkDetector.folder(webRoot))?.absoluteURL)
    }

    private static func remote(_ url: URL?) -> RichBodyImage.Source? {
        guard let url, let host = url.host, !host.isEmpty else { return nil }
        return .remote(url)
    }

    private static func inline(_ source: String) -> RichBodyImage.Source? {
        guard let comma = source.firstIndex(of: ",") else { return nil }
        let header = source[..<comma].dropFirst(5).lowercased()
        guard header.hasPrefix("image/"), header.hasSuffix(";base64"),
              let data = Data(base64Encoded: String(source[source.index(after: comma)...]), options: .ignoreUnknownCharacters),
              !data.isEmpty else { return nil }
        return .inline(data: data, mimeType: String(header.prefix(while: { $0 != ";" })))
    }
}

enum RichLinkDetector {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let schemes: Set<String> = ["http", "https", "mailto"]

    /// Plain text split where it names a web or email address.
    static func runs(in text: String) -> [RichTextRun] {
        guard !text.isEmpty else { return [] }
        guard let detector else { return [RichTextRun(text)] }
        let string = text as NSString
        var runs: [RichTextRun] = []
        var cursor = 0
        for match in detector.matches(in: text, range: NSRange(location: 0, length: string.length)) {
            guard let url = match.url, schemes.contains(url.scheme?.lowercased() ?? "") else { continue }
            if match.range.location > cursor {
                runs.append(RichTextRun(string.substring(with: NSRange(location: cursor, length: match.range.location - cursor))))
            }
            runs.append(RichTextRun(string.substring(with: match.range), link: url))
            cursor = NSMaxRange(match.range)
        }
        if cursor < string.length { runs.append(RichTextRun(string.substring(from: cursor))) }
        return runs
    }

    /// A link's address when it is one worth opening: http(s) or mailto.
    static func linkTarget(_ href: String, webRoot: URL?) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            return schemes.contains(scheme) ? url : nil
        }
        if trimmed.hasPrefix("//") { return URL(string: "https:" + trimmed) }
        guard let webRoot else { return nil }
        return URL(string: trimmed, relativeTo: folder(webRoot))?.absoluteURL
    }

    /// The root as a folder, so a relative address sits under it.
    static func folder(_ root: URL) -> URL? {
        root.absoluteString.hasSuffix("/") ? root : URL(string: root.absoluteString + "/")
    }
}

enum RichHTMLText {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "rsquo": "’", "lsquo": "‘",
        "rdquo": "”", "ldquo": "“", "bull": "•", "copy": "©", "reg": "®", "trade": "™",
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var index = text.startIndex
        while index < text.endIndex {
            let c = text[index]
            if c == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") {
                let entity = text[text.index(after: index)..<semicolon]
                var replacement: String?
                if entity.hasPrefix("#") {
                    let digits = entity.dropFirst()
                    let scalar = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                    replacement = scalar.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    replacement = named[String(entity)]
                }
                if let replacement {
                    out += replacement
                    index = text.index(after: semicolon)
                    continue
                }
            }
            out.append(c)
            index = text.index(after: index)
        }
        return out
    }

    /// An attribute's value from a tag's text, matched as a whole word so
    /// `data-src` is not `src`.
    static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "(?:^|[\\s/])\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let string = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: string.length)) else { return nil }
        return (1...3).map(match.range(at:)).first { $0.location != NSNotFound }.map(string.substring(with:))
    }
}

// MARK: - Comments

extension RichBody {
    /// A comment's Markdown as a body. Its line breaks count.
    public static func comment(_ markdown: String) -> RichBody {
        parse(markdown: markdown, keepsLineBreaks: true)
            ?? RichBody(blocks: markdown.components(separatedBy: "\n").map { .paragraph($0.isEmpty ? [] : [Run($0)]) })
    }

    /// Why Markdown has to be edited as it is: rich text would lose these on
    /// the way back.
    public static func richTextBlockers(forComment markdown: String) -> [String] {
        var reasons = comment(markdown).editingBlockers(for: .richText)
        func note(_ pattern: String, _ reason: String) {
            guard !reasons.contains(reason),
                  markdown.range(of: pattern, options: .regularExpression) != nil else { return }
            reasons.append(reason)
        }
        note(#"(?m)^\s*(?:[-*+]|\d+[.)])\s+\[[ xX]\]\s"#, "a task list")
        note(#"!\[[^\]]*\]\("#, "an image")
        note(#"<(?!/?(?:ins|u)>|!---->|https?:|mailto:)[/!a-zA-Z]"#, "HTML")
        note(#"(?m)^\s*\[[^\]]+\]:\s"#, "a link reference")
        return reasons
    }

    /// Nothing but empty paragraphs.
    public var isBlank: Bool {
        blocks.allSatisfy { block in
            guard case .paragraph(let runs) = block else { return false }
            return runs.allSatisfy { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    /// The body with each run of plain text passed through `change`; code and
    /// links keep theirs.
    public func mapText(_ change: (String) -> String) -> RichBody {
        func runs(_ list: [Run]) -> [Run] {
            list.map { run in
                guard run.link == nil, !run.style.contains(.code) else { return run }
                var run = run
                run.text = change(run.text)
                return run
            }
        }
        func map(_ blocks: [Block]) -> [Block] {
            blocks.map { block in
                switch block {
                case .paragraph(let list): .paragraph(runs(list))
                case .heading(let level, let list): .heading(level: level, runs(list))
                case .list(let list): .list(List(ordered: list.ordered, start: list.start, items: list.items.map(map)))
                case .quote(let inner): .quote(map(inner))
                case .table(let table):
                    .table(Table(caption: runs(table.caption), rows: table.rows.map { row in
                        Row(cells: row.cells.map {
                            Cell(runs: runs($0.runs), isHeader: $0.isHeader, alignment: $0.alignment, columnSpan: $0.columnSpan)
                        }, isHeader: row.isHeader)
                    }, columnCount: table.columnCount))
                case .codeBlock, .rule, .image: block
                }
            }
        }
        return RichBody(blocks: map(blocks))
    }
}

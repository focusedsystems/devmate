import AppKit
import DevMateCore
import SwiftUI

/// The rich text editor's text view: formatted text kept in the shape the
/// body model reads back, with Format commands, list and quote key handling,
/// and paste and drop that go through the model rather than taking raw rich
/// text or HTML.
final class RichBodyTextView: NSTextView {

    var baseSize: CGFloat = 13

    /// The formatting shortcuts, which act only while this view has the
    /// keyboard, so they never take one from an app's menus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, isEditable, let key = event.charactersIgnoringModifiers?.lowercased(),
              let format = RichFormat.allCases.first(where: { $0.matches(key, code: event.keyCode, event.modifierFlags) }) else {
            return super.performKeyEquivalent(with: event)
        }
        perform(format)
        return true
    }

    func perform(_ format: RichFormat) {
        guard isEditable else { return }
        switch format {
        case .bold: toggleInline(.bold, name: "Bold")
        case .italic: toggleInline(.italic, name: "Italic")
        case .underline: toggleInline(.underline, name: "Underline")
        case .strikethrough: toggleInline(.strikethrough, name: "Strikethrough")
        case .code: toggleInline(.code, name: "Code")
        case .link: richLink(nil)
        case .bulletedList: richBulletList(nil)
        case .numberedList: richNumberedList(nil)
        case .quote: richQuote(nil)
        case .codeBlock: setBlock(heading: nil, code: true, name: "Code Block")
        case .indent: richIndent(nil)
        case .outdent: richOutdent(nil)
        }
    }

    func setHeading(_ level: Int?) { setBlock(heading: level, name: level.map { "Heading \($0)" } ?? "Paragraph") }

    // MARK: Editing through the codec

    /// Apply `change` to a copy of the text and put the result back as one
    /// undoable edit named `name`.
    private func edit(_ name: String, selection: NSRange? = nil,
                      _ change: (NSMutableAttributedString, NSRange) -> NSRange?) {
        guard let storage = textStorage else { return }
        let work = NSMutableAttributedString(attributedString: storage)
        let current = selection ?? selectedRange()
        guard let newSelection = change(work, current) else { return }
        let full = NSRange(location: 0, length: storage.length)
        guard shouldChangeText(in: full, replacementString: work.string) else { return }
        storage.setAttributedString(work)
        setSelectedRange(NSRange(location: min(newSelection.location, storage.length),
                                 length: min(newSelection.length, max(storage.length - newSelection.location, 0))))
        didChangeText()
        undoManager?.setActionName(name)
    }

    private func toggleInline(_ style: RichBody.Style, name: String) {
        let range = selectedRange()
        if range.length == 0 {
            typingAttributes = RichBodyCodec.togglingTypingAttributes(typingAttributes, style: style, baseSize: baseSize)
            return
        }
        edit(name) { work, selection in
            RichBodyCodec.toggleInline(style, in: work, range: selection, baseSize: self.baseSize)
            return selection
        }
    }


    private func setBlock(heading: Int?, code: Bool = false, name: String) {
        edit(name) { work, selection in
            RichBodyCodec.setBlock(heading: heading, code: code, in: work, selection: selection, baseSize: self.baseSize)
        }
    }

    private func richParagraph(_ sender: Any?) { setBlock(heading: nil, name: "Paragraph") }

    private func richBulletList(_ sender: Any?) {
        edit("Bulleted List") { work, selection in
            RichBodyCodec.toggleList(ordered: false, in: work, selection: selection, baseSize: self.baseSize)
        }
    }

    private func richNumberedList(_ sender: Any?) {
        edit("Numbered List") { work, selection in
            RichBodyCodec.toggleList(ordered: true, in: work, selection: selection, baseSize: self.baseSize)
        }
    }

    private func richQuote(_ sender: Any?) {
        edit("Quote") { work, selection in
            RichBodyCodec.toggleQuote(in: work, selection: selection, baseSize: self.baseSize)
        }
    }

    private func richIndent(_ sender: Any?) {
        edit("Indent") { work, selection in
            RichBodyCodec.changeListLevel(by: 1, in: work, selection: selection, baseSize: self.baseSize)
        }
    }

    private func richOutdent(_ sender: Any?) {
        edit("Outdent") { work, selection in
            RichBodyCodec.changeListLevel(by: -1, in: work, selection: selection, baseSize: self.baseSize)
        }
    }

    // MARK: Links

    private func richLink(_ sender: Any?) {
        guard let storage = textStorage else { return }
        var range = selectedRange()
        if range.length == 0, range.location < storage.length || range.location > 0 {
            var effective = NSRange(location: 0, length: 0)
            let index = min(range.location, max(storage.length - 1, 0))
            if storage.length > 0, storage.attribute(.link, at: index, effectiveRange: &effective) != nil {
                range = effective
                setSelectedRange(range)
            }
        }
        guard range.length > 0, let window else {
            NSSound.beep()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Link"
        alert.informativeText = "Enter a web or email address. Leave it empty to remove the link."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://example.org"
        field.stringValue = RichBodyCodec.link(in: storage, at: range.location)?.absoluteString ?? ""
        field.setAccessibilityLabel("Link address")
        alert.accessoryView = field
        alert.addButton(withTitle: "Set Link")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.applyLink(field.stringValue, to: range)
        }
    }

    private func applyLink(_ text: String, to range: NSRange) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var target: URL?
        if !trimmed.isEmpty {
            var candidate = trimmed
            if !candidate.contains(":") {
                candidate = candidate.contains("@") && !candidate.contains("/") ? "mailto:\(candidate)" : "https://\(candidate)"
            }
            target = URL(string: candidate)
            if target == nil || !["http", "https", "mailto"].contains(target?.scheme?.lowercased() ?? "") {
                NSSound.beep()
                return
            }
        }
        edit(target == nil ? "Remove Link" : "Link", selection: range) { work, selection in
            RichBodyCodec.setLink(target, in: work, range: selection) ? selection : nil
        }
    }

    // MARK: Blocks that cannot be edited

    /// The text of a block that is kept untouched (a table) may not be typed
    /// into or partly deleted; selecting the whole block and deleting it is
    /// the one way to remove it.
    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        if conflictsWithKeptBlock(range) {
            NSSound.beep()
            return false
        }
        return super.shouldChangeText(in: range, replacementString: replacementString)
    }

    private func conflictsWithKeptBlock(_ range: NSRange) -> Bool {
        guard let storage = textStorage, storage.length > 0 else { return false }
        let string = storage.string as NSString
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: string.length))
        let touched = string.paragraphRange(for: NSRange(location: min(range.location, string.length), length: clamped.length))
        var conflict = false
        storage.enumerateAttribute(NSAttributedString.Key("devmate.rich.opaque"), in: touched, options: []) { value, run, stop in
            guard value != nil else { return }
            let paragraph = string.paragraphRange(for: NSRange(location: run.location, length: 0))
            let content = NSRange(location: paragraph.location,
                                  length: paragraph.length - (paragraph.length > 0 && string.character(at: NSMaxRange(paragraph) - 1) == 0x0A ? 1 : 0))
            let covers = range.location <= paragraph.location && NSMaxRange(range) >= NSMaxRange(paragraph)
            let inserts = range.length == 0 && range.location >= content.location && range.location <= NSMaxRange(content)
            let overlaps = NSIntersectionRange(range, paragraph).length > 0
            if !covers && (inserts || overlaps) {
                conflict = true
                stop.pointee = true
            }
        }
        return conflict
    }

    // MARK: Keys

    private var paragraphInfo: RichBodyCodec.ParagraphInfo? {
        guard let storage = textStorage else { return nil }
        return RichBodyCodec.paragraph(in: storage, at: selectedRange().location)
    }

    override func insertNewline(_ sender: Any?) {
        guard selectedRange().length == 0, let info = paragraphInfo, let storage = textStorage else {
            super.insertNewline(sender)
            return
        }
        if info.kind == .opaque {
            // Next to a block that cannot be typed into, Return opens an empty
            // line above it (at its start) or below it.
            let above = selectedRange().location <= info.range.location
            edit(above ? "New Line Above" : "New Line Below") { work, _ in
                let range = RichBodyCodec.insertParagraph(nextToBlockAt: info.range.location, above: above,
                                                               in: work, baseSize: self.baseSize)
                let blank = above ? range.location : max(NSMaxRange(range) - 0, 0)
                return NSRange(location: min(blank, work.length), length: 0)
            }
            return
        }
        if !info.list.isEmpty {
            if info.textIsEmpty {
                richOutdent(nil)
            } else {
                let attributes = RichBodyCodec.typingAttributes(continuing: info, baseSize: baseSize)
                let text = NSMutableAttributedString(string: "\n", attributes: attributes)
                var marker = attributes
                marker[NSAttributedString.Key("devmate.rich.marker")] = true
                text.append(NSAttributedString(string: "\t", attributes: marker))
                insertText(text, replacementRange: selectedRange())
            }
            return
        }
        if info.textIsEmpty, info.kind == .code {
            richParagraph(nil)
            return
        }
        if info.textIsEmpty, info.quoteDepth > 0 {
            richQuote(nil)
            return
        }
        super.insertNewline(sender)
        if case .heading = info.kind, selectedRange().location >= storage.length {
            typingAttributes = RichBodyCodec.typingAttributes(continuing: info, baseSize: baseSize)
        } else if info.kind == .code || info.quoteDepth > 0 {
            typingAttributes = RichBodyCodec.typingAttributes(continuing: info, baseSize: baseSize)
        }
    }

    override func insertTab(_ sender: Any?) {
        if let info = paragraphInfo, !info.list.isEmpty {
            richIndent(nil)
        } else {
            window?.selectNextKeyView(sender)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        if let info = paragraphInfo, !info.list.isEmpty {
            richOutdent(nil)
        } else {
            window?.selectPreviousKeyView(sender)
        }
    }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, let info = paragraphInfo {
            if !info.list.isEmpty, selection.location == info.textStart {
                richOutdent(nil)
                return
            }
            if selection.location == info.range.location, info.list.isEmpty {
                if info.kind == .code || { if case .heading = info.kind { return true } else { return false } }() {
                    richParagraph(nil)
                    return
                }
                if info.quoteDepth > 0 {
                    richQuote(nil)
                    return
                }
            }
        }
        super.deleteBackward(sender)
    }

    // MARK: Paste and drop

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.html, .rtf, .string] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.html, .rtf, .string] }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        switch type {
        case .html:
            guard let data = pboard.data(forType: .html), data.count <= RichBody.maxInputLength,
                  let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16),
                  let body = RichBody.parse(html, webRoot: nil) else { return false }
            insertSanitized(body)
            return true
        case .rtf:
            guard let data = pboard.data(forType: .rtf), data.count <= 2_000_000,
                  let text = NSAttributedString(rtf: data, documentAttributes: nil) else { return false }
            insertSanitized(RichBodyCodec.body(from: text))
            return true
        case .string:
            guard let string = pboard.string(forType: .string) else { return false }
            insertPlain(string)
            return true
        default:
            return false
        }
    }

    private func insertPlain(_ text: String) {
        // Plain text keeps its line breaks and takes the current formatting.
        let clipped = String(text.prefix(RichBody.maxInputLength))
        let lines = clipped.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        insertLines(lines.map { RichBodyLine(runs: $0.isEmpty ? [] : [RichBody.Run($0)]) })
    }

    /// Put `body` at the selection: a phrase joins the line being typed in,
    /// several lines become lines of their own. Anything rich text cannot
    /// hold arrives as plain text.
    private func insertSanitized(_ body: RichBody) {
        let flat = body.flattenedForRichText()
        if let lines = flat.lines {
            insertLines(lines)
        } else {
            insertPlain(flat.plainText)
        }
    }

    private func insertLines(_ lines: [RichBodyLine]) {
        guard !lines.isEmpty, let storage = textStorage else { return }
        let selection = selectedRange()
        if lines.count == 1, lines[0].kind == .paragraph, lines[0].list.isEmpty, lines[0].quoteDepth == 0 {
            let inline = RichBodyCodec.inlineString(for: lines[0].runs, continuing: typingAttributes, baseSize: baseSize)
            insertText(inline, replacementRange: selection)
            return
        }
        let info = RichBodyCodec.paragraph(in: storage, at: selection.location)
        let text = NSMutableAttributedString()
        if selection.location > info.textStart || (info.list.isEmpty && selection.location > info.range.location) {
            text.append(NSAttributedString(string: "\n", attributes: RichBodyCodec.typingAttributes(continuing: info, baseSize: baseSize)))
        }
        text.append(RichBodyCodec.attributedString(for: lines, baseSize: baseSize))
        if NSMaxRange(selection) < NSMaxRange(info.range) {
            text.append(NSAttributedString(string: "\n", attributes: RichBodyCodec.typingAttributes(continuing: info, baseSize: baseSize)))
        }
        insertText(text, replacementRange: selection)
    }
}

/// What the formatting bar offers, with the shortcut for each.
enum RichFormat: CaseIterable {
    case bold, italic, underline, strikethrough, code, link
    case bulletedList, numberedList, quote, codeBlock, indent, outdent

    var title: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .underline: "Underline"
        case .strikethrough: "Strikethrough"
        case .code: "Inline Code"
        case .link: "Link"
        case .bulletedList: "Bulleted List"
        case .numberedList: "Numbered List"
        case .quote: "Quote"
        case .codeBlock: "Code Block"
        case .indent: "Indent List Item"
        case .outdent: "Outdent List Item"
        }
    }

    var symbol: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .underline: "underline"
        case .strikethrough: "strikethrough"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .bulletedList: "list.bullet"
        case .numberedList: "list.number"
        case .quote: "text.quote"
        case .codeBlock: "curlybraces"
        case .indent: "increase.indent"
        case .outdent: "decrease.indent"
        }
    }

    var shortcut: String {
        switch self {
        case .bold: "⌘B"
        case .italic: "⌘I"
        case .underline: "⌘U"
        case .strikethrough: "⇧⌘X"
        case .code: "⌥⌘K"
        case .link: "⌘K"
        case .bulletedList: "⇧⌘8"
        case .numberedList: "⇧⌘7"
        case .quote: "⌘'"
        case .codeBlock: "⌥⌘B"
        case .indent: "Tab"
        case .outdent: "⇧Tab"
        }
    }

    /// Digits go by the key itself, since Shift changes what they type.
    func matches(_ key: String, code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        let held = flags.intersection([.command, .option, .shift, .control])
        switch self {
        case .bold: return key == "b" && held == .command
        case .italic: return key == "i" && held == .command
        case .underline: return key == "u" && held == .command
        case .strikethrough: return key == "x" && held == [.command, .shift]
        case .code: return code == 40 && held == [.command, .option]
        case .link: return key == "k" && held == .command
        case .bulletedList: return code == 28 && held == [.command, .shift]
        case .numberedList: return code == 26 && held == [.command, .shift]
        case .quote: return key == "'" && held == .command
        case .codeBlock: return code == 11 && held == [.command, .option]
        case .indent, .outdent: return false
        }
    }
}

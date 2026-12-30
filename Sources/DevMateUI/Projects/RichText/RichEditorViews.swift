import AppKit
import DevMateCore
import SwiftUI

// MARK: - Shared pieces

/// Gives the format bar and the Mention menu a way to reach the text view.
@MainActor
final class RichEditorHandle: ObservableObject {
    weak var textView: NSTextView?

    private func focused() -> NSTextView? {
        guard let textView else { return nil }
        textView.window?.makeFirstResponder(textView)
        return textView
    }

    func perform(_ format: RichFormat) { (focused() as? RichBodyTextView)?.perform(format) }
    func setHeading(_ level: Int?) { (focused() as? RichBodyTextView)?.setHeading(level) }

    /// Puts a word at the caret, with a space on either side where it needs one.
    func insertWord(_ word: String) {
        guard let textView = focused() else { return }
        let selection = textView.selectedRange(), string = textView.string as NSString
        let before = selection.location == 0 ? " " : string.substring(with: NSRange(location: selection.location - 1, length: 1))
        let lead = before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : " "
        textView.insertText(lead + word + " ", replacementRange: selection)
    }
}

/// One undo stack for an editor across its two modes. Each text view puts its
/// edits here; switching modes removes the outgoing view's steps (they can
/// only act on its own text) and adds one step that switches back with the
/// content as it was.
@MainActor
final class EditorUndoHub: ObservableObject {
    let manager = UndoManager()
    var apply: ((RichBody.EditMode, String) -> Void)?

    init() { manager.groupsByEvent = true }

    func registerSwitch(undoTo old: (RichBody.EditMode, String), redoTo new: (RichBody.EditMode, String)) {
        manager.registerUndo(withTarget: self) { hub in
            hub.apply?(old.0, old.1)
            hub.registerSwitch(undoTo: new, redoTo: old)
        }
        manager.setActionName("Switch Editor Mode")
    }
}

/// What the two text views need from their host.
struct EditorHooks {
    var focusRequested: Binding<Bool>?
    var autoFocus = true
    var undo: UndoManager?
    var accessibilityLabel: String
}

struct RichFormatBar: View {
    let handle: RichEditorHandle

    var body: some View {
        HStack(spacing: 1) {
            ForEach([RichFormat.bold, .italic, .underline, .strikethrough, .code, .link], id: \.self, content: button)
            Divider().frame(height: 14).padding(.horizontal, 3)
            Menu {
                Button("Paragraph") { handle.setHeading(nil) }
                ForEach(1..<5) { level in Button("Heading \(level)") { handle.setHeading(level) } }
            } label: {
                Image(systemName: "textformat.size")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Paragraph or heading level")
            .accessibilityLabel("Text size")
            ForEach([RichFormat.bulletedList, .numberedList, .quote, .codeBlock, .indent, .outdent], id: \.self, content: button)
        }
    }

    private func button(_ format: RichFormat) -> some View {
        Button { handle.perform(format) } label: {
            Image(systemName: format.symbol).frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .help("\(format.title) (\(format.shortcut))")
        .accessibilityLabel(format.title)
    }
}

/// Moves the cursor into an editor once, when the host asks, and resets the
/// request so clicking elsewhere afterwards is not overridden.
@MainActor
private func focus(_ textView: NSTextView, request: Binding<Bool>?) {
    guard let request, request.wrappedValue else { return }
    DispatchQueue.main.async {
        if let window = textView.window, window.firstResponder !== textView {
            window.makeFirstResponder(textView)
        }
        request.wrappedValue = false
    }
}

/// Whether `string` holds anything but whitespace, without copying it. Cheap
/// enough to run on every keystroke.
func hasVisibleText(_ string: NSString) -> Bool {
    string.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted).location != NSNotFound
}

// MARK: - Rich text editor

struct RichTextEditor: NSViewRepresentable {
    let initial: NSAttributedString
    let generation: Int
    let baseSize: CGFloat
    let handle: RichEditorHandle
    let hooks: EditorHooks
    /// When set, a keystroke hands over a way to read the body instead of the
    /// body itself, so the host decides when the conversion is worth doing.
    /// The flag says whether the text holds anything but whitespace.
    var onDeferredChange: ((_ body: @escaping () -> RichBody, _ hasVisibleText: Bool) -> Void)? = nil
    let onChange: (RichBody) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// TextKit 1, not 2. TextKit 2 adds a subview for each line it lays out,
    /// on every keystroke, and inside SwiftUI each added subview makes the
    /// hosting view update its whole graph: with a long item open that cost
    /// more than everything else a keystroke does. TextKit 1 draws the text
    /// in the text view itself.
    static func makeTextView() -> RichBodyTextView {
        let textView = RichBodyTextView(usingTextLayoutManager: false)
        textView.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        return textView
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = Self.makeTextView()
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsImageEditing = false
        textView.allowsUndo = true
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticLinkDetectionEnabled = true
        textView.drawsBackground = false
        textView.delegate = context.coordinator
        textView.setAccessibilityLabel(hooks.accessibilityLabel)
        context.coordinator.textView = textView
        context.coordinator.parent = self
        handle.textView = textView

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = textView
        configure(textView)
        load(into: textView, coordinator: context.coordinator)
        if hooks.autoFocus {
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? RichBodyTextView else { return }
        handle.textView = textView
        configure(textView)
        textView.isEditable = context.environment.isEnabled
        if context.coordinator.generation != generation { load(into: textView, coordinator: context.coordinator) }
        focus(textView, request: hooks.focusRequested)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let textView = scroll.documentView as? RichBodyTextView else { return }
        coordinator.parent?.hooks.undo?.removeAllActions(withTarget: textView)
        textView.undoManager?.removeAllActions(withTarget: textView)
    }

    private func configure(_ textView: RichBodyTextView) {
        textView.baseSize = baseSize
    }

    private func load(into textView: RichBodyTextView, coordinator: Coordinator) {
        coordinator.generation = generation
        coordinator.loading = true
        textView.baseSize = baseSize
        textView.textStorage?.setAttributedString(initial)
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: baseSize),
            .foregroundColor: NSColor.labelColor,
            NSAttributedString.Key("devmate.rich.block"): "p",
        ]
        hooks.undo?.removeAllActions(withTarget: textView)
        textView.undoManager?.removeAllActions(withTarget: textView)
        coordinator.loading = false
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RichTextEditor?
        weak var textView: RichBodyTextView?
        var generation = -1
        var loading = false

        func undoManager(for view: NSTextView) -> UndoManager? { parent?.hooks.undo }

        func textDidChange(_ notification: Notification) {
            guard !loading, let textView, let storage = textView.textStorage, let parent else { return }
            let selection = textView.selectedRange()
            let position = paragraphPosition(in: storage.string as NSString, at: selection.location)
            textView.undoManager?.disableUndoRegistration()
            let changed = RichBodyCodec.refreshMarkers(in: storage, baseSize: parent.baseSize)
            textView.undoManager?.enableUndoRegistration()
            if changed, selection.length == 0 {
                textView.setSelectedRange(NSRange(location: location(for: position, in: storage.string as NSString), length: 0))
            }
            if let deferred = parent.onDeferredChange {
                deferred({ RichBodyCodec.body(from: storage) }, hasVisibleText(storage.string as NSString))
            } else {
                parent.onChange(RichBodyCodec.body(from: storage))
            }
        }

        /// A caret kept by its paragraph and its distance from the paragraph's end,
        /// so renumbering a marker ahead of it does not move it.
        private func paragraphPosition(in string: NSString, at location: Int) -> (index: Int, fromEnd: Int) {
            var index = 0
            var start = 0
            var cursor = 0
            while cursor < min(location, string.length) {
                if string.character(at: cursor) == 0x0A { index += 1; start = cursor + 1 }
                cursor += 1
            }
            var end = start
            while end < string.length, string.character(at: end) != 0x0A { end += 1 }
            return (index, end - location)
        }

        private func location(for position: (index: Int, fromEnd: Int), in string: NSString) -> Int {
            var start = 0
            var index = 0
            while index < position.index, start < string.length {
                if string.character(at: start) == 0x0A { index += 1 }
                start += 1
            }
            var end = start
            while end < string.length, string.character(at: end) != 0x0A { end += 1 }
            return max(start, end - position.fromEnd)
        }

        /// The caret may not sit inside a list marker.
        func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange,
                      toCharacterRange new: NSRange) -> NSRange {
            guard new.length == 0, let storage = textView.textStorage, storage.length > 0 else { return new }
            let info = RichBodyCodec.paragraph(in: storage, at: new.location)
            guard !info.list.isEmpty, new.location < info.textStart else { return new }
            if old.length == 0, old.location == info.textStart, new.location < old.location, info.range.location > 0 {
                return NSRange(location: info.range.location - 1, length: 0)
            }
            return NSRange(location: info.textStart, length: 0)
        }
    }
}

// MARK: - Markdown editor

struct MarkdownEditor: NSViewRepresentable {
    let text: String
    let generation: Int
    let baseSize: CGFloat
    let handle: RichEditorHandle
    let hooks: EditorHooks
    /// As `RichTextEditor.onDeferredChange`: the text is read when the host asks.
    var onDeferredChange: ((_ text: @escaping () -> String, _ hasVisibleText: Bool) -> Void)? = nil
    let onChange: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// TextKit 1, for the reason given at `RichTextEditor.makeTextView()`.
    static func makeTextView() -> NSTextView {
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        return textView
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = Self.makeTextView()
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.drawsBackground = false
        textView.font = NSFont.monospacedSystemFont(ofSize: max(baseSize - 1, 10), weight: .regular)
        textView.textColor = .labelColor
        textView.delegate = context.coordinator
        textView.setAccessibilityLabel(hooks.accessibilityLabel)
        context.coordinator.parent = self
        context.coordinator.textView = textView
        handle.textView = textView

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = textView
        load(into: textView, coordinator: context.coordinator)
        if hooks.autoFocus {
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NSTextView else { return }
        handle.textView = textView
        textView.isEditable = context.environment.isEnabled
        if context.coordinator.generation != generation { load(into: textView, coordinator: context.coordinator) }
        focus(textView, request: hooks.focusRequested)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        coordinator.parent?.hooks.undo?.removeAllActions(withTarget: textView)
        textView.undoManager?.removeAllActions(withTarget: textView)
    }

    private func load(into textView: NSTextView, coordinator: Coordinator) {
        coordinator.generation = generation
        coordinator.loading = true
        textView.string = text
        hooks.undo?.removeAllActions(withTarget: textView)
        textView.undoManager?.removeAllActions(withTarget: textView)
        coordinator.loading = false
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor?
        weak var textView: NSTextView?
        var generation = -1
        var loading = false

        func undoManager(for view: NSTextView) -> UndoManager? { parent?.hooks.undo }

        func textDidChange(_ notification: Notification) {
            guard !loading, let textView = notification.object as? NSTextView else { return }
            if let deferred = parent?.onDeferredChange {
                deferred({ textView.string }, hasVisibleText(textView.string as NSString))
            } else {
                parent?.onChange(textView.string)
            }
        }
    }
}

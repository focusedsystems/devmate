import AppKit
import DevMateCore
import SwiftUI

/// An editor for a comment or a description, as formatted text or as Markdown. The draft is a
/// Markdown string either way, so it is kept, restored and posted as one.
///
/// Typing does not touch `draft` on every keystroke: any change SwiftUI sees
/// lays out the whole item again, so a keystroke would cost as much as the
/// discussion is long. The text stays in the text view and becomes the draft
/// after a pause, at once when the draft goes from blank to written or back,
/// and whenever the host calls `commit.flush()`.
struct RichTextComposer: View {
    /// What is being written. Each remembers its own choice of editor.
    enum Purpose {
        case comment, description

        var modeKey: String {
            switch self {
            case .comment: "devmate.projects.commentEditor"
            case .description: "devmate.projects.descriptionEditor"
            }
        }
        var defaultMode: RichBody.EditMode { self == .comment ? .richText : .markdown }
        var noun: String { self == .comment ? "comment" : "text" }
        var lines: CGFloat { self == .comment ? 5 : 14 }
    }

    @Binding var draft: String
    let accessibilityLabel: String
    var autoFocus = false
    let commit: ComposerCommit
    @ObservedObject var handle: RichEditorHandle

    private let purpose: Purpose
    @AppStorage private var storedMode: String
    @State private var mode: RichBody.EditMode?
    @State private var markdownText = ""
    @State private var richInitial = NSAttributedString()
    @State private var generation = 0
    @State private var notice: String?
    @State private var live = ComposerLiveState()
    @StateObject private var undoHub = EditorUndoHub()

    @Environment(\.devMateFontScale) private var scale
    private var baseSize: CGFloat { (13 * CGFloat(scale)).rounded() }
    /// The purpose's lines, with the text view's margins.
    private var height: CGFloat { (baseSize * 1.32 * purpose.lines + 12).rounded() }

    init(draft: Binding<String>, accessibilityLabel: String, autoFocus: Bool = false, commit: ComposerCommit,
         handle: RichEditorHandle, purpose: Purpose = .comment) {
        _draft = draft
        self.accessibilityLabel = accessibilityLabel
        self.autoFocus = autoFocus
        self.commit = commit
        self.handle = handle
        self.purpose = purpose
        _storedMode = AppStorage(wrappedValue: purpose.defaultMode.rawValue, purpose.modeKey)
    }

    private var hooks: EditorHooks {
        EditorHooks(autoFocus: autoFocus, undo: undoHub.manager, accessibilityLabel: accessibilityLabel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Picker("Editor", selection: Binding(get: { mode ?? .markdown }, set: { switchMode(to: $0) })) {
                    ForEach(RichBody.EditMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                .help("Write formatted text or Markdown. Your choice is remembered.")
                if mode == .richText {
                    ScrollView(.horizontal, showsIndicators: false) { RichFormatBar(handle: handle) }
                }
                Spacer(minLength: 0)
            }
            if let notice {
                Label(notice, systemImage: "info.circle").devFont(.caption).fixedSize(horizontal: false, vertical: true)
            }
            editor
                .frame(height: height)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
        }
        .onAppear {
            undoHub.apply = { apply($0, $1) }
            commit.pending = { flushPending() }
            if mode == nil { load(from: draft) }
        }
        .onDisappear { flushPending() }
        .onChange(of: draft) { _, new in
            if new != live.lastPublished { load(from: new) }
        }
    }

    @ViewBuilder
    private var editor: some View {
        switch mode {
        case .richText:
            RichTextEditor(initial: richInitial, generation: generation, baseSize: baseSize, handle: handle, hooks: hooks,
                           onDeferredChange: { read, visible in holdForPause(visible) { text(read()) } }) {
                publish(text($0))
            }
        case .markdown:
            MarkdownEditor(text: markdownText, generation: generation, baseSize: baseSize, handle: handle, hooks: hooks,
                           onDeferredChange: { read, visible in holdForPause(visible, read) }) { publish($0) }
        case nil:
            Color.clear
        }
    }

    // MARK: State

    private func load(from draft: String) {
        // Text from the host replaces anything pending, so a pause can never
        // write the old text over the new.
        live.cancelPending()
        live.lastPublished = draft
        live.hasText = hasVisibleText(draft as NSString)
        let reasons = RichBody.richTextBlockers(forComment: draft)
        notice = nil
        if storedMode == RichBody.EditMode.richText.rawValue {
            if reasons.isEmpty { return prepare(.richText, draft) }
            notice = blockerNotice(reasons)
        }
        prepare(.markdown, draft)
    }

    private func blockerNotice(_ reasons: [String]) -> String {
        "Rich Text would lose part of this \(purpose.noun): \(reasons.joined(separator: ", "))."
    }

    private func prepare(_ new: RichBody.EditMode, _ markdown: String) {
        switch new {
        case .markdown: markdownText = markdown
        case .richText:
            richInitial = RichBodyCodec.attributedString(for: .comment(markdown), baseSize: baseSize) ?? NSAttributedString()
        }
        generation += 1
        mode = new
    }

    private func text(_ body: RichBody) -> String { body.isBlank ? "" : body.markdown }

    private func switchMode(to new: RichBody.EditMode) {
        guard let current = mode, new != current else { return }
        flushPending()
        let text = live.lastPublished ?? draft
        if new == .richText {
            let reasons = RichBody.richTextBlockers(forComment: text)
            guard reasons.isEmpty else {
                notice = blockerNotice(reasons)
                return
            }
        }
        notice = nil
        storedMode = new.rawValue
        prepare(new, text)
        undoHub.registerSwitch(undoTo: (current, text), redoTo: (new, text))
    }

    private func apply(_ target: RichBody.EditMode, _ markdown: String) {
        live.cancelPending()
        notice = nil
        storedMode = target.rawValue
        prepare(target, markdown)
        publish(markdown)
    }

    private func publish(_ markdown: String) {
        let next = hasVisibleText(markdown as NSString) ? markdown : ""
        live.lastPublished = next
        live.hasText = !next.isEmpty
        if draft != next { draft = next }
    }

    private func holdForPause(_ hasText: Bool, _ read: @escaping () -> String) {
        live.pending = read
        if hasText != live.hasText { return flushPending() }
        live.pause?.cancel()
        let pause = DispatchWorkItem { flushPending() }
        live.pause = pause
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: pause)
    }

    private func flushPending() {
        guard let read = live.pending else { return }
        live.cancelPending()
        publish(read())
    }
}

/// Lets a host bring the draft up to date before it reads it.
@MainActor
final class ComposerCommit: ObservableObject {
    fileprivate(set) var pending: (() -> Void)?

    func flush() { pending?() }
}

/// What typing changes, held outside SwiftUI so a keystroke is not an update.
@MainActor
private final class ComposerLiveState {
    var lastPublished: String?
    var hasText = false
    var pending: (() -> String)?
    var pause: DispatchWorkItem?

    func cancelPending() {
        pending = nil
        pause?.cancel()
        pause = nil
    }
}

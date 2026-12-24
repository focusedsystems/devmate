import AppKit
import DevMateCore
import DevMateGit
import SwiftUI

/// The chosen file's diff, or, with none chosen, the branch's commits and totals.
struct ChangeDetailPane: View {
    @ObservedObject var model: ChangesInspectorModel
    let changes: BranchChanges
    var focus: FocusState<ChangesInspectorView.Pane?>.Binding

    var body: some View {
        Group {
            if let file = model.selectedFile {
                ChangeDiffView(model: model, file: file, focus: focus)
            } else {
                ChangeSummaryView(changes: changes)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Unified, read only, no cards: rows on the pane's own background. The
/// Quick Look window shows the same view with room for all of it.
struct ChangeDiffView: View {
    @ObservedObject var model: ChangesInspectorModel
    let file: ChangedFile
    var focus: FocusState<ChangesInspectorView.Pane?>.Binding
    /// In the Quick Look window, what closes it. Nil in the pane under the file list.
    var close: (() -> Void)?
    @Environment(\.changeQuickLook) private var quickLook

    var body: some View {
        VStack(spacing: 0) {
            // The whole path and the change count when they fit; narrower, the
            // count goes, then the path shortens to the file's own name.
            ViewThatFits(in: .horizontal) {
                titleRow(name: file.path, showsCount: true, truncates: false)
                titleRow(name: file.path, showsCount: false, truncates: false)
                titleRow(name: (file.path as NSString).lastPathComponent, showsCount: false, truncates: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            body(for: model.diffPhase)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func titleRow(name: String, showsCount: Bool, truncates: Bool) -> some View {
        HStack(spacing: 8) {
            Text(file.status.letter)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .foregroundStyle(ChangeColors.status(file.status))
                .help(file.status.title)
            Text(name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                .fixedSize(horizontal: !truncates, vertical: false)
                .help(file.path)
            Spacer(minLength: 6)
            if showsCount { lineCounts; hunkCount }
            hunkButtons
            if close != nil {
                fileButtons
            } else {
                Button { quickLook?() } label: { Label("Quick Look", systemImage: "eye") }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut("y", modifiers: .command)
                    .help("Show the whole diff in a floating window (Space or ⌘Y)")
                    .fixedSize()
            }
        }
    }

    /// The outline beside the pane already shows these; the window has no outline.
    @ViewBuilder
    private var lineCounts: some View {
        if close != nil, !file.isBinary {
            HStack(spacing: 4) {
                Text("+\(file.insertions ?? 0)").foregroundStyle(ChangeColors.addition)
                Text("\u{2212}\(file.deletions ?? 0)").foregroundStyle(ChangeColors.deletion)
            }
            .font(.callout.monospacedDigit()).fixedSize()
        }
    }

    private var fileButtons: some View {
        ControlGroup {
            Button { model.stepFile(-1) } label: { Label("Previous File", systemImage: "chevron.left") }
                .keyboardShortcut(.leftArrow, modifiers: [.control, .command])
                .disabled(model.file(-1) == nil)
                .help("Previous file (⌃⌘←)")
            Button { model.stepFile(1) } label: { Label("Next File", systemImage: "chevron.right") }
                .keyboardShortcut(.rightArrow, modifiers: [.control, .command])
                .disabled(model.file(1) == nil)
                .help("Next file (⌃⌘→)")
        }
        .labelStyle(.iconOnly)
        .controlGroupStyle(.navigation)
        .fixedSize()
    }

    @ViewBuilder
    private var hunkCount: some View {
        let count = model.diff.hunks.count
        if count > 0 {
            Text(model.hunkIndex < 0 ? "\(count) \(count == 1 ? "change" : "changes")" : "Change \(model.hunkIndex + 1) of \(count)")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
        }
    }

    @ViewBuilder
    private var hunkButtons: some View {
        let count = model.diff.hunks.count
        if count > 0 {
            ControlGroup {
                Button { model.stepHunk(-1) } label: { Label("Previous Change", systemImage: "chevron.up") }
                    .keyboardShortcut(.upArrow, modifiers: [.control, .command])
                    .disabled(model.hunkIndex <= 0)
                    .help("Previous change (⌃⌘↑)")
                Button { model.stepHunk(1) } label: { Label("Next Change", systemImage: "chevron.down") }
                    .keyboardShortcut(.downArrow, modifiers: [.control, .command])
                    .disabled(model.hunkIndex >= count - 1)
                    .help("Next change (⌃⌘↓)")
            }
            .labelStyle(.iconOnly)
            .controlGroupStyle(.navigation)
            .fixedSize()
        }
    }

    @ViewBuilder
    private func body(for phase: ChangesInspectorModel.DiffPhase) -> some View {
        switch phase {
        case .none, .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView("Diff Unavailable", systemImage: "exclamationmark.triangle", description: Text(message))
        case .ready:
            if let reason = model.diff.emptyReason {
                ContentUnavailableView(reason, systemImage: "doc")
            } else {
                DiffRows(diff: model.diff, focus: model.hunkIndex, paneFocus: focus, close: close)
                    .id(file.path)
            }
        }
    }
}

struct DiffRows: View {
    let diff: PreparedDiff
    let focus: Int
    var paneFocus: FocusState<ChangesInspectorView.Pane?>.Binding
    var close: (() -> Void)?
    @State private var viewportWidth: CGFloat = 0
    static let headerPadding: CGFloat = 10

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(diff.hunks) { hunk in
                        Text(hunk.header)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, Self.headerPadding)
                            .padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .quaternaryLabelColor).opacity(0.25))
                            .id("hunk-\(hunk.id)")
                        ForEach(hunk.rows) { row in
                            DiffRow(row: row).contextMenu {
                                Button("Copy Line") { copy(String(row.text.characters)) }
                                Button("Copy Change") { copy(hunk.patchText) }
                            }
                        }
                    }
                    if diff.omittedRows > 0 {
                        Text("\(diff.omittedRows) more lines not shown")
                            .font(.callout).foregroundStyle(.secondary).padding(10)
                    }
                }
                .frame(width: max(viewportWidth, diff.contentWidth), alignment: .leading)
                .background { VisibleWidthReader { viewportWidth = $0 } }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .focusable()
            .focusEffectDisabled()
            .focused(paneFocus, equals: .diff)
            .onKeyPress(.space, phases: .down) { _ in
                guard let close else { return .ignored }
                close()
                return .handled
            }
            .onKeyPress(.escape) {
                if let close { close(); return .handled }
                paneFocus.wrappedValue = .list
                return .handled
            }
            .onChange(of: focus) { _, new in
                guard new >= 0 else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("hunk-\(new)", anchor: .topLeading) }
            }
        }
        .accessibilityLabel("Diff")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Tells how wide the visible part of the scroll view around it is. SwiftUI
/// gives the whole width, scroll bars that always show included, so content
/// made that wide would scroll sideways with nothing there.
private struct VisibleWidthReader: NSViewRepresentable {
    let changed: (CGFloat) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ view: ReaderView, context: Context) { view.changed = changed }

    static func dismantleNSView(_ view: ReaderView, coordinator: ()) { view.stop() }

    final class ReaderView: NSView {
        var changed: ((CGFloat) -> Void)?
        private weak var clip: NSClipView?
        private var note: NSObjectProtocol?
        private var last: CGFloat = -1

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            self.clip = clip
            clip.postsFrameChangedNotifications = true
            note = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func stop() {
            if let note { NotificationCenter.default.removeObserver(note) }
            note = nil
        }

        /// After the layout pass that brought the change, which must not change state itself.
        private func report() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let width = self.clip?.bounds.width, width != self.last else { return }
                self.last = width
                self.changed?(width)
            }
        }
    }
}

struct DiffRow: View {
    let row: PreparedDiff.Row
    private static let numberWidth: CGFloat = 38, numberPadding: CGFloat = 4, signWidth: CGFloat = 18
    static let trailingPadding: CGFloat = 12
    static var gutterWidth: CGFloat { (numberWidth + numberPadding) * 2 + signWidth }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            number(row.old)
            number(row.new)
            Text(sign)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .foregroundStyle(signColor)
                .frame(width: Self.signWidth)
            Text(row.text)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(row.kind == .note ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.trailing, Self.trailingPadding)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kindName) \(String(row.text.characters))")
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(width: Self.numberWidth, alignment: .trailing)
            .padding(.trailing, Self.numberPadding)
    }

    private var sign: String {
        switch row.kind {
        case .addition: "+"
        case .deletion: "−"
        case .context, .note: ""
        }
    }

    private var signColor: Color { row.kind == .addition ? ChangeColors.addition : ChangeColors.deletion }

    private var background: Color {
        switch row.kind {
        case .addition: ChangeColors.addition.opacity(0.16)
        case .deletion: DiffColors.removedFill
        case .context, .note: .clear
        }
    }

    private var kindName: String {
        switch row.kind {
        case .addition: "Added"
        case .deletion: "Removed"
        case .context: "Unchanged"
        case .note: "Note"
        }
    }
}

/// With no file chosen: the commits the branch carries, or, when it carries
/// none or only uncommitted work is shown, the checkout's latest ones.
struct ChangeSummaryView: View {
    let changes: BranchChanges
    @Environment(\.openCommit) private var openCommit
    @State private var chosen: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                Text(headline(full: true))
                Text(headline(full: false)).lineLimit(1).truncationMode(.tail)
            }
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            if commits.isEmpty {
                ContentUnavailableView("Choose a File", systemImage: "doc.text.magnifyingglass",
                                       description: Text("Nothing is committed yet. Choose a file to see its diff."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(commits, id: \.sha, selection: $chosen) { commit in
                    ViewThatFits(in: .horizontal) {
                        CommitRow(commit: commit, narrow: false)
                        CommitRow(commit: commit, narrow: true)
                    }
                    .contentShape(Rectangle())
                    // One click opens it, and leaves the row chosen for when it closes.
                    .simultaneousGesture(TapGesture().onEnded { open(commit) })
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { open(commit) }
                }
                .listStyle(.inset)
                .onKeyPress(keys: [.return, .space], phases: .down) { _ in
                    guard let commit = commits.first(where: { $0.sha == chosen }) else { return .ignored }
                    open(commit)
                    return .handled
                }
                .contextMenu(forSelectionType: String.self) { shas in
                    if let commit = commits.first(where: { shas.contains($0.sha) }) {
                        Button("Open Commit") { open(commit) }
                        Divider()
                        Button("Copy SHA") { DevWeb.copy(commit.sha) }
                        Button("Copy Subject") { DevWeb.copy(commit.subject) }
                    }
                }
                .accessibilityLabel(showsOwn ? "Commits on this branch" : "Recent commits")
            }
        }
    }

    private func open(_ commit: RepoCommit) {
        chosen = commit.sha
        openCommit?(commit, of: commits)
    }

    private var showsOwn: Bool { changes.scope == .allChanges && !changes.commits.isEmpty }
    var commits: [RepoCommit] { showsOwn ? changes.commits : changes.recentCommits }

    /// "3 commits · 12 files changed · +40 −8", or without the line counts when narrow.
    func headline(full: Bool) -> String {
        let commits = changes.commits.count
        let files = changes.files.count
        if files == 0, !showsOwn { return "Recent commits" }
        var parts: [String] = []
        if changes.scope == .allChanges, commits > 0 { parts.append("\(commits) \(commits == 1 ? "commit" : "commits")") }
        parts.append(full ? "\(files) \(files == 1 ? "file" : "files") changed" : "\(files) \(files == 1 ? "file" : "files")")
        if full { parts.append("+\(changes.insertions) \u{2212}\(changes.deletions)") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// A commit: its short name, subject and age. Narrow, the age is written
/// short and the subject truncates; the subject is in the tooltip.
struct CommitRow: View {
    let commit: RepoCommit
    let narrow: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(commit.shortSha).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                .fixedSize()
            Text(commit.subject).lineLimit(1).truncationMode(.tail)
                .fixedSize(horizontal: !narrow, vertical: false)
                .help(commit.subject)
            Spacer(minLength: 6)
            if let date = commit.date {
                Text(date, format: .relative(presentation: .numeric, unitsStyle: narrow ? .narrow : .abbreviated))
                    .font(.callout).foregroundStyle(.secondary).fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

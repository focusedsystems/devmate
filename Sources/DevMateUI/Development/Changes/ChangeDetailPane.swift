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

/// Unified, read only, no cards: rows on the pane's own background.
struct ChangeDiffView: View {
    @ObservedObject var model: ChangesInspectorModel
    let file: ChangedFile
    var focus: FocusState<ChangesInspectorView.Pane?>.Binding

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
            if showsCount { hunkCount }
            hunkButtons
        }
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
                DiffRows(diff: model.diff, focus: model.hunkIndex, paneFocus: focus)
            }
        }
    }
}

struct DiffRows: View {
    let diff: PreparedDiff
    let focus: Int
    var paneFocus: FocusState<ChangesInspectorView.Pane?>.Binding
    @State private var viewportWidth: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(diff.hunks) { hunk in
                        Text(hunk.header)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .quaternaryLabelColor).opacity(0.25))
                            .id("hunk-\(hunk.id)")
                        ForEach(hunk.rows) { DiffRow(row: $0) }
                    }
                    if diff.omittedRows > 0 {
                        Text("\(diff.omittedRows) more lines not shown")
                            .font(.callout).foregroundStyle(.secondary).padding(10)
                    }
                }
                .frame(minWidth: viewportWidth, alignment: .leading)
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { viewportWidth = $0 }
            .background(Color(nsColor: .textBackgroundColor))
            .focusable()
            .focusEffectDisabled()
            .focused(paneFocus, equals: .diff)
            .onKeyPress(.escape) {
                paneFocus.wrappedValue = .list
                return .handled
            }
            .onChange(of: focus) { _, new in
                guard new >= 0 else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("hunk-\(new)", anchor: .top) }
            }
        }
        .accessibilityLabel("Diff")
    }
}

struct DiffRow: View {
    let row: PreparedDiff.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            number(row.old)
            number(row.new)
            Text(sign)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .foregroundStyle(signColor)
                .frame(width: 18)
            Text(row.text)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(row.kind == .note ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.trailing, 12)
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
            .frame(width: 38, alignment: .trailing)
            .padding(.trailing, 4)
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

/// With no file chosen: what the branch carries.
struct ChangeSummaryView: View {
    let changes: BranchChanges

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
            if changes.scope == .uncommitted || changes.commits.isEmpty {
                ContentUnavailableView("Choose a File", systemImage: "doc.text.magnifyingglass",
                                       description: Text(changes.scope == .allChanges
                                                         ? "Nothing is committed on this branch yet. Choose a file to see its diff."
                                                         : "Its diff shows here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(changes.commits, id: \.sha) { commit in
                    ViewThatFits(in: .horizontal) {
                        CommitRow(commit: commit, narrow: false)
                        CommitRow(commit: commit, narrow: true)
                    }
                }
                .listStyle(.inset)
                .accessibilityLabel("Commits on this branch")
            }
        }
    }

    /// "3 commits · 12 files changed · +40 −8", or without the line counts when narrow.
    func headline(full: Bool) -> String {
        let commits = changes.commits.count
        let files = changes.files.count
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

import AppKit
import DevMateCore
import DevMateGit
import SwiftUI

/// The branch a checkout is on and what it would put in a pull request: a
/// header, the changed files as an outline above, and the chosen file's diff
/// below. Read only. It does its work only while it is on screen.
public struct ChangesInspectorView: View {
    enum Pane: Hashable { case list, diff }

    @FocusState private var focus: Pane?
    @StateObject private var model: ChangesInspectorModel
    private let folder: String?
    private let pullRequest: ChangesPullRequest?
    private let openPullRequest: ((ChangesPullRequest) -> Void)?
    private let refreshToken: Int
    @Environment(\.appearsActive) private var appearsActive

    /// The checkout at `folder`, read with git on this Mac.
    /// - Parameters:
    ///   - base: the branch to measure from; the default branch's remote copy when nil.
    ///   - refreshToken: change it to read again, such as each time the agent ends a turn.
    ///   - pullRequest: the branch's pull request when the host knows one.
    ///   - openPullRequest: what choosing the pull request does. Nil shows it without a button.
    public init(folder: String, base: String? = nil, refreshToken: Int = 0, pullRequest: ChangesPullRequest? = nil,
                openPullRequest: ((ChangesPullRequest) -> Void)? = nil) {
        _model = StateObject(wrappedValue: ChangesInspectorModel(source: GitChangesSource(folder: folder, base: base)))
        self.folder = folder
        self.base = base
        self.refreshToken = refreshToken
        self.pullRequest = pullRequest
        self.openPullRequest = openPullRequest
    }

    private let base: String?

    /// Any source, such as a fixture drawn without a repository.
    public init(model: ChangesInspectorModel, pullRequest: ChangesPullRequest? = nil,
                openPullRequest: ((ChangesPullRequest) -> Void)? = nil) {
        _model = StateObject(wrappedValue: model)
        self.folder = nil
        self.base = nil
        self.refreshToken = 0
        self.pullRequest = pullRequest
        self.openPullRequest = openPullRequest
    }

    public var body: some View {
        VStack(spacing: 0) {
            ChangesHeader(changes: model.changes, pullRequest: pullRequest, open: openPullRequest)
            Divider()
            content
        }
        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.setActive(appearsActive); model.start() }
        .onDisappear { model.stop() }
        .onChange(of: appearsActive) { _, active in model.setActive(active) }
        .onChange(of: folder) { _, new in
            if let new { model.use(GitChangesSource(folder: new, base: base)) }
        }
        .onChange(of: refreshToken) { _, _ in model.refresh(force: true) }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notRepository:
            ContentUnavailableView("Not a Git Repository", systemImage: "folder.badge.questionmark",
                                   description: Text("This folder is not in a repository, so there are no changes to show."))
        case .failed(let message):
            ContentUnavailableView("Changes Unavailable", systemImage: "exclamationmark.triangle", description: Text(message))
        case .ready(let changes):
            ResizableSplit {
                ChangedFilesPane(model: model, changes: changes, focus: $focus)
            } bottom: {
                ChangeDetailPane(model: model, changes: changes, focus: $focus)
            }
        }
    }
}

/// Repo and worktree, the branch with its base and distance from it, and the pull request.
struct ChangesHeader: View {
    let changes: BranchChanges?
    let pullRequest: ChangesPullRequest?
    let open: ((ChangesPullRequest) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let changes {
                HStack(spacing: 6) {
                    Text(changes.repoName).font(.headline).lineLimit(1)
                    if let worktree = changes.worktreeName {
                        Text("·").foregroundStyle(.secondary)
                        Label(worktree, systemImage: "square.stack.3d.up").labelStyle(.titleAndIcon)
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let pullRequest { pullRequestView(pullRequest) }
                }
                HStack(spacing: 6) {
                    Label(changes.branch ?? "Detached at \(changes.headShort ?? "HEAD")", systemImage: "arrow.triangle.branch")
                        .font(.subheadline).lineLimit(1).truncationMode(.middle)
                    if let base = changes.base, changes.branch != nil {
                        Text("from").foregroundStyle(.secondary).font(.subheadline)
                        Text(base).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if changes.ahead > 0 || changes.behind > 0 {
                        Text(distance(changes))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .help("\(changes.ahead) commits ahead of and \(changes.behind) behind \(changes.base ?? "the base")")
                    }
                }
            } else {
                Text("Changes").font(.headline)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func distance(_ changes: BranchChanges) -> String {
        [changes.ahead > 0 ? "↑\(changes.ahead)" : nil, changes.behind > 0 ? "↓\(changes.behind)" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    @ViewBuilder
    private func pullRequestView(_ pr: ChangesPullRequest) -> some View {
        let label = HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.pull")
            Text("#\(pr.number)").monospacedDigit()
            Text(Self.stateText(pr)).foregroundStyle(.secondary)
            if let checks = pr.checks {
                Image(systemName: checks.symbol).foregroundStyle(checks.tint).help("Checks \(checks.rawValue)")
            }
        }
        .font(.subheadline)
        if let open {
            Button { open(pr) } label: { label }
                .buttonStyle(.plain)
                .help("Open pull request #\(pr.number) in Development")
        } else {
            label
        }
    }

    static func stateText(_ pr: ChangesPullRequest) -> String {
        switch pr.state {
        case .open: "Open"
        case .draft: "Draft"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }
}

extension ChangesPullRequest.Checks {
    var symbol: String {
        switch self {
        case .passing: "checkmark.circle.fill"
        case .failing: "xmark.circle.fill"
        case .pending: "clock.fill"
        }
    }

    var tint: Color {
        switch self {
        case .passing: Color(nsColor: .systemGreen)
        case .failing: Color(nsColor: .systemRed)
        case .pending: Color(nsColor: .systemOrange)
        }
    }
}

/// The scope switch and the outline of changed files, folders open.
struct ChangedFilesPane: View {
    @ObservedObject var model: ChangesInspectorModel
    let changes: BranchChanges
    var focus: FocusState<ChangesInspectorView.Pane?>.Binding

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Scope", selection: $model.scope) {
                    ForEach(ChangeScope.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("All Changes is what a pull request would carry. Uncommitted is only what is not committed yet.")
                Spacer(minLength: 8)
                Text(totals).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            if changes.files.isEmpty {
                ContentUnavailableView(model.scope == .allChanges ? "No Changes" : "Nothing Uncommitted",
                                       systemImage: "checkmark.circle",
                                       description: Text(model.scope == .allChanges
                                                         ? "This checkout matches \(changes.base ?? "its base")."
                                                         : "Everything here is committed."))
            } else {
                ScrollViewReader { proxy in
                List(selection: $model.selection) {
                    ChangeRows(nodes: model.tree, model: model, listFocused: focus.wrappedValue == .list)
                    if changes.omittedNewFiles > 0 {
                        Text("\(changes.omittedNewFiles) more new files not shown")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
                .focused(focus, equals: .list)
                .onKeyPress(.return) { show() }
                .onKeyPress(.space) { show() }
                .environment(\.defaultMinListRowHeight, 22)
                .listRowSeparator(.hidden)
                .onCopyCommand {
                    model.selection.map { [NSItemProvider(object: $0 as NSString)] } ?? []
                }
                .accessibilityLabel("Changed files")
                .onChange(of: model.selection, initial: true) { _, path in
                    if let path {
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(50))
                            proxy.scrollTo(path, anchor: .center)
                        }
                    }
                }
                }
            }
        }
    }

    /// Return or Space: into the diff of the chosen file, where the arrows scroll it.
    private func show() -> KeyPress.Result {
        guard model.selection != nil else { return .ignored }
        focus.wrappedValue = .diff
        return .handled
    }

    private var totals: String {
        let count = changes.files.count
        return "\(count) \(count == 1 ? "file" : "files") +\(changes.insertions) −\(changes.deletions)"
    }
}

struct ChangeRows: View {
    let nodes: [ChangeTreeNode]
    @ObservedObject var model: ChangesInspectorModel
    var listFocused = true

    var body: some View {
        ForEach(nodes) { node in
            if let children = node.children {
                DisclosureGroup(isExpanded: model.isExpanded(node.id)) {
                    ChangeRows(nodes: children, model: model, listFocused: listFocused)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(node.name).lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 6)
                        Text("\(node.fileCount)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            } else if let file = node.file {
                ChangedFileRow(file: file, name: node.name)
                    .tag(file.path)
                    // With the focus in the diff the list's own highlight turns grey; this keeps it clearly there.
                    .listRowBackground(model.selection == file.path && !listFocused
                                       ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor) : nil)
                    .contextMenu { ChangedFileMenu(file: file, root: model.changes?.root) }
            }
        }
    }
}

struct ChangedFileRow: View {
    let file: ChangedFile
    let name: String

    var body: some View {
        HStack(spacing: 6) {
            Text(file.status.letter)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .foregroundStyle(ChangeColors.status(file.status))
                .frame(width: 14)
                .help(file.status.title)
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if file.isBinary {
                Text("binary").font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 4) {
                    if let added = file.insertions, added > 0 {
                        Text("+\(added)").foregroundStyle(ChangeColors.addition)
                    }
                    if let removed = file.deletions, removed > 0 {
                        Text("−\(removed)").foregroundStyle(ChangeColors.deletion)
                    }
                }
                .font(.callout.monospacedDigit())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(file.status.title), \(file.path), \(file.insertions ?? 0) added, \(file.deletions ?? 0) removed")
    }
}

struct ChangedFileMenu: View {
    let file: ChangedFile
    let root: String?

    var body: some View {
        Button("Reveal in Finder") {
            guard let root else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root).appendingPathComponent(file.path)])
        }
        .disabled(root == nil || file.status == .deleted)
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(file.path, forType: .string)
        }
        Button("Copy Full Path") {
            guard let root else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString((root as NSString).appendingPathComponent(file.path), forType: .string)
        }
        .disabled(root == nil)
    }
}

enum ChangeColors {
    static let addition = Color(nsColor: .systemGreen)
    static let deletion = Color(nsColor: .systemOrange)

    static func status(_ status: ChangeStatus) -> Color {
        switch status {
        case .added, .untracked: Color(nsColor: .systemGreen)
        case .modified, .typeChanged: Color(nsColor: .systemBlue)
        case .deleted: Color(nsColor: .systemOrange)
        case .renamed, .copied: Color(nsColor: .systemPurple)
        case .conflicted: Color(nsColor: .systemRed)
        }
    }
}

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
    private let checkout: ChangesCheckout?
    private let base: String?
    private let pullRequest: ChangesPullRequest?
    private let openPullRequest: ((ChangesPullRequest) -> Void)?
    private let refreshToken: Int
    @Environment(\.appearsActive) private var appearsActive
    @State private var quickLook = ChangeQuickLook()
    @State private var lightbox = CommitLightbox()
    @State private var anchor = ChangesPaneAnchor()

    /// The checkout at `folder`, read with git on this Mac.
    /// - Parameters:
    ///   - base: the branch to measure from; the default branch's remote copy when nil.
    ///   - refreshToken: change it to read again, such as each time the agent ends a turn.
    ///   - pullRequest: the branch's pull request when the host knows one.
    ///   - openPullRequest: what choosing the pull request does. Nil shows it without a button.
    public init(folder: String, base: String? = nil, refreshToken: Int = 0, pullRequest: ChangesPullRequest? = nil,
                openPullRequest: ((ChangesPullRequest) -> Void)? = nil) {
        self.init(checkout: .thisMac(folder: folder), base: base, refreshToken: refreshToken, pullRequest: pullRequest,
                  openPullRequest: openPullRequest)
    }

    /// A checkout on this Mac or on another one. A checkout on another Mac is
    /// read over ssh, never from this Mac's disk, and is read again when the
    /// window comes forward and on a slow timer while it is shown.
    public init(checkout: ChangesCheckout, base: String? = nil, refreshToken: Int = 0, pullRequest: ChangesPullRequest? = nil,
                openPullRequest: ((ChangesPullRequest) -> Void)? = nil) {
        _model = StateObject(wrappedValue: ChangesInspectorModel(source: checkout.source(base: base)))
        self.checkout = checkout
        self.base = base
        self.refreshToken = refreshToken
        self.pullRequest = pullRequest
        self.openPullRequest = openPullRequest
    }

    /// Any source, such as a fixture drawn without a repository.
    public init(model: ChangesInspectorModel, pullRequest: ChangesPullRequest? = nil,
                openPullRequest: ((ChangesPullRequest) -> Void)? = nil) {
        _model = StateObject(wrappedValue: model)
        self.checkout = nil
        self.base = nil
        self.refreshToken = 0
        self.pullRequest = pullRequest
        self.openPullRequest = openPullRequest
    }

    public var body: some View {
        VStack(spacing: 0) {
            ChangesHeader(changes: model.changes, place: model.place, pullRequest: pullRequest, open: openPullRequest)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        // Any width the column is given, down to a narrow one: rows truncate
        // and controls fall back, and nothing is drawn outside the column.
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.setActive(appearsActive); model.start() }
        .onDisappear { quickLook.close(animated: false); lightbox.close(animated: false); model.stop() }
        .environment(\.changeQuickLook, ChangeQuickLookAction { quickLook.toggle(model, from: anchor) } isShowing: { quickLook.isShowing })
        .environment(\.openCommit, OpenCommitAction { commit, all in
            lightbox.show(commit, of: all, source: model.source, over: anchor.window)
        })
        .onChange(of: appearsActive) { _, active in model.setActive(active) }
        .onChange(of: checkout) { _, new in
            if let new { model.use(new.source(base: base)) }
        }
        .onChange(of: refreshToken) { _, _ in model.refresh(force: true) }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if case .remote(let host) = model.place {
                    Text("Reading from \(host)\u{2026}").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notRepository:
            ContentUnavailableView("Not a Git Repository", systemImage: "folder.badge.questionmark",
                                   description: Text("This folder is not in a repository, so there are no changes to show."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Changes Unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.retry() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unreachable(let host, let detail):
            ContentUnavailableView {
                Label("Can\u{2019}t Reach \(host)", systemImage: "network.slash")
            } description: {
                Text("It may be asleep or off the network.")
                    + (detail.isEmpty ? Text("") : Text("\n\(detail)").font(.caption))
            } actions: {
                Button("Try Again") { model.retry() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let changes):
            if Self.isQuiet(changes) {
                // The same two panes as a checkout with changes: the calm state
                // above, with the scope switch kept, and the commits below.
                if changes.recentCommits.isEmpty {
                    quiet(changes)
                } else {
                    ResizableSplit(place: anchor) { quiet(changes) } bottom: {
                        ChangeSummaryView(changes: changes)
                    }
                }
            } else {
                // One place for the diff at a time: while the Quick Look window
                // has it, the list has the whole column.
                ResizableSplit(showsBottom: !model.diffIsElsewhere, place: anchor) {
                    ChangedFilesPane(model: model, changes: changes, focus: $focus)
                } bottom: {
                    ChangeDetailPane(model: model, changes: changes, focus: $focus)
                }
                .background { if model.diffIsElsewhere { windowShortcuts } }
                .onChange(of: model.diffIsElsewhere) { _, elsewhere in
                    if elsewhere, focus == .diff { focus = .list }
                }
            }
        }
    }

    /// The keys the diff pane's buttons answer, kept while the pane is away.
    private var windowShortcuts: some View {
        VStack {
            Button("Close Quick Look") { quickLook.close() }.keyboardShortcut("y", modifiers: .command)
            Button("Previous Change") { model.stepHunk(-1) }.keyboardShortcut(.upArrow, modifiers: [.control, .command])
            Button("Next Change") { model.stepHunk(1) }.keyboardShortcut(.downArrow, modifiers: [.control, .command])
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func quiet(_ changes: BranchChanges) -> some View {
        VStack(spacing: 0) {
            ScopeBar(model: model, totals: nil)
            Divider()
            ContentUnavailableView(changes.scope == .allChanges ? "No Changes" : "Nothing Uncommitted",
                                   systemImage: "checkmark.circle",
                                   description: Text(Self.quietText(changes)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Nothing changed and, for All Changes, nothing committed on the branch either.
    static func isQuiet(_ changes: BranchChanges) -> Bool {
        changes.files.isEmpty && changes.omittedNewFiles == 0 && (changes.scope == .uncommitted || changes.commits.isEmpty)
    }

    static func quietText(_ changes: BranchChanges) -> String {
        if changes.scope == .uncommitted { return "Everything here is committed." }
        let subject = changes.branch == nil ? "This checkout" : "This branch"
        guard let base = changes.base else { return "\(subject) has no changes." }
        if changes.behind > 0 {
            let newer = changes.behind == 1 ? "1 newer commit" : "\(changes.behind) newer commits"
            return "\(subject) adds nothing to \(base), which has \(newer)."
        }
        return "\(subject) matches \(base)."
    }
}

/// Repo and worktree, the branch with its base and distance from it, the
/// pull request, and the Mac when it is another one. Each part gives way
/// when the column is narrow: names truncate, the base and the pull
/// request's state drop, and nothing is clipped.
struct ChangesHeader: View {
    let changes: BranchChanges?
    let place: ChangesPlace
    let pullRequest: ChangesPullRequest?
    let open: ((ChangesPullRequest) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // The widest arrangement that fits: the worktree goes first, then
            // the pull request's state, and only then does the name truncate.
            ViewThatFits(in: .horizontal) {
                titleLine(showsWorktree: true, compactPullRequest: false, truncates: false)
                titleLine(showsWorktree: false, compactPullRequest: false, truncates: false)
                titleLine(showsWorktree: false, compactPullRequest: true, truncates: false)
                titleLine(showsWorktree: false, compactPullRequest: true, truncates: true)
            }
            if let changes {
                HStack(spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        branchLine(changes, showsBase: true)
                        branchLine(changes, showsBase: false)
                    }
                    Spacer(minLength: 6)
                    if changes.ahead > 0 || changes.behind > 0 {
                        Text(distance(changes))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .help("\(changes.ahead) commits ahead of and \(changes.behind) behind \(changes.base ?? "the base")")
                    }
                }
            }
            if case .remote(let host) = place {
                Label("On \(host)", systemImage: "network")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .help("This checkout is on \(host) and is read over ssh.")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func titleLine(showsWorktree: Bool, compactPullRequest: Bool, truncates: Bool) -> some View {
        HStack(spacing: 6) {
            Group {
                if let changes {
                    Text(changes.repoName)
                } else {
                    Text("Changes")
                }
            }
            .font(.headline).lineLimit(1).truncationMode(.tail)
            .fixedSize(horizontal: !truncates, vertical: false)
            .help(changes?.root ?? "")
            if showsWorktree, let worktree = changes?.worktreeName {
                Label(worktree, systemImage: "square.stack.3d.up")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    .fixedSize()
                    .help("Worktree \(worktree)")
            }
            Spacer(minLength: 6)
            if let pullRequest { pullRequestView(pullRequest, compact: compactPullRequest) }
        }
    }

    private func branchLine(_ changes: BranchChanges, showsBase: Bool) -> some View {
        HStack(spacing: 4) {
            Label(changes.branch ?? "Detached at \(changes.headShort ?? "HEAD")", systemImage: "arrow.triangle.branch")
                .lineLimit(1).truncationMode(.middle)
            if showsBase, let base = changes.base, changes.branch != nil {
                Text("from \(base)").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
        }
        .font(.subheadline)
    }

    private func distance(_ changes: BranchChanges) -> String {
        [changes.ahead > 0 ? "\u{2191}\(changes.ahead)" : nil, changes.behind > 0 ? "\u{2193}\(changes.behind)" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    @ViewBuilder
    private func pullRequestView(_ pr: ChangesPullRequest, compact: Bool) -> some View {
        let label = HStack(spacing: 4) {
            if !compact { Image(systemName: "arrow.triangle.pull") }
            Text(verbatim: "#\(pr.number)").monospacedDigit()
            if !compact { Text(Self.stateText(pr)).foregroundStyle(.secondary) }
            if let checks = pr.checks {
                Image(systemName: checks.symbol).foregroundStyle(checks.tint).help("Checks \(checks.rawValue)")
            }
        }
        .font(.subheadline)
        .fixedSize()
        if let open {
            Button { open(pr) } label: { label }
                .buttonStyle(.plain)
                .help(Text(verbatim: "Open pull request #\(pr.number), \(Self.stateText(pr).lowercased())"))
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

/// The scope switch, with the totals beside it when there is room. Narrower,
/// the totals go (the summary below repeats them), and narrower still the
/// switch becomes a pop-up menu, so it is always reachable.
struct ScopeBar: View {
    @ObservedObject var model: ChangesInspectorModel
    let totals: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                segmented
                Spacer(minLength: 8)
                if let totals {
                    Text(totals).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
            HStack {
                segmented
                Spacer(minLength: 0)
            }
            HStack {
                Picker("Show", selection: $model.scope) {
                    ForEach(ChangeScope.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .fixedSize()
                Spacer(minLength: 0)
            }
        }
        .help("All Changes is what a pull request would carry. Uncommitted is only what is not committed yet.")
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var segmented: some View {
        Picker("Scope", selection: $model.scope) {
            ForEach(ChangeScope.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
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
    @Environment(\.changeQuickLook) private var quickLook

    var body: some View {
        VStack(spacing: 0) {
            ScopeBar(model: model, totals: totals)
            Divider()
            if changes.files.isEmpty {
                // Commits that add up to no change in any file: the commits show below.
                Text(changes.omittedNewFiles > 0 ? "\(changes.omittedNewFiles) new files not shown"
                                                  : "The commits below change no files overall.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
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
                .onKeyPress(.space, phases: .down) { _ in
                    guard model.selection != nil else { return .ignored }
                    quickLook?()
                    return .handled
                }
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Return: into the diff of the chosen file, where the arrows scroll it.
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
    @Environment(\.changeQuickLook) private var quickLook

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
                        Text("\(node.fileCount)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                    }
                }
            } else if let file = node.file {
                ChangedFileRow(file: file, name: node.name)
                    .tag(file.path)
                    // With the focus in the diff the list's own highlight turns grey; this keeps it clearly there.
                    .listRowBackground(model.selection == file.path && !listFocused
                                       ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor) : nil)
                    .contextMenu {
                        Button("Quick Look") {
                            let showing = quickLook?.isShowing ?? false
                            model.selection = file.path
                            if !showing { quickLook?() }
                        }
                        Divider()
                        ChangedFileMenu(file: file, root: model.changes?.root, isRemote: model.place.isRemote)
                    }
            }
        }
    }
}

struct ChangedFileRow: View {
    let file: ChangedFile
    let name: String
    /// The row is on the solid selection colour, where only white text reads.
    @Environment(\.backgroundProminence) private var prominence

    private func color(_ color: Color) -> AnyShapeStyle {
        prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(color)
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(file.status.letter)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .foregroundStyle(color(ChangeColors.status(file.status)))
                .frame(width: 14)
                .help(file.status.title)
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if file.isBinary {
                Text("binary").font(.callout).foregroundStyle(.secondary).fixedSize()
            } else {
                HStack(spacing: 4) {
                    if let added = file.insertions, added > 0 {
                        Text("+\(added)").foregroundStyle(color(ChangeColors.addition))
                    }
                    if let removed = file.deletions, removed > 0 {
                        Text("−\(removed)").foregroundStyle(color(ChangeColors.deletion))
                    }
                }
                .font(.callout.monospacedDigit())
                .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(file.status.title), \(file.path), \(file.insertions ?? 0) added, \(file.deletions ?? 0) removed")
    }
}

struct ChangedFileMenu: View {
    let file: ChangedFile
    let root: String?
    /// A file on another Mac: the same path here would be a different file.
    var isRemote = false

    var body: some View {
        Button("Reveal in Finder") {
            guard let root, !isRemote else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root).appendingPathComponent(file.path)])
        }
        .disabled(root == nil || file.status == .deleted || isRemote)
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
    static let deletion = DiffColors.removedText

    static func status(_ status: ChangeStatus) -> Color {
        switch status {
        case .added, .untracked: Color(nsColor: .systemGreen)
        case .modified, .typeChanged: Color(nsColor: .systemBlue)
        case .deleted: DiffColors.removedGutter
        case .renamed, .copied: Color(nsColor: .systemPurple)
        case .conflicted: DiffColors.conflicted
        }
    }
}

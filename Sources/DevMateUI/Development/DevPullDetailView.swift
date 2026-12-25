import DevMateCore
import DevMateGit
import SwiftUI

/// One pull request on one page: what it is and where it goes, the day-to-day
/// actions, then its description, checks, conversation, the host's activity,
/// commits and changes. Every action that changes it asks first or takes its
/// text in a sheet. Azure DevOps words merging and closing as Complete and
/// Abandon, so the buttons do too.
struct DevPullDetailView: View {
    private enum Pending: Identifiable {
        case approve, ready, draft, close, merge(DevMergeMethod)

        var id: String {
            switch self {
            case .approve: "approve"
            case .ready: "ready"
            case .draft: "draft"
            case .close: "close"
            case .merge(let method): "merge-\(method.rawValue)"
            }
        }
    }

    private enum Composer: String, Identifiable {
        case comment = "Comment", requestChanges = "Request Changes"
        var id: String { rawValue }
    }

    @ObservedObject var model: DevelopmentModel
    let pull: DevPullRequest

    @AppStorage("devmate.development.mergeMethod") private var mergeName = DevMergeMethod.squash.rawValue
    @AppStorage("devmate.development.pullActivityShown") private var activityShown = false
    @AppStorage(DiffLayout.storageKey) private var layout: DiffLayout = .split
    @State private var detail: DevPullDetail?
    @State private var patch = DiffPatch()
    @State private var problem: String?
    @State private var pending: Pending?
    @State private var composer: Composer?
    @State private var isRunning = false
    /// Which action is running, for its button's spinner.
    @State private var running: String?
    /// Comments beside the commits once the page is wide enough for both.
    @State private var isWide = false

    private var mergeMethod: DevMergeMethod { DevMergeMethod(rawValue: mergeName) ?? .squash }
    private var isAzure: Bool { host == .azureDevOps }
    private var mergeWord: String { isAzure ? "Complete" : "Merge" }
    private var closeWord: String { isAzure ? "Abandon" : "Close" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            actions
                .popover(item: $composer, arrowEdge: .bottom) { kind in
                    DevPullComposer(title: kind.rawValue,
                                    hint: kind == .requestChanges ? "Sent as a review requesting changes."
                                        : "Markdown is rendered by the provider.",
                                    close: { composer = nil }) { text in
                        Task {
                            if kind == .comment {
                                await run(.comment(text), marker: "comment")
                            } else if let detail {
                                await run(.requestChanges(text, headSHA: detail.headSHA, baseRef: detail.baseRef, baseSHA: detail.baseSHA),
                                          marker: "changes")
                            }
                        }
                    }
                }
            Divider()
            content
        }
        .task { await reload() }
        .confirmationDialog(pending.map { "\(title(for: $0)) #\(pull.number)?" } ?? "", isPresented: pendingPresented,
                            titleVisibility: .visible, presenting: pending) { item in
            Button(title(for: item), role: isDestructive(item) ? .destructive : nil) { confirm(item) }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { item in
            Text(message(for: item))
        }
    }

    private var pendingPresented: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    // MARK: Header and actions

    private var header: some View {
        HStack(spacing: 10) {
            DevHostIcon(host, size: 16)
                .foregroundStyle(host.chipTint)
                .help(host.chipTitle)
                .accessibilityLabel(host.chipTitle)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(pull.title).appFont(.title3, weight: .semibold).lineLimit(2).textSelection(.enabled)
                    if pull.isDraft { DevPullTag(text: "Draft", color: .secondary) }
                    if model.isMine(pull) { DevPullTag(text: "Mine", color: .accentColor) }
                    if pull.hasConflicts && pull.state.isOpen { DevPullTag(text: "Conflicts", color: .orange) }
                    if !pull.state.isOpen && pull.state != .draft {
                        DevPullTag(text: pull.state == .merged ? "Merged" : "Closed", color: pull.state == .merged ? .purple : .secondary)
                    }
                }
                HStack(spacing: 6) {
                    Text("\(pull.repo) \(pull.reference)").appFont(.caption, design: .monospaced)
                    Image(systemName: "arrow.triangle.branch").imageScale(.small)
                    Text("\(pull.headBranch ?? "?") \u{2192} \(detail?.baseRef ?? pull.baseBranch ?? "?")")
                        .appFont(.caption, design: .monospaced)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("·")
                    Text(pull.author ?? "unknown").appFont(.caption)
                }
                .foregroundStyle(.secondary)
                .help(detail.map { "Head \($0.headSHA.prefix(8)), compared with \($0.baseRef) at \($0.baseSHA.prefix(8))" } ?? "")
            }
            Spacer(minLength: 4)
            reviewerBubbles
            HStack(spacing: 3) {
                Image(systemName: "bubble.left").appFont(fixed: 10)
                Text("\(commentCount)").appFont(.caption).monospacedDigit()
            }
            .foregroundStyle(commentCount > 0 ? .secondary : .tertiary)
            .help("\(commentCount) \(commentCount == 1 ? "comment" : "comments")")
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(commentCount) comments")
            if pull.updatedAt != nil || pull.createdAt != nil {
                Text(DevPullAge.label(for: pull)).appFont(.caption).foregroundStyle(.secondary).fixedSize()
            }
            DevAgentButton(context: model.agentContext(pull), send: model.slots.sendToAgent)
            Button { DevWeb.copy("\(pull.title)\n\(pull.url)") } label: { Label("Copy Title and Link", systemImage: "doc.on.doc") }
                .help("Copy title and link")
            Button { DevWeb.open(pull.url) } label: { Label("Open in Browser", systemImage: "globe") }
                .help("Open in browser")
            Button { DevWeb.copy(pull.url) } label: { Label("Copy Link", systemImage: "link") }
                .help("Copy link")
            Menu {
                DevPullMenuItems(model: model, pull: pull)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Open, check out or copy")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(14)
    }

    /// The host of the pull request's repository.
    private var host: RepoProviderKind { model.host(ofRepo: pull.repoID) }

    private var commentCount: Int {
        detail.map { PullActivity.conversation($0.comments).count } ?? pull.commentCount
    }

    /// Up to four reviewers as initials coloured by vote, then how many more.
    @ViewBuilder
    private var reviewerBubbles: some View {
        DevReviewerBubbles(reviewers: pull.reviewerDetails, limit: 4)
    }

    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "-" || $0 == "_" })
        let letters = words.count > 1 ? words.prefix(2).compactMap(\.first) : Array(name.prefix(2))
        return String(letters).uppercased()
    }

    /// The checks on the left; Approve, Request changes, Comment and the
    /// draft switch, then merging and closing, on the right.
    private var actions: some View {
        HStack(spacing: 6) {
            checksSummary
            Spacer(minLength: 4)
            DevVerbButton(title: "Approve", systemImage: "checkmark.circle", tint: .green, isRunning: running == "approve") {
                pending = .approve
            }
            .disabled(detail == nil)
            .help(isAzure ? "Vote Approved on exactly the commit shown here" : "Approve exactly the commit shown here")
            DevVerbButton(title: "Request changes", systemImage: "arrow.uturn.backward.circle", tint: .orange,
                          isRunning: running == "changes") { composer = .requestChanges }
                .disabled(detail == nil)
                .help(isAzure ? "Vote Waiting for author" : "Submit a request-changes review")
            DevVerbButton(title: "Comment", systemImage: "bubble.left", tint: .accentColor, isRunning: running == "comment") {
                composer = .comment
            }
            .help("Add a comment to the conversation")
            DevVerbButton(title: pull.isDraft ? "Mark ready" : "Convert to draft",
                          systemImage: pull.isDraft ? "eye" : "pencil.line", tint: .accentColor,
                          isRunning: running == "draft") { pending = pull.isDraft ? .ready : .draft }
                .help(pull.isDraft ? "Take the pull request out of draft" : "Put the pull request back into draft")
            Divider().frame(height: 16)
            if isAzure {
                DevVerbButton(title: "Complete", systemImage: "checkmark", tint: .green, isRunning: running == "merge") {
                    pending = .merge(mergeMethod)
                }
                .disabled(pull.isDraft || detail == nil)
                .help(detail == nil ? "Waiting to read the pull request"
                      : "Complete exactly the commit shown here into \(detail?.baseRef ?? pull.baseBranch ?? "its base") (\(mergeMethod.rawValue))")
                .contextMenu { mergeMethodItems }
            } else {
                HStack(spacing: 0) {
                    DevVerbButton(title: "Merge", systemImage: "arrow.triangle.merge", tint: .green, isRunning: running == "merge") {
                        pending = .merge(mergeMethod)
                    }
                    .disabled(pull.isDraft || detail == nil)
                    .help(detail == nil ? "Waiting to read the pull request"
                          : "Merge exactly the commit shown here (\(mergeMethod.rawValue))")
                    Menu { mergeMethodItems } label: {
                        Image(systemName: "chevron.down").appFont(fixed: 9, weight: .bold)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 18)
                    .help("Merge method: \(mergeMethod.rawValue)")
                    .accessibilityLabel("Merge Method")
                }
            }
            DevVerbButton(title: closeWord, systemImage: "xmark", tint: .orange, isRunning: running == "close") {
                pending = .close
            }
            .help(isAzure ? "Abandon this pull request" : "Close without merging")
        }
        .disabled(isRunning || !pull.state.isOpen && pull.state != .draft)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var mergeMethodItems: some View {
        Picker("Merge Method", selection: $mergeName) {
            ForEach(model.provider(forRepo: pull.repoID).mergeMethods, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
        }
        .pickerStyle(.inline)
    }

    /// One symbol and count per check state, failing first.
    @ViewBuilder
    private var checksSummary: some View {
        let checks = pull.checks
        if checks.overall == .none {
            Text("No checks").appFont(.caption).foregroundStyle(.secondary)
        } else {
            HStack(spacing: 8) {
                if checks.failed > 0 { checkCount(checks.failed, label: "failing", overall: .failing) }
                if checks.pending > 0 { checkCount(checks.pending, label: "pending", overall: .pending) }
                if checks.passed > 0 { checkCount(checks.passed, label: "passing", overall: .passing) }
            }
            .help("\(checks.passed) passed, \(checks.failed) failed, \(checks.pending) pending, \(checks.skipped) skipped")
            .accessibilityElement(children: .combine)
        }
    }

    private func checkCount(_ count: Int, label: String, overall: DevChecks.Overall) -> some View {
        HStack(spacing: 3) {
            Image(systemName: DevChecksLabel.symbol(overall)).appFont(fixed: 10).foregroundStyle(DevChecksLabel.color(overall))
            Text("\(count) \(label)").appFont(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    // MARK: Page

    @ViewBuilder
    private var content: some View {
        if let detail {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    section("Description") {
                        DevMarkdown(content: detail.body, provider: model.provider(forRepo: pull.repoID))
                        model.slots.pullDetail(pull)
                    }
                    if !detail.checks.isEmpty { checksList(detail.checks) }
                    if isWide {
                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading, spacing: 18) {
                                conversation(detail)
                                activity(detail)
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            commits(detail).frame(maxWidth: .infinity, alignment: .topLeading)
                            model.slots.pullDetailSidebar(pull).frame(maxWidth: 280, alignment: .topLeading)
                        }
                    } else {
                        conversation(detail)
                        activity(detail)
                        commits(detail)
                    }
                    changesHeader(detail)
                    if !detail.diffIsWithheld {
                        ForEach(patch.files) { file in DevPullDiffFile(file: file, layout: layout) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            .onGeometryChange(for: Bool.self, of: { $0.size.width >= 900 }) { isWide = $0 }
        } else if let problem {
            ContentUnavailableView {
                Label("Could Not Read It", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { Task { await reload() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView("Reading the pull request…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func section<Content: View>(_ title: String, count: Int? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(title, count: count)
            content()
        }
    }

    private func sectionTitle(_ title: String, count: Int?) -> some View {
        HStack(spacing: 6) {
            Text(title).appFont(.headline)
            if let count { Text("\(count)").appFont(.headline).monospacedDigit().foregroundStyle(.secondary) }
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func checksList(_ checks: [DevPullCheck]) -> some View {
        section("Checks", count: checks.count) {
            ForEach(checks) { check in
                HStack(spacing: 6) {
                    Image(systemName: Self.symbol(check.state)).foregroundStyle(Self.color(check.state))
                        .frame(width: 16)
                    Text(check.name).appFont(.callout).textSelection(.enabled)
                    if check.isRequired { DevPullTag(text: "Required", color: .secondary) }
                    Spacer(minLength: 4)
                    if let url = check.detailsURL {
                        Button { DevWeb.open(url) } label: { Label("Open Details", systemImage: "arrow.up.right.square") }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Open the check's details")
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    static func symbol(_ state: DevPullCheck.State) -> String {
        switch state {
        case .success: "checkmark.circle.fill"
        case .failure: "xmark.circle.fill"
        case .pending: "clock.fill"
        case .neutral: "minus.circle.fill"
        case .skipped: "arrow.uturn.right.circle.fill"
        }
    }

    static func color(_ state: DevPullCheck.State) -> Color {
        switch state {
        case .success: .green
        case .failure: .red
        case .pending: .orange
        case .neutral, .skipped: .secondary
        }
    }

    @ViewBuilder
    private func conversation(_ detail: DevPullDetail) -> some View {
        let comments = PullActivity.conversation(detail.comments)
        section("Comments", count: comments.count) {
            if comments.isEmpty {
                Text("No comments yet.").appFont(.body).foregroundStyle(.secondary)
            }
            ForEach(Array(comments.enumerated()), id: \.element.id) { index, comment in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(comment.author).appFont(.callout, weight: .semibold)
                        Text(DevWeb.relative(comment.date)).appFont(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let url = comment.url {
                            Button("Open") { DevWeb.open(url) }.buttonStyle(.link).appFont(.caption)
                        }
                    }
                    DevMarkdown(content: comment.body, provider: model.provider(forRepo: pull.repoID), emptyText: "No text.")
                }
                .contextMenu {
                    Button("Copy Text") { DevWeb.copy(comment.body) }
                    if let url = comment.url { Button("Copy Link") { DevWeb.copy(url) } }
                }
            }
        }
    }

    /// The host's own notes, folded and out of the way: push notes are gone,
    /// and each other note shows once with how often it happened.
    @ViewBuilder
    private func activity(_ detail: DevPullDetail) -> some View {
        let entries = PullActivity.entries(detail.comments)
        if !entries.isEmpty {
            DisclosureGroup(isExpanded: $activityShown) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(entry.text).textSelection(.enabled)
                            if entry.count > 1 { Text("×\(entry.count)").monospacedDigit() }
                            Spacer(minLength: 4)
                            Text(DevWeb.relative(entry.date))
                        }
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)
            } label: {
                sectionTitle("Activity", count: entries.count)
            }
        }
    }

    private func commits(_ detail: DevPullDetail) -> some View {
        section("Commits", count: detail.commits.count) {
            if detail.commits.isEmpty {
                Text("No commits found.").appFont(.body).foregroundStyle(.secondary)
            }
            ForEach(Array(detail.commits.enumerated()), id: \.element.id) { index, commit in
                if index > 0 { Divider() }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(commit.shortSHA).appFont(.caption, design: .monospaced).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(commit.subject).appFont(.callout, weight: .medium).lineLimit(2)
                        Text("\(commit.author ?? "unknown") · \(DevWeb.relative(commit.date))")
                            .appFont(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .contextMenu {
                    Button("Open in Browser") { DevWeb.open(commit.url) }
                    Button("Copy SHA") { DevWeb.copy(commit.sha) }
                }
            }
        }
    }

    private func changesHeader(_ detail: DevPullDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                sectionTitle("Changes", count: patch.files.count)
                let added = patch.files.reduce(0) { $0 + $1.insertions }
                let removed = patch.files.reduce(0) { $0 + $1.deletions }
                if added > 0 { Text("+\(added)").appFont(.caption, design: .monospaced).foregroundStyle(.green) }
                if removed > 0 { Text("−\(removed)").appFont(.caption, design: .monospaced).foregroundStyle(DiffColors.removedText) }
                Spacer()
                Picker("Diff Layout", selection: $layout) {
                    Label("Side by Side", systemImage: "rectangle.split.2x1").tag(DiffLayout.split)
                    Label("Inline", systemImage: "rectangle.grid.1x2").tag(DiffLayout.inline)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .labelsHidden()
                .fixedSize()
                .help("Show changes side by side or inline")
            }
            if detail.truncated {
                Label("This diff is too large to show in full. Open it in the browser for the rest.",
                      systemImage: "exclamationmark.triangle")
                    .appFont(.caption).foregroundStyle(.orange)
            }
            if detail.withheldFiles > 0 {
                Label("\(detail.withheldFiles) \(detail.withheldFiles == 1 ? "file" : "files") withheld by this app.",
                      systemImage: "eye.slash")
                    .appFont(.caption).foregroundStyle(.secondary)
            }
            if detail.diffIsWithheld {
                Label("This app withholds some paths and could not read every file name in this diff, so none of it is shown.",
                      systemImage: "eye.slash")
                    .appFont(.caption).foregroundStyle(.secondary)
            } else if patch.files.isEmpty {
                Text("No changes to show.").appFont(.body).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Actions

    private func title(for item: Pending) -> String {
        switch item {
        case .approve: "Approve"
        case .ready: "Mark Ready"
        case .draft: "Convert to Draft"
        case .close: closeWord
        case .merge(let method):
            isAzure ? "\(method.rawValue) and Complete" : (method == .merge ? "Merge" : "\(method.rawValue) and Merge")
        }
    }

    private func isDestructive(_ item: Pending) -> Bool {
        switch item {
        case .close, .merge: return true
        default: return false
        }
    }

    private func message(for item: Pending) -> String {
        switch item {
        case .approve:
            let head = detail.map { String($0.headSHA.prefix(8)) } ?? "the commit shown"
            let base = detail?.baseRef ?? pull.baseBranch ?? "its base"
            return "Your approval is recorded for \(head) into \(base). If either has changed since, it is not sent."
        case .ready: return "Reviewers are notified that it is ready."
        case .draft: return "It goes back to draft and cannot be \(isAzure ? "completed" : "merged") until it is ready."
        case .close: return isAzure ? "It is abandoned without merging. It can be reactivated." : "It closes without merging. It can be reopened."
        case .merge:
            let head = detail.map { String($0.headSHA.prefix(8)) } ?? "the commit shown"
            return "\(pull.headBranch ?? "This branch") merges into \(detail?.baseRef ?? pull.baseBranch ?? "its base") at \(head). If the branch has moved or the base branch was changed since, the merge is refused. Branch protection and required checks still apply."
        }
    }

    private func confirm(_ item: Pending) {
        pending = nil
        Task {
            switch item {
            case .approve:
                guard let detail else { return }
                await run(.approve(headSHA: detail.headSHA, baseRef: detail.baseRef, baseSHA: detail.baseSHA), marker: "approve")
            case .ready: await run(.markReady, marker: "draft")
            case .draft: await run(.convertToDraft, marker: "draft")
            case .close: await run(.close, marker: "close")
            case .merge(let method):
                guard let detail else { return }
                await run(.merge(method, headSHA: detail.headSHA, baseRef: detail.baseRef, baseSHA: detail.baseSHA), marker: "merge")
            }
        }
    }

    private func run(_ action: DevPullAction, marker: String? = nil) async {
        isRunning = true
        running = marker
        defer {
            isRunning = false
            running = nil
        }
        do {
            try await model.perform(action, on: pull)
            await reload()
        } catch {
            model.actionError = "#\(pull.number): \(error.localizedDescription)"
        }
    }

    private func reload() async {
        do {
            let read = try await model.detail(of: pull)
            patch = read.diffIsWithheld ? DiffPatch() : await DevelopmentModel.offMain { DiffParser.parse(read.diff) }
            detail = read
            problem = nil
        } catch {
            detail = nil
            problem = error.localizedDescription
        }
    }
}

/// The text for a comment or a request for changes, in a popover off the
/// action bar the way FleetMate's is. Sending closes it at once; the action's
/// button shows it running.
private struct DevPullComposer: View {
    let title: String
    let hint: String
    let close: () -> Void
    let send: (String) -> Void
    @State private var text = ""

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).appFont(.headline)
            TextEditor(text: $text)
                .appFont(.body)
                .frame(width: 420, height: 140)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
                .accessibilityLabel(title)
            HStack {
                Text(hint).appFont(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                Button(title) {
                    let body = text
                    close()
                    send(body)
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(isEmpty)
            }
        }
        .padding(14)
    }
}

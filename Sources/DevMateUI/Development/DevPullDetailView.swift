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

    private var mergeMethod: DevMergeMethod { DevMergeMethod(rawValue: mergeName) ?? .squash }
    private var isAzure: Bool { model.provider.kind == .azureDevOps }
    private var mergeWord: String { isAzure ? "Complete" : "Merge" }
    private var closeWord: String { isAzure ? "Abandon" : "Close" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            actions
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
        .sheet(item: $composer) { kind in
            DevPullComposer(title: kind.rawValue, requiresText: true) { text in
                if kind == .comment {
                    await run(.comment(text))
                } else if let detail {
                    await run(.requestChanges(text, headSHA: detail.headSHA, baseRef: detail.baseRef))
                }
            }
        }
    }

    private var pendingPresented: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    // MARK: Header and actions

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(pull.title).appFont(.title3, weight: .semibold).lineLimit(3).textSelection(.enabled)
                Spacer(minLength: 4)
                copyButton("Copy Title and Link", systemImage: "doc.on.doc", text: "\(pull.title)\n\(pull.url)")
                copyButton("Copy Link", systemImage: "link", text: pull.url)
            }
            HStack(spacing: 4) {
                Text("\(pull.repo) #\(pull.number)")
                Text("·")
                Text(pull.author ?? "unknown")
                Text("·")
                Text(pull.headBranch ?? "?").appFont(.caption, design: .monospaced).lineLimit(1).truncationMode(.middle)
                if let branch = pull.headBranch {
                    copyButton("Copy Branch Name", systemImage: "doc.on.doc", text: branch).controlSize(.mini)
                }
                Image(systemName: "arrow.right").imageScale(.small)
                Text(detail?.baseRef ?? pull.baseBranch ?? "?").appFont(.caption, design: .monospaced).lineLimit(1)
            }
            .appFont(.caption)
            .foregroundStyle(.secondary)
            .help(detail.map { "Head \($0.headSHA.prefix(8)), compared with \($0.baseRef) at \($0.baseSHA.prefix(8))" } ?? "")
            HStack(spacing: 6) {
                DevChecksLabel(checks: pull.checks)
                DevReviewLabel(state: pull.review)
                if pull.isDraft { DevPullTag(text: "Draft", color: .secondary) }
                if pull.involves(model.viewer) { DevPullTag(text: "Mine", color: .accentColor) }
                if let reviewers = pull.reviewers, !reviewers.isEmpty {
                    Text("Reviewers: " + reviewers.joined(separator: ", "))
                        .appFont(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
        }
        .padding(12)
    }

    private func copyButton(_ title: String, systemImage: String, text: String) -> some View {
        Button { DevWeb.copy(text) } label: { Label(title, systemImage: systemImage) }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(title)
    }

    private var actions: some View {
        HStack(spacing: 6) {
            Button("Approve") { pending = .approve }
                .disabled(detail == nil)
                .help("Approve exactly the commit shown here")
            Button("Request Changes…") { composer = .requestChanges }
                .disabled(detail == nil)
            Button("Comment…") { composer = .comment }
            Button(pull.isDraft ? "Mark Ready" : "Convert to Draft") { pending = pull.isDraft ? .ready : .draft }
            Spacer(minLength: 4)
            if isRunning { ProgressView().controlSize(.small) }
            Menu(mergeWord) {
                ForEach(DevMergeMethod.allCases, id: \.self) { method in
                    Button(method.rawValue + "…") {
                        mergeName = method.rawValue
                        pending = .merge(method)
                    }
                }
            } primaryAction: {
                pending = .merge(mergeMethod)
            }
            .fixedSize()
            .disabled(pull.isDraft || detail == nil)
            .help(detail == nil ? "Waiting to read the pull request" : "\(mergeWord) exactly the commit shown here (\(mergeMethod.rawValue))")
            Button("\(closeWord)…") { pending = .close }
            Menu {
                DevPullMenuItems(model: model, pull: pull)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Open, check out or copy")
        }
        .controlSize(.small)
        .disabled(isRunning)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: Page

    @ViewBuilder
    private var content: some View {
        if let detail {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    section("Description") {
                        DevMarkdown(content: detail.body, provider: model.provider)
                        model.slots.pullDetail(pull)
                    }
                    conversation(detail)
                    activity(detail)
                    commits(detail)
                    changesHeader(detail)
                    if !detail.diffIsWithheld {
                        ForEach(patch.files) { file in DevPullDiffFile(file: file, layout: layout) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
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
                    DevMarkdown(content: comment.body, provider: model.provider, emptyText: "No text.")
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
                await run(.approve(headSHA: detail.headSHA, baseRef: detail.baseRef))
            case .ready: await run(.markReady)
            case .draft: await run(.convertToDraft)
            case .close: await run(.close)
            case .merge(let method):
                guard let detail else { return }
                await run(.merge(method, headSHA: detail.headSHA, baseRef: detail.baseRef))
            }
        }
    }

    private func run(_ action: DevPullAction) async {
        isRunning = true
        defer { isRunning = false }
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

private struct DevPullComposer: View {
    let title: String
    let requiresText: Bool
    let send: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).appFont(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 140)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.35)))
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if isSending { ProgressView().controlSize(.small) }
                Button("Send") {
                    Task {
                        isSending = true
                        await send(text)
                        isSending = false
                        dismiss()
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(isSending || (requiresText && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

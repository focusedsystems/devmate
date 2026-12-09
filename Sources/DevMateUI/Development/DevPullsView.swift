import DevMateCore
import DevMateGit
import SwiftUI

/// Open pull requests across the repositories as a source list: a filter
/// bar (the app's host switch, Mine, sort and grouping), then one row per
/// pull request naming its repository, author and branch, beside a viewer
/// for the selected one.
struct DevPullsView: View {
    @ObservedObject var model: DevelopmentModel
    /// The app's own filters, such as a host switch, leading the filter bar.
    var leadingFilters: AnyView?
    @AppStorage("devmate.development.pullsFraction") private var fraction = 0.42

    var body: some View {
        DetailSplitView(fraction: $fraction, showsDetail: model.pull != nil, minLeading: 340, minTrailing: 480) {
            VStack(spacing: 0) {
                DevPullsFilterBar(model: model, leading: leadingFilters)
                Divider()
                if !model.pulls.failedEntirely { DevSourceErrorBanner(errors: model.pulls.errors) }
                list
            }
        } trailing: {
            if let pull = model.pull { DevPullDetailView(model: model, pull: pull).id(pull.id) }
        }
        .alert(pendingTitle, isPresented: pendingPresented, presenting: model.pendingCheckout) { pending in
            Button("Check Out in a Shell Lane") { model.confirmPendingCheckout() }
            Button("Open in Browser") { DevWeb.open(pending.pull.url) }
            Button("Cancel", role: .cancel) { model.pendingCheckout = nil }
        } message: { pending in
            Text(Self.reviewMessage(pull: pending.pull, risk: pending.risk, withheld: model.repos.slots.withheld))
        }
    }

    private var pendingPresented: Binding<Bool> {
        Binding(get: { model.pendingCheckout != nil }, set: { if !$0 { model.pendingCheckout = nil } })
    }

    private var pendingTitle: String {
        model.pendingCheckout.map { "Review #\($0.pull.number) Before Checking It Out" } ?? ""
    }

    private var list: some View {
        let rows = model.visiblePulls
        return List(selection: $model.selectedPull) {
            if model.pullsGroupedByRepo {
                ForEach(model.visiblePullGroups, id: \.repoID) { group in
                    Section(isExpanded: expanded(group.repoID)) {
                        ForEach(group.pulls) { pull in row(pull, showsRepository: false) }
                    } header: {
                        groupHeader(group.repoID, name: group.repo, count: group.pulls.count)
                    }
                }
            } else {
                ForEach(rows) { pull in row(pull, showsRepository: true) }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: DevPullRequest.ID.self) { ids in
            if let pull = rows.first(where: { ids.contains($0.id) }) { DevPullMenuItems(model: model, pull: pull) }
        } primaryAction: { ids in
            if let pull = rows.first(where: { ids.contains($0.id) }) { model.openLightbox(.pull(pull)) }
        }
        .onCopyCommand {
            guard let pull = model.pull else { return [] }
            return [NSItemProvider(object: pull.url as NSString)]
        }
        .overlay { if rows.isEmpty { emptyState } }
        .overlay(alignment: .bottomTrailing) {
            DevLoadFooter(isLoading: model.pulls.isLoading, loadedAt: model.pulls.loadedAt,
                          errors: model.pulls.errors, count: "\(rows.count) open")
        }
    }

    private func row(_ pull: DevPullRequest, showsRepository: Bool) -> some View {
        DevPullRow(pull: pull, showsRepository: showsRepository, isMine: model.isMine(pull),
                   isCheckingOut: model.isCheckingOut(pull),
                   host: model.hosts.count > 1 ? model.host(ofRepo: pull.repoID) : nil)
            .tag(pull.id)
            .onDrag { NSItemProvider(object: model.agentContext(pull).text as NSString) }
    }

    private func expanded(_ repo: String) -> Binding<Bool> {
        Binding(get: { !model.collapsedPullGroups.contains(repo) },
                set: { open in
                    if open { model.collapsedPullGroups.remove(repo) } else { model.collapsedPullGroups.insert(repo) }
                })
    }

    private func groupHeader(_ repoID: String, name repo: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(repo)
            Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.togglePullGroup(repoID, all: NSEvent.modifierFlags.contains(.option))
        }
        .help("Option-click to expand or collapse every group")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(repo), \(count) pull requests")
        .contextMenu {
            Button("Expand All Groups") { model.setAllPullGroups(collapsed: false) }
            Button("Collapse All Groups") { model.setAllPullGroups(collapsed: true) }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.pulls.isLoading {
            ProgressView("Reading pull requests…")
        } else if model.pullsOnlyMine || model.pullsOnlyOthers, model.viewers.isEmpty, let problem = model.viewerProblem {
            ContentUnavailableView(model.pullsOnlyMine ? "Mine Is Unavailable" : "Others Is Unavailable",
                                   systemImage: "person.crop.circle.badge.questionmark",
                                   description: Text(problem))
        } else {
            ContentUnavailableView("No Open Pull Requests", systemImage: "arrow.triangle.pull",
                                   description: Text(model.openPullCount == 0 ? "Nothing is open." : "Nothing matches the current filters."))
        }
    }

    /// Why the pull request needs a look, naming the files.
    static func reviewMessage(pull: DevPullRequest, risk: PullRequestRisk, withheld: WithheldPaths = .none) -> String {
        func listed(_ all: [String]) -> String {
            let files = all.filter { !withheld.withholds($0) }
            let hidden = all.count - files.count
            var text = files.prefix(12).joined(separator: "\n")
            if files.count > 12 { text += "\n…and \(files.count - 12) more" }
            if hidden > 0 { text += (text.isEmpty ? "" : "\n") + "\(hidden) withheld by this app" }
            return text
        }
        var parts: [String] = []
        if !risk.isTrustedAuthor {
            let role = risk.authorAssociation.isEmpty ? "unknown" : risk.authorAssociation.lowercased()
            parts.append("\(pull.author ?? "Its author") is not an owner, member or collaborator of \(pull.repo) (\(role)).")
        }
        if risk.isFromFork {
            parts.append("Its branch is in another repository, so someone other than its author may control it.")
        }
        if !risk.targetsDefaultBranch {
            let base = risk.baseBranch.isEmpty ? "an unknown branch" : risk.baseBranch
            parts.append("It merges into \(base), not the default branch, so its file list leaves out what that branch already changes.")
        }
        if !risk.sensitiveFiles.isEmpty {
            parts.append("It changes files that configure agents or hooks:\n\(listed(risk.sensitiveFiles))")
        }
        if !risk.symlinks.isEmpty {
            parts.append("It adds or changes symbolic links:\n\(listed(risk.symlinks))")
        }
        if !risk.filesComplete {
            parts.append("The host could not list every file it changes, so others may configure agents or hooks.")
        }
        parts.append("An agent started in this checkout would run with those changes. The lane opens as a shell, with no agent started.")
        return parts.joined(separator: "\n\n")
    }
}

/// The bar over the pull request list: the app's filters, Mine, the sort
/// and grouping menu, and how many show.
struct DevPullsFilterBar: View {
    @ObservedObject var model: DevelopmentModel
    var leading: AnyView?

    var body: some View {
        HStack(spacing: 6) {
            if let leading { leading }
            DevHostChips(model: model) { model.pullCount(host: $0) }
            DevFilterChip(title: "Mine", count: model.viewers.isEmpty ? nil : model.minePullCount,
                          tint: .accentColor, isOn: model.pullsOnlyMine) {
                model.pullsOnlyMine.toggle()
            }
            .help("Only pull requests I opened or am asked to review")
            DevFilterChip(title: "Others", count: model.viewers.isEmpty ? nil : model.othersPullCount,
                          tint: .accentColor, isOn: model.pullsOnlyOthers) {
                model.pullsOnlyOthers.toggle()
            }
            .help("Only pull requests someone else opened")
            DevRepoFilterMenu(selection: $model.repoFilter, entries: model.repoEntries(model.pulls.value.map(\.repoID)),
                              hosts: model.hosts)
            sortMenu
            Spacer(minLength: 0)
            Text("\(model.visiblePulls.count) open")
                .appFont(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $model.pullsOldestFirst) {
                Text("Recently Modified").tag(false)
                Text("Least Recently Modified").tag(true)
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("Group by Repository", isOn: $model.pullsGroupedByRepo)
            if model.pullsGroupedByRepo {
                Divider()
                Button("Expand All Groups") { model.setAllPullGroups(collapsed: false) }
                Button("Collapse All Groups") { model.setAllPullGroups(collapsed: true) }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .labelStyle(.iconOnly)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sorted by \(model.pullsOldestFirst ? "least" : "most") recently modified\(model.pullsGroupedByRepo ? ", grouped by repository" : "")")
    }
}

/// A filter toggle in a list's filter bar: a title, an optional count, filled
/// with its tint while on. Every DevMate list and the apps around it use this
/// one, so the filters look the same everywhere.
public struct DevFilterChip: View {
    let title: String
    let count: Int?
    let tint: Color
    let isOn: Bool
    let host: RepoProviderKind?
    let action: () -> Void

    public init(title: String, count: Int? = nil, tint: Color = .accentColor, host: RepoProviderKind? = nil,
                isOn: Bool, action: @escaping () -> Void) {
        self.host = host
        self.title = title
        self.count = count
        self.tint = tint
        self.isOn = isOn
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let host { DevHostIcon(host, size: 10) }
                Text(title).appFont(.caption, weight: .medium)
                if let count {
                    Text("\(count)")
                        .appFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(isOn ? Color.white.opacity(0.75) : Color.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isOn ? tint : Color.secondary.opacity(0.1), in: Capsule())
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .overlay(Capsule().strokeBorder(isOn ? Color.clear : tint.opacity(0.35), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .lineLimit(1)
        .fixedSize()
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityValue(count.map { "\($0)" } ?? "")
    }
}

/// One pull request in the list: its title with Draft and Mine marks, then
/// its number, repository, author and branch, with checks, review and when
/// it last changed.
struct DevPullRow: View {
    let pull: DevPullRequest
    let showsRepository: Bool
    let isMine: Bool
    let isCheckingOut: Bool
    /// The row's host, shown as its logo when the list mixes hosts.
    var host: RepoProviderKind? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                DevChecksIcon(checks: pull.checks)
                Text(pull.title).appFont(.body, weight: .medium).lineLimit(2).help(pull.title)
                Spacer(minLength: 4)
                if isCheckingOut { ProgressView().controlSize(.small) }
                if pull.commentCount > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "bubble.left").appFont(fixed: 9)
                        Text("\(pull.commentCount)").monospacedDigit()
                    }
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .help("\(pull.commentCount) \(pull.commentCount == 1 ? "comment" : "comments")")
                }
                Text(DevPullAge.label(for: pull))
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            HStack(spacing: 4) {
                if let host {
                    DevHostIcon(host, size: 11)
                        .foregroundStyle(host.chipTint)
                        .help(host.chipTitle)
                }
                Text(pull.reference).monospacedDigit()
                if showsRepository {
                    Text("·")
                    Text(pull.repo).lineLimit(1)
                }
                if let author = pull.author {
                    Text("·")
                    Text(author).lineLimit(1)
                }
                if let branch = pull.headBranch {
                    Text("·")
                    Text(branch).appFont(.caption, design: .monospaced).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                DevReviewerBubbles(reviewers: pull.reviewerDetails, limit: 3)
                if pull.hasConflicts && pull.state.isOpen { DevPullTag(text: "Conflicts", color: .orange) }
                if pull.isDraft { DevPullTag(text: "Draft", color: .secondary) }
                if pull.relations.contains(.createdByMe) { DevPullTag(text: "Mine", color: .accentColor) }
                else if pull.relations.contains(.reviewRequested) { DevPullTag(text: "Review", color: .purple) }
                else if isMine { DevPullTag(text: "Mine", color: .accentColor) }
                if pull.review != .none { DevPullTag(text: pull.review.shortTitle, color: pull.review.color) }
            }
            .appFont(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

extension DevReviewVote {
    var title: String {
        switch self {
        case .approved: "Approved"
        case .approvedWithSuggestions: "Approved with suggestions"
        case .waitingForAuthor: "Waiting for author"
        case .rejected: "Rejected"
        case .noVote: "No vote"
        }
    }
}

/// How old a pull request is: when it last changed, or when it was opened
/// if the host gives nothing later.
enum DevPullAge {
    static func label(for pull: DevPullRequest) -> String {
        if pull.wasUpdatedAfterCreation { return "Updated " + DevWeb.relative(pull.updatedAt) }
        if let created = pull.createdAt { return "Created " + DevWeb.relative(created) }
        return DevWeb.relative(pull.updatedAt)
    }
}

/// Up to `limit` reviewers as initials, coloured by their vote, then how many
/// more.
struct DevReviewerBubbles: View {
    let reviewers: [DevReviewer]
    var limit = 4

    var body: some View {
        let shown = Array(reviewers.prefix(limit))
        if !shown.isEmpty {
            HStack(spacing: -4) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, reviewer in
                    Text(reviewer.initials)
                        .appFont(fixed: 8, weight: .semibold)
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Self.color(reviewer.vote)))
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .help("\(reviewer.name), \(reviewer.vote.title)")
                }
                if reviewers.count > shown.count {
                    Text("+\(reviewers.count - shown.count)")
                        .appFont(fixed: 8, weight: .semibold)
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.secondary.opacity(0.2)))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reviewers: " + reviewers.map { "\($0.name), \($0.vote.title)" }.joined(separator: "; "))
        }
    }

    static func color(_ vote: DevReviewVote) -> Color {
        if vote.isApproval { return .green }
        if vote.isChangeRequest { return .orange }
        return .gray
    }
}

/// A small coloured word in a row, such as Draft or Mine.
struct DevPullTag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .appFont(fixed: 10, weight: .medium)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(color)
            .fixedSize()
    }
}

/// The commands for one pull request, shared by the list's context menu and
/// the viewer's More menu.
struct DevPullMenuItems: View {
    @ObservedObject var model: DevelopmentModel
    let pull: DevPullRequest

    var body: some View {
        Button("Open in Lightbox") { model.openLightbox(.pull(pull)) }
        Button("Open in Browser") { DevWeb.open(pull.url) }
        Button("Check Out in Lane") { model.checkOutInLane(pull) }
            .disabled(model.isCheckingOut(pull))
        Divider()
        Button("Copy Link") { DevWeb.copy(pull.url) }
        Button("Copy Title and Link") { DevWeb.copy("\(pull.title)\n\(pull.url)") }
        Button("Copy Number (#\(pull.number))") { DevWeb.copy("\(pull.number)") }
        Button("Copy Branch Name") { DevWeb.copy(pull.headBranch ?? "") }
            .disabled(pull.headBranch == nil)
        DevAgentMenuItems(model.agentContext(pull), send: model.slots.sendToAgent)
    }
}

extension DevReviewState {
    /// The word a row's tag shows.
    var shortTitle: String {
        switch self {
        case .approved: "Approved"
        case .changesRequested: "Changes"
        case .required: "Review"
        case .none: ""
        }
    }

    var color: Color {
        switch self {
        case .approved: .green
        case .changesRequested: DiffColors.removedText
        case .required: .orange
        case .none: .secondary
        }
    }
}

/// The checks' overall state as one symbol, for a row.
struct DevChecksIcon: View {
    let checks: DevChecks

    var body: some View {
        Image(systemName: DevChecksLabel.symbol(checks.overall))
            .foregroundStyle(DevChecksLabel.color(checks.overall))
            .appFont(.caption)
            .help("\(checks.passed) passed, \(checks.failed) failed, \(checks.pending) pending, \(checks.skipped) skipped")
            .accessibilityLabel("Checks: \(DevChecksLabel.text(checks))")
    }
}

struct DevChecksLabel: View {
    let checks: DevChecks

    var body: some View {
        Label {
            Text(Self.text(checks)).appFont(.body)
        } icon: {
            Image(systemName: Self.symbol(checks.overall)).foregroundStyle(Self.color(checks.overall))
        }
        .help("\(checks.passed) passed, \(checks.failed) failed, \(checks.pending) pending, \(checks.skipped) skipped")
    }

    static func text(_ checks: DevChecks) -> String {
        switch checks.overall {
        case .none: return "No checks"
        case .passing: return "\(checks.passed) passed"
        case .failing: return "\(checks.failed) failed"
        case .pending: return "\(checks.pending) pending"
        }
    }

    static func symbol(_ overall: DevChecks.Overall) -> String {
        switch overall {
        case .none: return "minus.circle"
        case .passing: return "checkmark.circle.fill"
        case .failing: return "xmark.circle.fill"
        case .pending: return "circle.dotted.circle"
        }
    }

    static func color(_ overall: DevChecks.Overall) -> Color {
        switch overall {
        case .none: return .secondary
        case .passing: return .green
        case .failing: return DiffColors.removedText
        case .pending: return .orange
        }
    }
}

struct DevReviewLabel: View {
    let state: DevReviewState

    var body: some View {
        Text(state.rawValue).appFont(.body).foregroundStyle(state.color)
    }
}

public extension RepoProviderKind {
    /// The host's name in a filter chip.
    var chipTitle: String {
        switch self {
        case .github: "GitHub"
        case .azureDevOps: "DevOps"
        case .local: "Local"
        }
    }

    /// The host's colour in a filter chip, the same in every app.
    var chipTint: Color {
        switch self {
        case .github: Color(red: 0.45, green: 0.36, blue: 0.78)
        case .azureDevOps: Color(red: 0.0, green: 0.47, blue: 0.83)
        case .local: .secondary
        }
    }
}

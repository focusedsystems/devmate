import DevMateCore
import DevMateGit
import SwiftUI

/// Recent commits on each repository's default branch, under their
/// repository with its host's colour and count, the first few showing and
/// the rest a click away, beside the selected commit's message and changes.
struct DevCommitsView: View {
    @ObservedObject var model: DevelopmentModel
    @AppStorage("devmate.development.commitsDetailShare") private var fraction = 0.0
    @State private var expanded: Set<String> = []

    /// How many commits a repository shows before "Show all".
    static let shownPerRepo = 3

    var body: some View {
        DetailSplitView(fraction: $fraction, showsDetail: true, minLeading: 340, minTrailing: 480) {
            VStack(spacing: 0) {
                filterBar
                Divider()
                if !model.commits.failedEntirely { DevSourceErrorBanner(errors: model.commits.errors) }
                list
            }
        } trailing: {
            if let commit = model.commit {
                DevCommitDetailView(model: model, commit: commit).id(commit.id)
            } else {
                DevNothingSelected(title: "No Commit Selected", systemImage: "point.3.connected.trianglepath.dotted",
                                   detail: "Choose a commit to see its message and changes.")
            }
        }
    }

    /// The hosts, Mine and Others, the repository menu and when the list was
    /// read, in the order Pulls has them.
    private var filterBar: some View {
        HStack(spacing: 6) {
            DevHostChips(model: model) { model.commitCount(host: $0) }
            DevOwnershipChips(model: model, mine: model.mineCommitCount, others: model.othersCommitCount,
                              mineHelp: "Only commits I made",
                              othersHelp: "Only commits someone else made")
            DevRepoFilterMenu(selection: $model.repoFilter, entries: model.repoEntries(model.commits.value.map(\.repoID)),
                              hosts: model.hosts)
            Spacer(minLength: 0)
            DevCheckedLabel(loadedAt: model.commits.loadedAt, isLoading: model.commits.isLoading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .splitSidebarFit()
    }

    private var list: some View {
        let groups = model.visibleCommitGroups
        let rows = groups.flatMap(\.commits)
        return List(selection: $model.selectedCommit) {
            ForEach(groups, id: \.repoID) { group in
                let isExpanded = expanded.contains(group.repoID) || !model.search.isEmpty
                Section {
                    ForEach(isExpanded ? group.commits : Array(group.commits.prefix(Self.shownPerRepo))) { commit in
                        DevCommitRow(commit: commit).tag(commit.id)
                            .onDrag { NSItemProvider(object: model.agentContext(commit).text as NSString) }
                    }
                    if group.commits.count > Self.shownPerRepo, model.search.isEmpty {
                        Button(isExpanded ? "Show fewer" : "Show all \(group.commits.count)") {
                            if isExpanded { expanded.remove(group.repoID) } else { expanded.insert(group.repoID) }
                        }
                        .buttonStyle(.link)
                        .appFont(.caption)
                        .selectionDisabled()
                    }
                } header: {
                    header(group.repo, repoID: group.repoID, commits: group.commits)
                }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: DevCommit.ID.self) { ids in
            if let commit = rows.first(where: { ids.contains($0.id) }) {
                Button("Open in Lightbox") { model.openLightbox(.commit(commit)) }
                Button("Open in Browser") { DevWeb.open(commit.url) }
                Divider()
                Button("Copy SHA") { DevWeb.copy(commit.sha) }
                Button("Copy Link") { DevWeb.copy(commit.url) }
                DevAgentMenuItems(model.agentContext(commit), send: model.slots.sendToAgent)
            }
        } primaryAction: { ids in
            if let commit = rows.first(where: { ids.contains($0.id) }) { model.openLightbox(.commit(commit)) }
        }
        .onCopyCommand {
            guard let commit = model.commit else { return [] }
            return [NSItemProvider(object: "\(commit.shortSHA) \(commit.subject)" as NSString)]
        }
        .overlay { if rows.isEmpty { emptyState } }
        .overlay(alignment: .bottomTrailing) {
            DevLoadFooter(isLoading: model.commits.isLoading, loadedAt: model.commits.loadedAt,
                          errors: model.commits.errors, count: "\(rows.count) commits")
        }
    }

    private func header(_ repo: String, repoID: String, commits: [DevCommit]) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(model.host(ofRepo: repoID).chipTint)
                .frame(width: 3, height: 12)
                .accessibilityHidden(true)
            Text(repo).appFont(.caption, weight: .semibold, design: .monospaced)
            if let branch = commits.first?.branch {
                Text(branch).appFont(.caption, design: .monospaced).foregroundStyle(.secondary)
            }
            Text("\(commits.count)")
                .appFont(.caption)
                .monospacedDigit()
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.secondary.opacity(0.15), in: Capsule())
                .foregroundStyle(.secondary)
            Spacer()
            Text(DevWeb.relative(commits.compactMap(\.date).max())).appFont(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(repo), \(commits.count) commits")
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.commits.isLoading {
            ProgressView("Reading commits…")
        } else if model.commits.failedEntirely {
            DevReadFailure(what: "Commits", errors: model.commits.errors) { model.load(.commits, force: true) }
        } else if model.pullsOnlyMine || model.pullsOnlyOthers, model.viewers.isEmpty, let problem = model.viewerProblem {
            ContentUnavailableView(model.pullsOnlyMine ? "Mine Is Unavailable" : "Others Is Unavailable",
                                   systemImage: "person.crop.circle.badge.questionmark",
                                   description: Text(problem))
        } else {
            ContentUnavailableView("No Commits", systemImage: "point.3.connected.trianglepath.dotted",
                                   description: Text(model.commits.value.isEmpty ? "Nothing read yet." : "Nothing matches the filters."))
        }
    }
}

/// One commit in the list: its short hash, subject and author, and when.
struct DevCommitRow: View {
    let commit: DevCommit

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(commit.shortSHA)
                .appFont(.caption, design: .monospaced)
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(commit.subject).appFont(.body, weight: .medium).lineLimit(1).help(commit.message)
                Text(commit.author ?? "unknown").appFont(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(DevWeb.relative(commit.date))
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .help(commit.date?.formatted() ?? "")
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// One commit: its subject, repository, author and date, then the rest of
/// its message and the changes it made. The list's detail pane and the
/// lightbox both show it.
struct DevCommitDetailView: View {
    @ObservedObject var model: DevelopmentModel
    let commit: DevCommit

    @AppStorage(DiffLayout.storageKey) private var layout: DiffLayout = .split
    @State private var patch: DiffPatch?
    @State private var withheldFiles = 0
    @State private var isWithheld = false
    @State private var unavailable = false
    @State private var problem: String?
    @State private var copied = false
    @State private var changedFiles: [DevCommitChange]?
    @State private var withheldChangedFiles = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
        }
        .task { await load() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            DevHostIcon(model.host(ofRepo: commit.repoID), size: 16)
                .foregroundStyle(model.host(ofRepo: commit.repoID).chipTint)
                .accessibilityLabel(model.host(ofRepo: commit.repoID).chipTitle)
            VStack(alignment: .leading, spacing: 2) {
                Text(commit.subject).appFont(.title3, weight: .semibold).lineLimit(2).textSelection(.enabled)
                HStack(spacing: 6) {
                    Text(commit.repo).appFont(.caption, design: .monospaced)
                    if let branch = commit.branch {
                        Image(systemName: "arrow.triangle.branch").accessibilityHidden(true)
                        Text(branch).appFont(.caption, design: .monospaced)
                    }
                    Text("·")
                    Text(commit.author ?? "unknown")
                    if let date = commit.date { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                }
                .appFont(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let patch {
                let added = patch.files.reduce(0) { $0 + $1.insertions }
                let removed = patch.files.reduce(0) { $0 + $1.deletions }
                HStack(spacing: 6) {
                    Text("+\(added)").foregroundStyle(.green)
                    Text("\u{2212}\(removed)").foregroundStyle(DiffColors.removedText)
                }
                .appFont(.caption, weight: .semibold)
                .accessibilityLabel("\(added) added, \(removed) removed")
            }
            Button {
                DevWeb.copy(commit.sha)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                HStack(spacing: 4) {
                    Text(commit.shortSHA).appFont(.caption, design: .monospaced)
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").appFont(fixed: 9)
                }
            }
            .help("Copy the full SHA")
            .accessibilityLabel("Copy SHA")
            DevAgentButton(context: model.agentContext(commit), send: model.slots.sendToAgent)
            Button { DevWeb.copy(commit.url) } label: { Label("Copy Link", systemImage: "link") }
                .labelStyle(.iconOnly)
                .help("Copy link")
            Button { DevWeb.open(commit.url) } label: { Label("Open in Browser", systemImage: "globe") }
                .labelStyle(.iconOnly)
                .help("Open in browser")
        }
        .buttonStyle(.borderless)
        .padding(14)
    }

    private var body_: String {
        commit.message.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !body_.isEmpty {
                    GroupBox {
                        Text(body_)
                            .appFont(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: 960, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                    }
                }
                changes
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var changes: some View {
        if let problem {
            ContentUnavailableView {
                Label("Could Not Read the Changes", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { Task { await load() } }
                Button("Open in Browser") { DevWeb.open(commit.url) }
            }
        } else if unavailable {
            if let changedFiles, !changedFiles.isEmpty || withheldChangedFiles > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("Changed Files").appFont(.headline)
                        Text("\(changedFiles.count)").appFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    ForEach(changedFiles) { change in
                        HStack(spacing: 6) {
                            Image(systemName: Self.symbol(change.kind)).foregroundStyle(Self.color(change.kind)).frame(width: 16)
                            Text(change.path).appFont(.callout, design: .monospaced).textSelection(.enabled)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(change.kind.rawValue.capitalized).appFont(.caption).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if withheldChangedFiles > 0 {
                        Label("\(withheldChangedFiles) \(withheldChangedFiles == 1 ? "file" : "files") withheld by this app.",
                              systemImage: "eye.slash")
                            .appFont(.caption).foregroundStyle(.secondary)
                    }
                    Text("The line changes are not available here. Open the commit in the browser to see them.")
                        .appFont(.caption).foregroundStyle(.secondary)
                }
            } else {
                Label("The changes could not be read here. Open the commit in the browser to see them.",
                      systemImage: "exclamationmark.triangle")
                    .appFont(.caption).foregroundStyle(.orange)
            }
        } else if isWithheld {
            Label("This app withholds some paths and could not read every file name in this diff, so none of it is shown.",
                  systemImage: "eye.slash")
                .appFont(.caption).foregroundStyle(.secondary)
        } else if let patch {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Changes").appFont(.headline)
                    Text("\(patch.files.count)")
                        .appFont(.caption)
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                        .foregroundStyle(.secondary)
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
                if withheldFiles > 0 {
                    Label("\(withheldFiles) \(withheldFiles == 1 ? "file" : "files") withheld by this app.", systemImage: "eye.slash")
                        .appFont(.caption).foregroundStyle(.secondary)
                }
                if patch.files.isEmpty {
                    Text("No file changes recorded.").appFont(.callout).foregroundStyle(.secondary)
                }
                ForEach(patch.files) { file in DevPullDiffFile(file: file, layout: layout) }
            }
        } else {
            ProgressView("Reading the changes…").frame(maxWidth: .infinity)
        }
    }

    static func symbol(_ kind: DevCommitChange.Kind) -> String {
        switch kind {
        case .added: "plus.circle.fill"
        case .removed: "minus.circle.fill"
        case .renamed: "arrow.right.circle.fill"
        case .modified, .other: "pencil.circle.fill"
        }
    }

    static func color(_ kind: DevCommitChange.Kind) -> Color {
        switch kind {
        case .added: .green
        case .removed: .red
        case .renamed: .blue
        case .modified, .other: .orange
        }
    }

    private func loadChangedFiles() async {
        let read = await model.changedFiles(of: commit)
        changedFiles = read?.files
        withheldChangedFiles = read?.withheldFiles ?? 0
    }

    private func load() async {
        problem = nil
        do {
            guard let read = try await model.diff(of: commit) else {
                unavailable = true
                await loadChangedFiles()
                return
            }
            withheldFiles = read.withheldFiles
            isWithheld = read.isWithheld
            let text = read.text
            patch = read.isWithheld ? DiffPatch() : await DevelopmentModel.offMain { DiffParser.parse(text) }
        } catch is CommitDiffUnsupported {
            unavailable = true
            await loadChangedFiles()
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

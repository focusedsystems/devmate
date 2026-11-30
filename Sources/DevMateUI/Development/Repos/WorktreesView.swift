import AppKit
import DevMateCore
import DevMateGit
import SwiftUI

/// The selected repository's linked worktrees, below the repository list.
struct WorktreesView: View {
    @ObservedObject var model: WorktreesModel
    let slots: RepoWorkspaceSlots
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            list
        }
        .sheet(isPresented: $adding) {
            if let repo = model.repo { NewWorktreeSheet(model: model, repo: repo) }
        }
        .confirmationDialog(removalTitle, isPresented: removalPresented, titleVisibility: .visible,
                            presenting: model.pendingRemoval) { checks in
            Button(checks.count == 1 ? "Remove Worktree" : "Remove \(checks.count) Worktrees", role: .destructive) {
                model.pendingRemoval = []
                Task { await model.remove(checks, chosen: chosen) }
            }
            Button("Cancel", role: .cancel) { model.pendingRemoval = [] }
        } message: { checks in
            Text(removalMessage(checks))
        }
        .alert("This worktree was not removed", isPresented: reviewPresented, presenting: model.reviewing) { check in
            Button("Reveal in Finder") { reveal(check.path) }
            Button("OK", role: .cancel) {}
        } message: { check in
            Text(repoAbbreviatedPath(check.path) + "\n\n" + Self.reasons(check))
        }
    }

    @State private var chosen = false

    private var header: some View {
        HStack(spacing: 6) {
            Text("Worktrees").appFont(.caption, weight: .semibold).foregroundStyle(.secondary)
            Text(summary).appFont(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            if model.isBusy { ProgressView().controlSize(.mini) }
            Menu {
                Button("Check All") { Task { await model.checkAll() } }
                    .disabled(model.worktrees.isEmpty)
                Button("Clean Up…") {
                    chosen = false
                    model.pendingRemoval = model.removable
                }
                .disabled(model.removable.isEmpty)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(model.isBusy || model.repo == nil)
            .help("Check which worktrees are finished, and clean them up")
            .accessibilityLabel("Worktree Actions")
            Button { adding = true } label: { Image(systemName: "plus") }
                .buttonStyle(.borderless)
                .disabled(model.isBusy || model.repo == nil)
                .help("New worktree")
                .accessibilityLabel("New Worktree")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var summary: String {
        guard !model.checks.isEmpty else { return model.worktrees.isEmpty ? "" : "\(model.worktrees.count)" }
        return "\(model.removable.count) finished, \(model.reviewCount) to review"
    }

    private var list: some View {
        List(model.worktrees, id: \.path, selection: $model.selection) { worktree in
            WorktreeRow(worktree: worktree, check: model.checks[worktree.path])
                .draggable(URL(fileURLWithPath: worktree.path))
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: String.self) { paths in
            if let path = paths.first, let worktree = model.worktrees.first(where: { $0.path == path }) {
                menu(worktree)
            } else {
                Button("New Worktree…") { adding = true }.disabled(model.isBusy || model.repo == nil)
            }
        } primaryAction: { paths in
            if let path = paths.first { openTerminal(path) }
        }
        .onCopyCommand {
            model.selection.map { [NSItemProvider(object: $0 as NSString)] } ?? []
        }
        .onDeleteCommand {
            if let path = model.selection { requestRemoval(path) }
        }
        .overlay {
            if let problem = model.listProblem {
                ContentUnavailableView("Could not list worktrees", systemImage: "exclamationmark.triangle",
                                       description: Text(problem))
            } else if model.worktrees.isEmpty {
                Text("No linked worktrees").appFont(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func menu(_ worktree: RepoWorktree) -> some View {
        if let repo = model.repo { slots.worktreeMenu(repo, worktree.path) }
        Button("Open in Terminal") { openTerminal(worktree.path) }.disabled(worktree.isPrunable)
        Button("Reveal in Finder") { reveal(worktree.path) }.disabled(worktree.isPrunable)
        Divider()
        Button("Copy Path") { copy(worktree.path) }
        if let branch = worktree.branch { Button("Copy Branch Name") { copy(branch) } }
        if let check = model.checks[worktree.path], !check.keep.isEmpty {
            Button("Copy Reasons") { copy(Self.reasons(check)) }
        }
        Divider()
        Button("New Worktree…") { adding = true }.disabled(model.isBusy)
        Button("Move…") { move(worktree) }.disabled(model.isBusy || worktree.isLocked || worktree.isPrunable)
        Button("Remove…", role: .destructive) { requestRemoval(worktree.path) }.disabled(model.isBusy)
    }

    private func requestRemoval(_ path: String) {
        chosen = true
        Task { await model.requestRemoval(of: path) }
    }

    private func openTerminal(_ path: String) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        Task {
            guard let folder = await model.folderForTerminal(path) else { return }
            _ = try? await NSWorkspace.shared.open([folder], withApplicationAt: terminal,
                                                   configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func move(_ worktree: RepoWorktree) {
        let panel = NSSavePanel()
        panel.title = "Move Worktree"
        panel.prompt = "Move"
        panel.nameFieldLabel = "Move to:"
        panel.nameFieldStringValue = (worktree.path as NSString).lastPathComponent
        panel.directoryURL = URL(fileURLWithPath: worktree.path).deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.move(worktree.path, to: url.path) }
    }

    static func reasons(_ check: WorktreeRemovalCheck) -> String {
        check.keep.map(\.detail).joined(separator: "\n")
    }

    private var removalPresented: Binding<Bool> {
        Binding(get: { !model.pendingRemoval.isEmpty }, set: { if !$0 { model.pendingRemoval = [] } })
    }

    private var reviewPresented: Binding<Bool> {
        Binding(get: { model.reviewing != nil }, set: { if !$0 { model.reviewing = nil } })
    }

    private var removalTitle: String {
        model.pendingRemoval.count == 1 ? "Remove this worktree?" : "Remove \(model.pendingRemoval.count) finished worktrees?"
    }

    private func removalMessage(_ checks: [WorktreeRemovalCheck]) -> String {
        let shown = checks.prefix(8).map { repoAbbreviatedPath($0.path) }.joined(separator: "\n")
        let more = checks.count > 8 ? "\nand \(checks.count - 8) more" : ""
        return shown + more + "\n\nEach is checked again first. The folders are deleted, not moved to the Trash. Branches are kept."
    }
}

private struct WorktreeRow: View {
    let worktree: RepoWorktree
    let check: WorktreeRemovalCheck?

    private var title: String { worktree.branch ?? worktree.head.map { "detached at \($0.prefix(8))" } ?? "detached" }

    private var status: (text: String, icon: String) {
        if worktree.isPrunable { return ("Folder missing", "questionmark.folder") }
        if let check {
            switch check.outcome {
            case .remove: return ("Finished", "checkmark.circle")
            case .review: return ("Review: " + (check.mainFinding?.detail ?? "not sure"), "eye")
            case .keep:
                let icon = switch check.mainFinding?.reason {
                case .inUse, .referenced: "bolt"
                case .recentlyUsed: "clock"
                default: "lock"
                }
                return (check.mainFinding?.detail ?? "Keep", icon)
            }
        }
        return worktree.isLocked ? ("Locked", "lock") : ((worktree.path as NSString).lastPathComponent, "folder")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: "square.on.square").lineLimit(1).truncationMode(.middle)
            Label(status.text, systemImage: status.icon)
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
        .help(repoAbbreviatedPath(worktree.path) + (check.map { $0.keep.isEmpty ? "" : "\n" + WorktreesView.reasons($0) } ?? ""))
        .accessibilityElement(children: .combine)
    }
}

/// Asks for a branch, where it starts and where the worktree goes.
private struct NewWorktreeSheet: View {
    @ObservedObject var model: WorktreesModel
    let repo: DevRepo
    @Environment(\.dismiss) private var dismiss
    @State private var branch = ""
    @State private var startPoint = "origin/HEAD"
    @State private var problem: String?
    /// The folder chosen in place of the default.
    @State private var chosenPath: String?

    private var path: String {
        chosenPath ?? repo.localPath + "/.worktrees/" + branch.replacingOccurrences(of: "/", with: "-")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Worktree").font(.headline)
            Form {
                TextField("New branch:", text: $branch)
                TextField("Start from:", text: $startPoint)
                LabeledContent("Location:") {
                    HStack {
                        Text(repoAbbreviatedPath(path)).lineLimit(1).truncationMode(.middle).help(path)
                        Button("Choose…", action: choose)
                    }
                }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                if model.isBusy { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    Task {
                        problem = await model.add(at: path, branch: branch, startPoint: startPoint)
                        if problem == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(branch.isEmpty || startPoint.isEmpty || model.isBusy)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func choose() {
        let panel = NSSavePanel()
        panel.title = "Worktree Location"
        panel.prompt = "Choose"
        panel.nameFieldStringValue = branch.isEmpty ? "worktree" : (path as NSString).lastPathComponent
        panel.directoryURL = URL(fileURLWithPath: repo.localPath)
        if panel.runModal() == .OK, let url = panel.url { chosenPath = url.path }
    }
}

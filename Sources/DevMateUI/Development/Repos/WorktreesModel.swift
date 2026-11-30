import DevMateCore
import DevMateGit
import Foundation

/// The selected repository's linked worktrees. The list is quick and local.
/// The removal check asks the provider and reads every worktree, so it runs
/// only when asked.
@MainActor
final class WorktreesModel: ObservableObject {
    typealias MergedLookup = @Sendable (DevRepo, String) async -> MergedHeads

    @Published private(set) var worktrees: [RepoWorktree] = []
    @Published private(set) var checks: [String: WorktreeRemovalCheck] = [:]
    @Published private(set) var isBusy = false
    /// Set when git could not list them, so an error never looks like none.
    @Published private(set) var listProblem: String?
    @Published var selection: String?
    /// Waiting for the person to confirm removing these.
    @Published var pendingRemoval: [WorktreeRemovalCheck] = []
    @Published var reviewing: WorktreeRemovalCheck?

    var onError: (_ title: String, _ message: String) -> Void = { _, _ in }
    var mergedHeads: MergedLookup
    var inUse: @Sendable () async -> FoldersInUse = { await FoldersInUse.fromProcesses() }
    var references: @Sendable () -> FolderReferences = { .current() }
    private(set) var repo: DevRepo?
    private var clone: GitWorkingCopy?

    init(mergedHeads: @escaping MergedLookup) {
        self.mergedHeads = mergedHeads
    }

    /// Branches checked out in a linked worktree.
    var branches: Set<String> { Set(worktrees.compactMap(\.branch)) }
    var removable: [WorktreeRemovalCheck] { worktrees.compactMap { checks[$0.path] }.filter { $0.outcome == .remove } }
    var reviewCount: Int { checks.values.count { $0.outcome == .review } }

    func attach(_ repo: DevRepo?, clone: GitWorkingCopy?) {
        self.repo = repo
        self.clone = clone
        worktrees = []
        checks = [:]
        listProblem = nil
        selection = nil
        pendingRemoval = []
        reviewing = nil
        isBusy = false
    }

    func refresh() async {
        guard let clone else { return }
        do {
            let all = try await clone.listWorktrees()
            guard isCurrent(clone) else { return }
            let linked = Array(all.dropFirst())
            // A check says nothing about a worktree that moved on since.
            checks = checks.filter { path, check in
                linked.contains { $0.path == path && $0.head == check.head && $0.branch == check.branch }
            }
            if linked != worktrees { worktrees = linked }
            listProblem = nil
            if let selection, !linked.contains(where: { $0.path == selection }) { self.selection = nil }
        } catch {
            guard isCurrent(clone) else { return }
            worktrees = []
            checks = [:]
            listProblem = Self.text(error)
        }
    }

    func checkAll() async {
        await work("Check failed") { repo, clone in
            let merged = await self.merged(repo, clone)
            let found = try await WorktreeRemovalCheck.inspectAll(clone: clone, merged: merged, inUse: await self.inUse(),
                                                                  references: self.references())
            guard self.isCurrent(clone) else { return }
            self.checks = Dictionary(found.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    /// Checks one worktree the person chose. Choosing it stands in for the
    /// quiet period; everything else still applies.
    func requestRemoval(of path: String) async {
        await work("Check failed") { repo, clone in
            let merged = await self.merged(repo, clone)
            let check = try await WorktreeRemovalCheck.inspect(path: path, clone: clone, merged: merged,
                                                               inUse: await self.inUse(), references: self.references(),
                                                               options: .init(quietPeriod: 0))
            guard self.isCurrent(clone) else { return }
            if check.isRemovable { self.pendingRemoval = [check] } else { self.reviewing = check }
        }
    }

    /// Removes what the person confirmed. Each one is checked again first.
    /// `chosen` is true when they picked this one worktree.
    func remove(_ confirmed: [WorktreeRemovalCheck], chosen: Bool) async {
        await work("Some worktrees were kept") { repo, clone in
            let merged = await self.merged(repo, clone)
            let options = chosen ? WorktreeRemovalCheck.Options(quietPeriod: 0) : .init()
            var kept: [String] = []
            for check in confirmed {
                do {
                    try await WorktreeRemovalCheck.remove(check, clone: clone, merged: merged, references: self.references(),
                                                         options: options, inUse: self.inUse)
                } catch {
                    kept.append(Self.text(error))
                }
            }
            if !kept.isEmpty { throw RepoError.invalidArgument(kept.joined(separator: "\n")) }
        }
    }

    /// Returns what went wrong, for the sheet to show.
    func add(at destination: String, branch: String, startPoint: String) async -> String? {
        var problem: String?
        let ran = await work("Could not add the worktree") { _, clone in
            do {
                try await clone.addWorktree(at: destination, newBranch: branch, startPoint: startPoint)
                if self.isCurrent(clone) { self.selection = destination }
            } catch {
                problem = Self.text(error)
            }
        }
        return problem ?? (ran ? nil : "Something else is still running.")
    }

    func move(_ path: String, to destination: String) async {
        await work("Could not move the worktree") { _, clone in
            try await clone.moveWorktree(from: path, to: destination, inUse: await self.inUse())
        }
    }

    /// The folder to open in Terminal, once it is checked. Reports a refusal.
    func folderForTerminal(_ path: String) async -> URL? {
        guard let clone else { return nil }
        let folder = await clone.verifiedWorktreeFolder(path)
        guard isCurrent(clone) else { return nil }
        if folder == nil { onError("Could not open Terminal", "\(path) is not a folder of one of this repository's worktrees.") }
        return folder
    }

    private func merged(_ repo: DevRepo, _ clone: GitWorkingCopy) async -> MergedHeads {
        guard let base = await clone.defaultBranch() else { return .unavailable("the remote's default branch is not known") }
        return await mergedHeads(repo, base)
    }

    private func isCurrent(_ clone: GitWorkingCopy) -> Bool { clone.path == self.clone?.path }

    /// One operation at a time, on the repository selected when it began.
    @discardableResult
    private func work(_ title: String, _ body: (DevRepo, GitWorkingCopy) async throws -> Void) async -> Bool {
        guard !isBusy, let repo, let clone else { return false }
        isBusy = true
        var succeeded = true
        do {
            try await body(repo, clone)
        } catch {
            succeeded = false
            onError(title, Self.text(error))
        }
        // Another repository's own work may have started meanwhile.
        if isCurrent(clone) {
            isBusy = false
            await refresh()
        }
        return succeeded
    }

    private static func text(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

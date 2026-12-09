import AppKit
import DevMateCore
import DevMateGit
import SwiftUI

/// What Repos does to the app's repository list. Every one of these needs the
/// app's `RepoRegistryWriter`; without it the list stays read-only.
extension RepoWorkspaceModel {
    func statusBranch(of repo: DevRepo) -> String? { statuses[repo.id]?.branch }

    var canChangeRegistry: Bool { slots.registry != nil }

    /// Ask for the folders the person keeps code in, once, when the app can
    /// take new clones and none are set.
    var needsCodeLocation: Bool { canChangeRegistry && codeFolders.isEmpty && !promptDismissed }

    func dismissCodePrompt() {
        promptDismissed = true
        defaults.set(true, forKey: Self.codePromptKey)
    }

    func setCodeFolders(_ folders: [String]) {
        codeFolders = folders
        defaults.set(folders, forKey: Self.codeFoldersKey)
        if !folders.isEmpty { Task { await scanForClones() } }
    }

    /// Lets the person pick folders, then searches them.
    func chooseCodeFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Choose"
        panel.message = "Choose the folders where you keep your code."
        guard panel.runModal() == .OK else { return }
        var folders = codeFolders
        for url in panel.urls where !folders.contains(url.path) { folders.append(url.path) }
        setCodeFolders(folders)
    }

    /// Searches the code folders for clones the list does not hold, reading
    /// each one's remote with git.
    func scanForClones() async {
        guard canChangeRegistry, !codeFolders.isEmpty, !isScanningClones else { return }
        isScanningClones = true
        defer { isScanningClones = false }
        let known = Set(allRepos.map(\.localPath))
        let roots = codeFolders
        let paths = await Task.detached(priority: .utility) { RepoDiscovery.clones(under: roots, known: known) }.value
        var found: [DevRepo] = []
        for path in paths {
            let name = URL(fileURLWithPath: path).lastPathComponent
            let output = await GitWorkingCopy(path: path).git(["config", "--get", "remote.origin.url"])
            let remote = output.succeeded ? RepoDiscovery.parse(remote: output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
            found.append(DevRepo(id: remote?.name ?? "local:" + path, name: name, path: GitPaths.abbreviate(path),
                                 remote: remote?.name, provider: remote?.provider ?? .local))
        }
        foundClones = found
    }

    func track(_ repos: [DevRepo]) async {
        guard let writer = slots.registry, !repos.isEmpty else { return }
        do {
            try await writer.track(repos)
            let tracked = Set(repos.map(\.id))
            foundClones.removeAll { tracked.contains($0.id) }
            reloadRecords()
        } catch {
            reportAction(title: "Could not add the repositories", error)
        }
    }

    func stopTracking(_ repo: DevRepo) async {
        guard let writer = slots.registry else { return }
        do {
            try await writer.stopTracking(repo)
            reloadRecords()
        } catch {
            reportAction(title: "Could not stop tracking \(repo.name)", error)
        }
    }

    /// Reads what the clone holds that no remote does, then asks.
    func requestDeletion(of repo: DevRepo) async {
        guard canChangeRegistry else { return }
        let check = await CloneRemovalCheck.inspect(path: repo.localPath)
        pendingDeletion = PendingDeletion(repo: repo, check: check)
    }

    /// Moves the clone to the Trash, then takes it off the list. Never a
    /// permanent delete.
    func confirmDeletion() async {
        guard let pending = pendingDeletion, let writer = slots.registry else { return }
        pendingDeletion = nil
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: pending.repo.localPath), resultingItemURL: nil)
        } catch {
            reportAction(title: "Could not move \(pending.repo.name) to the Trash", error)
            return
        }
        do {
            try await writer.stopTracking(pending.repo)
        } catch {
            reportAction(title: "\(pending.repo.name) is in the Trash but is still listed", error)
        }
        reloadRecords()
    }
}

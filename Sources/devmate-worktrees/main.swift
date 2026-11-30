import DevMateAzure
import DevMateCore
import DevMateGit
import DevMateGitHub
import Foundation

let usage = """
usage: devmate-worktrees [--json] [--remove] <clone>...

Reports each linked worktree and why it would be kept. --remove removes the
ones with no reason to stay, checking each again first. It never forces and
never deletes a branch. --json cannot be used with --remove.
"""

struct Report: Encodable {
    var clone: String
    var worktrees: [WorktreeRemovalCheck]
    /// Why the clone could not be checked.
    var problem: String?
}

func fail(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func text(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}

func mergedHeads(_ clone: GitWorkingCopy) async -> MergedHeads {
    guard let base = await clone.defaultBranch() else { return .unavailable("the remote's default branch is not known") }
    guard let url = await clone.originURL(), let address = RemoteAddress(url: url) else {
        return .unavailable("origin is not on a supported host")
    }
    let repo = DevRepo(id: address.remote, name: (address.remote as NSString).lastPathComponent, path: clone.path,
                       remote: address.remote, provider: address.provider)
    let provider: any DevelopmentProvider = address.provider == .github
        ? GitHubDevelopmentProvider(defaultOwner: address.owner)
        : AzureDevelopmentProvider(organization: address.owner)
    do { return .known(try provider.mergedHeads(in: repo, base: base)) } catch { return .unavailable(text(error)) }
}

var json = false
var remove = false
var paths: [String] = []
for argument in CommandLine.arguments.dropFirst() {
    switch argument {
    case "--json": json = true
    case "--remove": remove = true
    case "--help", "-h": print(usage); exit(0)
    default:
        guard !argument.hasPrefix("-") else { fail(usage); exit(64) }
        paths.append(argument)
    }
}
guard !paths.isEmpty, !(json && remove) else { fail(usage); exit(64) }

var failed = false
var reports: [Report] = []
let inUse = await FoldersInUse.fromProcesses()
for path in paths {
    let clone = GitWorkingCopy(path: URL(fileURLWithPath: GitPaths.expand(path)).standardizedFileURL.path)
    let merged = await mergedHeads(clone)
    let checks: [WorktreeRemovalCheck]
    do {
        checks = try await WorktreeRemovalCheck.inspectAll(clone: clone, merged: merged, inUse: inUse)
    } catch {
        failed = true
        reports.append(Report(clone: clone.path, worktrees: [], problem: text(error)))
        if !json { fail("\(clone.path): \(text(error))") }
        continue
    }
    reports.append(Report(clone: clone.path, worktrees: checks))
    if json { continue }
    for check in checks {
        guard check.isRemovable else {
            print("keep\t\(check.path)\t\(check.keep.map(\.detail).joined(separator: "; "))")
            continue
        }
        guard remove else {
            print("removable\t\(check.path)\t\(check.proof?.rawValue ?? "")")
            continue
        }
        do {
            try await WorktreeRemovalCheck.remove(check, clone: clone, merged: merged)
            print("removed\t\(check.path)\t\(check.branch.map { "kept branch \($0)" } ?? "was detached at \(check.head ?? "")")")
        } catch {
            failed = true
            print("keep\t\(check.path)\t\(text(error))")
        }
    }
}
if json {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(reports), as: UTF8.self))
}
exit(failed ? 1 : 0)

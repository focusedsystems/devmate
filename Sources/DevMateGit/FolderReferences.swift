import Foundation

/// Text that names folders something will use later: launchd jobs, the
/// scripts they start, and links in command folders. A scheduled job has
/// nothing open between runs, so a process list alone would miss its folder.
public enum FolderReferences: Sendable, Equatable {
    case known([String])
    case unavailable(String)

    static let scriptLimit = 1_000_000

    /// Reads this Mac's launchd jobs and command links. A folder that is not
    /// there has none. One that cannot be read makes the answer unavailable.
    public static func current(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> FolderReferences {
        read(jobs: [home.appendingPathComponent("Library/LaunchAgents").path, "/Library/LaunchAgents", "/Library/LaunchDaemons"],
             links: [home.appendingPathComponent(".local/bin").path, home.appendingPathComponent("bin").path,
                     "/opt/homebrew/bin", "/usr/local/bin"])
    }

    static func read(jobs: [String], links: [String]) -> FolderReferences {
        let files = FileManager.default
        var texts: [String] = []
        do {
            for folder in jobs where files.fileExists(atPath: folder) {
                for name in try files.contentsOfDirectory(atPath: folder) where name.hasSuffix(".plist") {
                    let path = folder + "/" + name
                    // A link whose target is gone starts nothing.
                    guard files.fileExists(atPath: path) else { continue }
                    // Parsed, so a binary or escaped property list still matches.
                    let data = try Data(contentsOf: URL(fileURLWithPath: path))
                    let strings = Self.strings(in: try PropertyListSerialization.propertyList(from: data, format: nil))
                    texts += strings
                    for script in strings where script.hasPrefix("/") { texts += scriptText(script) }
                }
            }
            for folder in links where files.fileExists(atPath: folder) {
                for name in try files.contentsOfDirectory(atPath: folder) {
                    if let target = try? files.destinationOfSymbolicLink(atPath: folder + "/" + name) { texts.append(target) }
                }
            }
        } catch {
            return .unavailable(error.localizedDescription)
        }
        return .known(texts)
    }

    private static func strings(in value: Any) -> [String] {
        switch value {
        case let text as String: [text]
        case let list as [Any]: list.flatMap(strings)
        case let map as [String: Any]: map.flatMap { [$0.key] + strings(in: $0.value) }
        default: []
        }
    }

    private static func scriptText(_ path: String) -> [String] {
        guard let values = try? URL(fileURLWithPath: path).resolvingSymlinksInPath()
            .resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true, let size = values.fileSize, size <= scriptLimit,
            let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return [text]
    }

    /// Whether any text names the folder. Only its last two parts are
    /// compared, such as `.worktrees/runner`, so `~`, `$HOME` and a variable
    /// for the clone all match. A coincidence only keeps a worktree.
    static func name(_ folder: String, in texts: [String]) -> Bool {
        let key = folder.split(separator: "/").suffix(2).joined(separator: "/")
        guard !key.isEmpty else { return false }
        return texts.contains { text in
            var rest = text[...]
            while let found = rest.range(of: key) {
                guard found.upperBound < text.endIndex else { return true }
                let next = text[found.upperBound]
                if !(next.isLetter || next.isNumber || next == "-" || next == "_" || next == ".") { return true }
                rest = text[found.upperBound...]
            }
            return false
        }
    }
}

import Foundation

/// Finding clones under the folders a person keeps their code in, and
/// reading which host and repository a clone's remote names. Pure and
/// file-system only: reading a clone's remote with git is the caller's job.
public enum RepoDiscovery {
    /// A remote address read as the host and repository it names.
    public struct Remote: Hashable, Sendable {
        public var provider: RepoProviderKind
        /// `owner/repo` on GitHub, `Project/Repo` on Azure DevOps.
        public var name: String

        public init(provider: RepoProviderKind, name: String) {
            self.provider = provider
            self.name = name
        }
    }

    /// Reads an https, ssh or scp-style remote. Azure DevOps addresses name
    /// the project and repository; every other host names an owner and a
    /// repository. Nil for anything with fewer parts.
    public static func parse(remote address: String) -> Remote? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var host = ""
        var path = ""
        if let url = URL(string: text), let found = url.host, ["http", "https", "ssh", "git"].contains(url.scheme?.lowercased() ?? "") {
            host = found.lowercased()
            path = url.path
        } else if let at = text.firstIndex(of: "@"), let colon = text[at...].firstIndex(of: ":"), !text.contains("://") {
            host = String(text[text.index(after: at)..<colon]).lowercased()
            path = String(text[text.index(after: colon)...])
        } else {
            return nil
        }
        var parts = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        if let last = parts.last, last.hasSuffix(".git") { parts[parts.count - 1] = String(last.dropLast(4)) }
        let isAzure = host.hasSuffix(".azure.com") || host.hasSuffix(".visualstudio.com")
        if isAzure {
            if let git = parts.firstIndex(of: "_git"), git >= 1, git + 1 < parts.count {
                return Remote(provider: .azureDevOps, name: parts[git - 1] + "/" + parts[git + 1])
            }
            if parts.first == "v3", parts.count >= 4 { return Remote(provider: .azureDevOps, name: parts[2] + "/" + parts[3]) }
            return nil
        }
        guard parts.count >= 2 else { return nil }
        let provider: RepoProviderKind = host == "github.com" || host.hasSuffix(".github.com") ? .github : .local
        return Remote(provider: provider, name: parts[parts.count - 2] + "/" + parts[parts.count - 1])
    }

    /// Folders holding a `.git` entry, under each root and at most
    /// `maxDepth` levels down, never entering a clone, hidden folders,
    /// `node_modules` or build folders. Paths in `known` are skipped.
    public static func clones(under roots: [String], known: Set<String>, maxDepth: Int = 3,
                              limit: Int = 500) -> [String] {
        let fm = FileManager.default
        let skipped: Set<String> = ["node_modules", "build", "Build", "DerivedData", "Pods", "vendor", ".build"]
        let knownNormalised = Set(known.map(normalise))
        var found: [String] = []

        func walk(_ path: String, depth: Int) {
            guard found.count < limit else { return }
            if fm.fileExists(atPath: path + "/.git") {
                if !knownNormalised.contains(normalise(path)) { found.append(path) }
                return
            }
            guard depth < maxDepth,
                  let names = try? fm.contentsOfDirectory(atPath: path) else { return }
            for name in names.sorted() where !name.hasPrefix(".") && !skipped.contains(name) {
                var isDirectory: ObjCBool = false
                let child = path + "/" + name
                guard fm.fileExists(atPath: child, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                walk(child, depth: depth + 1)
            }
        }
        for root in roots { walk((root as NSString).expandingTildeInPath, depth: 0) }
        return found
    }

    private static func normalise(_ path: String) -> String {
        var text = (path as NSString).expandingTildeInPath
        while text.count > 1, text.hasSuffix("/") { text.removeLast() }
        return URL(fileURLWithPath: text).resolvingSymlinksInPath().path
    }
}

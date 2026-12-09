import Foundation

/// Discovers agent skills (`SKILL.md` files) in repositories and the user's home folder.
public enum SkillCatalog {
    /// What an entry is: a skill, or a git hook or a standard shipped beside
    /// them in a folder an app adds.
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case skill = "Skills"
        case hook = "Hooks"
        case standard = "Standards"

        /// One of this kind, as a word.
        public var singular: String {
            switch self {
            case .skill: "Skill"
            case .hook: "Hook"
            case .standard: "Standard"
            }
        }
    }

    public struct Skill: Identifiable, Hashable, Sendable, Codable {
        public var name: String
        public var description: String
        public var source: String
        public var location: String
        public var file: URL
        public var kind: Kind
        /// Files that ship with it, such as scripts beside a `SKILL.md`.
        public var files: [String]
        public var id: String { file.path }

        public init(name: String, description: String, source: String, location: String, file: URL,
                    kind: Kind = .skill, files: [String] = []) {
            self.name = name
            self.description = description
            self.source = source
            self.location = location
            self.file = file
            self.kind = kind
            self.files = files
        }

        enum CodingKeys: String, CodingKey { case name, description, source, location, file, kind, files }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            description = try c.decode(String.self, forKey: .description)
            source = try c.decode(String.self, forKey: .source)
            location = try c.decode(String.self, forKey: .location)
            file = try c.decode(URL.self, forKey: .file)
            kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .skill
            files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
        }
    }

    /// A folder an app adds to what is scanned, such as one holding agent
    /// setup shared by many repositories. Each path is relative to `folder`.
    public struct ExtraFolder: Hashable, Sendable, Codable, Identifiable {
        /// The heading its entries are listed under.
        public var source: String
        public var folder: URL
        /// Folders holding `<name>/SKILL.md`.
        public var skills: [String]
        /// Folders of hook scripts or Markdown notes.
        public var hooks: [String]
        /// Markdown files, or folders of them, that state standards.
        public var standards: [String]
        /// The folder's path, which a list keys it by.
        public var id: String { folder.path }

        public init(source: String, folder: URL, skills: [String] = ["skills"], hooks: [String] = ["githooks"],
                    standards: [String] = ["AGENTS.shared.md", "scopes"]) {
            self.source = source
            self.folder = folder
            self.skills = skills
            self.hooks = hooks
            self.standards = standards
        }
    }

    public static let userSource = "User"

    private static let rootPaths = [".claude/skills", ".agents/skills"]
    private static let fileName = "SKILL.md"

    /// Scans each repository's skill roots and the user's skill roots under `home`.
    public static func scan(
        repos: [(name: String, folder: URL)],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraFolders: [ExtraFolder] = []
    ) -> [Skill] {
        var found: [Skill] = []
        for repo in repos {
            for path in rootPaths {
                let root = repo.folder.appendingPathComponent(path, isDirectory: true)
                found += skills(in: root, source: repo.name, location: path)
            }
        }
        for path in rootPaths {
            let root = home.appendingPathComponent(path, isDirectory: true)
            found += skills(in: root, source: userSource, location: "~/" + path)
        }
        found += hooks(in: home.appendingPathComponent(".claude/hooks", isDirectory: true), source: userSource,
                       location: "~/.claude/hooks")
        for extra in extraFolders {
            for path in extra.skills {
                found += skills(in: extra.folder.appendingPathComponent(path, isDirectory: true), source: extra.source,
                                location: path)
            }
            for path in extra.hooks {
                found += hooks(in: extra.folder.appendingPathComponent(path, isDirectory: true), source: extra.source,
                               location: path)
            }
            for path in extra.standards {
                found += standards(at: extra.folder.appendingPathComponent(path), source: extra.source, location: path)
            }
        }

        var seen = Set<String>()
        let unique = found.filter { seen.insert($0.file.path).inserted }
        return unique.sorted { a, b in
            let byName = a.name.localizedCaseInsensitiveCompare(b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            let bySource = a.source.localizedCaseInsensitiveCompare(b.source)
            if bySource != .orderedSame { return bySource == .orderedAscending }
            return a.file.path < b.file.path
        }
    }

    /// The text after a leading front matter block, or everything when there is none.
    public static func body(of text: String) -> String {
        guard let parsed = split(text) else { return text }
        return parsed.body
    }

    /// Top-level `key: value` pairs from a leading `---` block. Indented lines are never keys;
    /// block scalars (`>`, `|`, with optional chomping marks) take their indented lines as the value;
    /// the first occurrence of a repeated key wins.
    public static func frontMatter(_ text: String) -> [String: String] {
        guard let parsed = split(text) else { return [:] }
        let lines = parsed.header
        var result: [String: String] = [:]
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            if line.first == " " || line.first == "\t" { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.contains(where: \.isWhitespace) else { continue }
            let raw = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)

            var value: String
            if isBlockIndicator(raw) {
                var parts: [String] = []
                while index < lines.count {
                    let next = lines[index]
                    if next.first == " " || next.first == "\t" {
                        parts.append(next.trimmingCharacters(in: .whitespaces))
                    } else if next.trimmingCharacters(in: .whitespaces).isEmpty {
                        parts.append("")
                    } else {
                        break
                    }
                    index += 1
                }
                while parts.last == "" { parts.removeLast() }
                value = parts.joined(separator: raw.hasPrefix("|") ? "\n" : " ")
            } else {
                value = unquote(raw)
            }
            if result[key] == nil { result[key] = value }
        }
        return result
    }

    // MARK: Internals

    private static func isBlockIndicator(_ value: String) -> Bool {
        guard let first = value.first, first == ">" || first == "|" else { return false }
        return value.dropFirst().allSatisfy { $0 == "+" || $0 == "-" || $0.isNumber }
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, let last = value.last,
              first == last, first == "\"" || first == "'" else { return value }
        return String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
    }

    private static func split(_ text: String) -> (header: [String], body: String)? {
        var lines = text.components(separatedBy: "\n")
        if lines.first == "\u{FEFF}---" { lines[0] = "---" }
        func isFence(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces) == "---" }
        guard let first = lines.first, isFence(first) else { return nil }
        guard let end = lines.indices.dropFirst().first(where: { isFence(lines[$0]) }) else { return nil }
        let header = lines[1..<end].map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
        let body = lines[(end + 1)...].joined(separator: "\n")
        return (header, body)
    }

    private static func skills(in root: URL, source: String, location: String) -> [Skill] {
        let fm = FileManager.default
        guard let realRoot = try? root.resolvingSymlinksInPath().standardizedFileURL,
              let entries = try? fm.contentsOfDirectory(atPath: root.path) else { return [] }
        let rootPrefix = realRoot.path.hasSuffix("/") ? realRoot.path : realRoot.path + "/"

        var out: [Skill] = []
        for entry in entries.sorted() {
            let folder = root.appendingPathComponent(entry, isDirectory: true)
            let file = folder.appendingPathComponent(fileName, isDirectory: false)
            guard let values = try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
                  values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            let realFolder = folder.resolvingSymlinksInPath().standardizedFileURL
            let realFile = realFolder.appendingPathComponent(fileName)
            guard realFolder.path.hasPrefix(rootPrefix), realFile.path.hasPrefix(rootPrefix) else { continue }
            guard let data = try? Data(contentsOf: file),
                  let text = String(data: data, encoding: .utf8) else { continue }

            let meta = frontMatter(text)
            let name = meta["name"].flatMap { $0.isEmpty ? nil : $0 } ?? entry
            let shipped = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { $0 != fileName && !$0.hasPrefix(".") }.sorted()
            out.append(Skill(name: name, description: meta["description"] ?? "",
                             source: source, location: location, file: file, files: shipped))
        }
        return out
    }

    /// The scripts and notes in a folder of hooks. Folders and links inside
    /// it are left alone.
    private static func hooks(in root: URL, source: String, location: String) -> [Skill] {
        regularFiles(in: root).map { file in
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let isNote = file.pathExtension.lowercased() == "md"
            let summary = isNote ? firstProse(body(of: text)) : leadingComment(text)
            return Skill(name: file.lastPathComponent, description: summary, source: source,
                         location: location + "/" + file.lastPathComponent, file: file, kind: .hook)
        }
    }

    /// A standard in one Markdown file, or one per Markdown file in a folder.
    private static func standards(at url: URL, source: String, location: String) -> [Skill] {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return [] }
        let files = isFolder.boolValue ? regularFiles(in: url) : [url]
        return files.filter { $0.pathExtension.lowercased() == "md" && $0.lastPathComponent != "README.md" }.map { file in
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let meta = frontMatter(text)
            let base = file.deletingPathExtension().lastPathComponent
            return Skill(name: meta["name"] ?? base, description: meta["description"] ?? firstProse(body(of: text)),
                         source: source, location: isFolder.boolValue ? location + "/" + file.lastPathComponent : location,
                         file: file, kind: .standard)
        }
    }

    private static func regularFiles(in folder: URL) -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        return entries.sorted().filter { !$0.hasPrefix(".") }.compactMap { name in
            let file = folder.appendingPathComponent(name)
            guard let values = try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
                  values.isSymbolicLink != true, values.isRegularFile == true else { return nil }
            return file
        }
    }

    /// The first comment block of a script, as its one-line summary.
    static func leadingComment(_ text: String) -> String {
        for line in text.split(separator: "\n").prefix(15) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#!") { continue }
            if trimmed.hasPrefix("#") || trimmed.hasPrefix("\"\"\"") || trimmed.hasPrefix("//") {
                let summary = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "#/\" "))
                if !summary.isEmpty { return summary }
            }
        }
        return ""
    }

    /// The first line of a document that is not a heading.
    static func firstProse(_ text: String) -> String {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") } ?? ""
    }
}

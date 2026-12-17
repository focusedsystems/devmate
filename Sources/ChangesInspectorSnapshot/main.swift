import AppKit
import DevMateCore
import DevMateGit
import DevMateUI
import SwiftUI

// Draws the Changes inspector offscreen from a made-up repository and writes
// PNGs. It opens no visible window, runs no git and reads no real folder.
// Usage: ChangesInspectorSnapshot <output-directory>
//        ChangesInspectorSnapshot <output-directory> --remote <ssh-alias> <folder>
//        (reads that checkout over ssh, prints what it found and draws it)

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".", isDirectory: true)
try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
_ = NSApplication.shared

let patch = """
diff --git a/Sources/Orchard/Tagging/TagIndex.swift b/Sources/Orchard/Tagging/TagIndex.swift
--- a/Sources/Orchard/Tagging/TagIndex.swift
+++ b/Sources/Orchard/Tagging/TagIndex.swift
@@ -8,12 +8,19 @@ import Foundation
 /// Finds notes by tag. Tags are lower case and unique per note.
 public struct TagIndex {
     private var notesByTag: [String: Set<Note.ID>] = [:]
+    private var tagsByNote: [Note.ID: Set<String>] = [:]
 
     public init() {}
 
     public mutating func add(_ note: Note) {
         for tag in note.tags {
-            notesByTag[tag, default: []].insert(note.id)
+            let key = tag.lowercased()
+            notesByTag[key, default: []].insert(note.id)
+            tagsByNote[note.id, default: []].insert(key)
         }
     }
 
-    public func notes(tagged tag: String) -> [Note.ID] {
-        Array(notesByTag[tag] ?? [])
+    /// Every note carrying all of `tags`, in a stable order.
+    public func notes(tagged tags: [String]) -> [Note.ID] {
+        let sets = tags.map { notesByTag[$0.lowercased()] ?? [] }
+        guard var result = sets.first else { return [] }
+        for next in sets.dropFirst() { result.formIntersection(next) }
+        return result.sorted { $0.uuidString < $1.uuidString }
     }
@@ -41,6 +48,10 @@ public struct TagIndex {
     public mutating func remove(_ note: Note) {
-        for tag in note.tags { notesByTag[tag]?.remove(note.id) }
+        for tag in tagsByNote[note.id] ?? [] {
+            notesByTag[tag]?.remove(note.id)
+        }
+        tagsByNote[note.id] = nil
     }
 }
"""

enum Fixture: String { case populated, clean, commitsOnly, unreachable }

struct FixtureSource: ChangesSource {
    var fixture: Fixture = .populated
    var branch = "feature/tag-filter"

    var place: ChangesPlace { fixture == .unreachable ? .remote("studio-mac") : .thisMac }

    func changes(scope: ChangeScope) async throws -> BranchChanges {
        switch fixture {
        case .unreachable:
            throw RemoteChangesError.unreachable(host: "studio-mac", detail: "ssh: connect to host studio-mac port 22: Operation timed out")
        case .clean:
            return BranchChanges(scope: scope, root: "/sample/orchard-notes", branch: nil, headShort: "c3a91f2",
                                 base: "origin/main", compareTo: "abcdef1", ahead: 0, behind: 12, repoName: "orchard-notes")
        case .commitsOnly where scope == .uncommitted:
            return BranchChanges(scope: scope, root: "/sample/orchard-notes/.worktrees/tag-filter", branch: branch,
                                 headShort: "c3a91f2", base: "origin/main", compareTo: "HEAD", ahead: 4, behind: 1,
                                 repoName: "orchard-notes", worktreeName: "tag-filter")
        default: break
        }
        let all: [ChangedFile] = [
            .init(path: "README.md", status: .modified, insertions: 6, deletions: 1),
            .init(path: "Package.swift", status: .modified, insertions: 3, deletions: 0),
            .init(path: "Sources/Orchard/Tagging/TagIndex.swift", status: .modified, insertions: 14, deletions: 4),
            .init(path: "Sources/Orchard/Tagging/TagParser.swift", status: .added, insertions: 62, deletions: 0),
            .init(path: "Sources/Orchard/Tagging/TagSuggestions.swift", status: .added, insertions: 48, deletions: 0),
            .init(path: "Sources/Orchard/Notes/Note.swift", status: .modified, insertions: 5, deletions: 2),
            .init(path: "Sources/Orchard/Notes/NoteStore.swift", status: .modified, insertions: 21, deletions: 9),
            .init(path: "Sources/Orchard/Legacy/OldTags.swift", status: .deleted, insertions: 0, deletions: 73),
            .init(path: "Sources/OrchardApp/TagFilterBar.swift", status: .added, insertions: 91, deletions: 0),
            .init(path: "Sources/OrchardApp/Resources/tag-icons.pdf", status: .added),
            .init(path: "Tests/OrchardTests/TagIndexTests.swift", status: .modified, insertions: 38, deletions: 6),
            .init(path: "Tests/OrchardTests/TagParserTests.swift", status: .added, insertions: 44, deletions: 0),
            .init(path: "docs/tagging/design.md", status: .added, insertions: 27, deletions: 0),
            .init(path: "docs/tagging/migration.md", status: .renamed, insertions: 4, deletions: 2),
        ]
        let files = scope == .allChanges || fixture == .commitsOnly ? all : Array(all.filter { ["README.md", "Sources/Orchard/Tagging/TagIndex.swift", "Sources/OrchardApp/TagFilterBar.swift"].contains($0.path) })
        let now = Date()
        let stamp = ISO8601DateFormatter()
        func commit(_ sha: String, _ subject: String, _ ago: TimeInterval) -> String {
            [sha + "0000000000000000000000000000000000", sha, "Sample Person", "sample@example.com",
             stamp.string(from: now.addingTimeInterval(-ago)), subject].joined(separator: "\u{1f}") + "\u{1e}"
        }
        return BranchChanges(
            scope: scope, root: "/sample/orchard-notes/.worktrees/tag-filter", branch: branch,
            headShort: "c3a91f2", base: "origin/main", compareTo: "abc", ahead: 4, behind: 1, files: files,
            commits: GitOutputParser.log(commit("c3a91f2", "Show the tag filter bar above the note list", 1800)
                                         + commit("91be07d", "Parse tags from the note body", 7200)
                                         + commit("5d2e4a8", "Keep a reverse index so removing a note is cheap", 26_000)
                                         + commit("0f7c6b1", "Move the old tag helpers out of the way", 90_000)),
            repoName: "orchard-notes", worktreeName: "tag-filter")
    }

    func diff(of file: ChangedFile, in changes: BranchChanges) async throws -> String { patch }
    func watchedFolders() async -> [String] { [] }
}

struct StandInSidebar: View {
    let lanes = ["Tag filter", "Sync engine", "Release notes", "Search ranking", "Import wizard", "Settings window"]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Lanes").font(.headline).padding(.horizontal, 14).padding(.top, 54).padding(.bottom, 8)
            ForEach(Array(lanes.enumerated()), id: \.offset) { index, name in
                HStack(spacing: 8) {
                    Image(systemName: "terminal").foregroundStyle(.secondary)
                    Text(name)
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(index == 0 ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.35) : .clear, in: .rect(cornerRadius: 6))
                .padding(.horizontal, 6)
            }
            Spacer()
        }
        .frame(width: 230)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

struct StandInTerminal: View {
    let lines = [
        "> Add a tag filter bar above the note list.",
        "",
        "I added TagFilterBar and wired it to TagIndex.",
        "Running the tests for the tagging module.",
        "",
        "  Test Suite 'TagIndexTests' passed (12 tests)",
        "  Test Suite 'TagParserTests' passed (9 tests)",
        "",
        "Done. The filter narrows the list as tags are chosen.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line).font(.system(.callout, design: .monospaced))
            }
            Spacer()
        }
        .padding(.top, 54).padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

struct Window: View {
    let model: ChangesInspectorModel
    let width: CGFloat
    let pullRequest: ChangesPullRequest

    var body: some View {
        HStack(spacing: 0) {
            StandInSidebar()
            Divider()
            StandInTerminal()
            Divider()
            ChangesInspectorView(model: model, pullRequest: pullRequest) { _ in }
                .frame(width: (width * 0.4).rounded())
                .padding(.top, 44)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .overlay(alignment: .top) {
            Rectangle().fill(.bar).frame(height: 44).overlay(alignment: .bottom) { Divider() }
        }
    }
}

@MainActor func render<V: View>(_ view: V, size: NSSize, dark: Bool, settle: () -> Void = {}) -> Data? {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    NSApp.appearance = appearance
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.appearance = appearance
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    settle()
    for _ in 0..<60 {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep.representation(using: .png, properties: [:])
}

@MainActor func draw(width: CGFloat, height: CGFloat, dark: Bool, selecting: String?) -> Data? {
    let model = ChangesInspectorModel(source: FixtureSource())
    let view = Window(model: model, width: width, pullRequest: .init(number: 42, state: .open, checks: .passing))
    defer { model.stop() }
    return render(view, size: NSSize(width: width, height: height), dark: dark) {
        model.start()
        model.selection = selecting
    }
}

/// The inspector column alone, at the width the column gives it.
@MainActor func drawColumn(_ source: ChangesSource, width: CGFloat, dark: Bool, selecting: String?,
                           pullRequest: ChangesPullRequest?, scope: ChangeScope = .allChanges) -> Data? {
    let model = ChangesInspectorModel(source: source)
    let view = ChangesInspectorView(model: model, pullRequest: pullRequest) { _ in }
        .overlay(alignment: .leading) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1) }
    defer { model.stop() }
    return render(view, size: NSSize(width: width, height: 720), dark: dark) {
        model.start()
        model.scope = scope
        if selecting != nil {
            for _ in 0..<20 { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
            model.selection = selecting
        }
    }
}

func save(_ png: Data?, _ name: String) {
    guard let png else { return print("could not draw \(name)") }
    let url = outputDirectory.appendingPathComponent(name + ".png")
    try? png.write(to: url)
    print(url.path)
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.count >= 4, arguments[1] == "--remote" {
    // A real read of a checkout on another Mac, to check the ssh path end to end.
    let checkout = RemoteCheckout(alias: arguments[2], folder: arguments[3])
    let source = RemoteChangesSource(checkout: checkout)
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        let start = Date()
        do {
            let changes = try await source.changes(scope: .allChanges)
            print("read in \(String(format: "%.2f", Date().timeIntervalSince(start)))s: \(changes.repoName) \(changes.branch ?? "detached") "
                  + "base \(changes.base ?? "none") ahead \(changes.ahead) behind \(changes.behind) "
                  + "\(changes.files.count) files \(changes.commits.count) commits")
            if let file = changes.files.first(where: { $0.status == .untracked }) ?? changes.files.first {
                let diff = try await source.diff(of: file, in: changes)
                print("diff of \(file.path) (\(file.status.title)): \(diff.split(separator: "\n").count) lines")
            }
            let again = Date()
            _ = try await source.changes(scope: .uncommitted)
            print("second read in \(String(format: "%.2f", Date().timeIntervalSince(again)))s")
        } catch {
            print("failed: \(error.localizedDescription) \(error)")
        }
        done.signal()
    }
    while done.wait(timeout: .now()) == .timedOut { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    MainActor.assumeIsolated {
        for dark in [false, true] {
            save(drawColumn(source, width: 320, dark: dark, selecting: nil, pullRequest: nil),
                 "remote-real-320-\(dark ? "dark" : "light")")
        }
    }
    exit(0)
}

let jobs: [(name: String, width: CGFloat, height: CGFloat, dark: Bool, select: String?)] = [
    ("changes-1200-light", 1200, 760, false, "Sources/Orchard/Tagging/TagIndex.swift"),
    ("changes-1200-dark", 1200, 760, true, "Sources/Orchard/Tagging/TagIndex.swift"),
    ("changes-summary-1200-light", 1200, 760, false, nil),
]

let pr = ChangesPullRequest(number: 1287, state: .open, checks: .passing)
let longBranch = "rod/feature/tag-filter-with-a-very-long-descriptive-branch-name"

/// Every width of one state side by side, as one image, with the columns' own edges shown.
@MainActor func sheet(_ make: () -> ChangesSource, dark: Bool, selecting: String?, pullRequest: ChangesPullRequest?) -> Data? {
    let widths: [CGFloat] = [240, 260, 320, 480]
    let models = widths.map { _ in ChangesInspectorModel(source: make()) }
    let view = HStack(alignment: .top, spacing: 16) {
        ForEach(Array(widths.enumerated()), id: \.offset) { index, width in
            ChangesInspectorView(model: models[index], pullRequest: pullRequest) { _ in }
                .frame(width: width, height: 720)
                .overlay { Rectangle().stroke(Color(nsColor: .separatorColor), lineWidth: 1) }
        }
    }
    .padding(16)
    .background(Color(nsColor: .underPageBackgroundColor))
    defer { models.forEach { $0.stop() } }
    return render(view, size: NSSize(width: widths.reduce(0, +) + 16 * 5, height: 752), dark: dark) {
        models.forEach { $0.start() }
        if let selecting {
            for _ in 0..<20 { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
            models.forEach { $0.selection = selecting }
        }
    }
}

MainActor.assumeIsolated {
    for job in jobs {
        save(draw(width: job.width, height: job.height, dark: job.dark, selecting: job.select), job.name)
    }
    let states: [(String, () -> ChangesSource, String?, ChangesPullRequest?)] = [
        ("clean", { FixtureSource(fixture: .clean) }, nil, nil),
        ("populated-diff", { FixtureSource(fixture: .populated) }, "Sources/Orchard/Tagging/TagIndex.swift", pr),
        ("commits-only", { FixtureSource(fixture: .commitsOnly, branch: longBranch) }, nil,
         ChangesPullRequest(number: 1287, state: .draft, checks: .pending)),
        ("unreachable", { FixtureSource(fixture: .unreachable) }, nil, nil),
    ]
    for (name, make, selecting, pullRequest) in states {
        for dark in [false, true] {
            let tone = dark ? "dark" : "light"
            save(sheet(make, dark: dark, selecting: selecting, pullRequest: pullRequest), "sheet-\(name)-\(tone)")
            if CommandLine.arguments.contains("--columns") {
                for width: CGFloat in [260, 320, 480] {
                    save(drawColumn(make(), width: width, dark: dark, selecting: selecting, pullRequest: pullRequest),
                         "\(name)-\(Int(width))-\(tone)")
                }
            }
        }
    }
}

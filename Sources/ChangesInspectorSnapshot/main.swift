import AppKit
import DevMateCore
import DevMateGit
import DevMateUI
import SwiftUI

// Draws the Changes inspector offscreen from a made-up repository and writes
// PNGs. It opens no visible window, runs no git and reads no real folder.
// Usage: ChangesInspectorSnapshot <output-directory>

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

struct FixtureSource: ChangesSource {
    func changes(scope: ChangeScope) async throws -> BranchChanges {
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
        let files = scope == .allChanges ? all : Array(all.filter { ["README.md", "Sources/Orchard/Tagging/TagIndex.swift", "Sources/OrchardApp/TagFilterBar.swift"].contains($0.path) })
        let now = Date()
        let stamp = ISO8601DateFormatter()
        func commit(_ sha: String, _ subject: String, _ ago: TimeInterval) -> String {
            [sha + "0000000000000000000000000000000000", sha, "Sample Person", "sample@example.com",
             stamp.string(from: now.addingTimeInterval(-ago)), subject].joined(separator: "\u{1f}") + "\u{1e}"
        }
        return BranchChanges(
            scope: scope, root: "/sample/orchard-notes/.worktrees/tag-filter", branch: "feature/tag-filter",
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

@MainActor func draw(width: CGFloat, height: CGFloat, dark: Bool, selecting: String?) -> Data? {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    NSApp.appearance = appearance
    let model = ChangesInspectorModel(source: FixtureSource())
    let view = Window(model: model, width: width, pullRequest: .init(number: 42, state: .open, checks: .passing))
        .frame(width: width, height: height)
    let size = NSSize(width: width, height: height)
    let host = NSHostingView(rootView: view)
    host.appearance = appearance
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    model.start()
    model.selection = selecting
    for _ in 0..<60 {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    model.stop()
    return rep.representation(using: .png, properties: [:])
}

let jobs: [(name: String, width: CGFloat, height: CGFloat, dark: Bool, select: String?)] = [
    ("changes-1200-light", 1200, 760, false, "Sources/Orchard/Tagging/TagIndex.swift"),
    ("changes-1200-dark", 1200, 760, true, "Sources/Orchard/Tagging/TagIndex.swift"),
    ("changes-1600-light", 1600, 900, false, "Sources/Orchard/Tagging/TagIndex.swift"),
    ("changes-1600-dark", 1600, 900, true, "Sources/Orchard/Tagging/TagIndex.swift"),
    ("changes-summary-1200-light", 1200, 760, false, nil),
]

MainActor.assumeIsolated {
    for job in jobs {
        if let png = draw(width: job.width, height: job.height, dark: job.dark, selecting: job.select) {
            let url = outputDirectory.appendingPathComponent(job.name + ".png")
            try? png.write(to: url)
            print(url.path)
        }
    }
}

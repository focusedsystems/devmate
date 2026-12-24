import AppKit
import DevMateCore
import DevMateGit
@testable import DevMateUI
import SwiftUI
import XCTest

@MainActor
final class ChangeQuickLookTests: XCTestCase {
    /// Made-up files; `long.txt` has more lines than the pane under the list draws.
    struct Fixture: ChangesSource {
        var clean = false
        func changes(scope: ChangeScope) async throws -> BranchChanges {
            let log = (1...12).map { n in
                "\(n)\u{1f}abc12\(n % 10)\(n % 7)\u{1f}Example\u{1f}dev@example.com\u{1f}2026-01-\(String(format: "%02d", n))T00:00:00Z\u{1f}Example commit number \(n)"
            }.joined(separator: "\u{1e}") + "\u{1e}"
            return BranchChanges(scope: scope, root: "/r/example-service", branch: "main", base: "origin/main", behind: clean ? 137 : 0,
                                 files: clean ? [] : [
                                    ChangedFile(path: "README.md", status: .modified, insertions: 5, deletions: 0),
                                    ChangedFile(path: "Sources/App/Greeting.swift", status: .modified, insertions: 15, deletions: 5),
                                    ChangedFile(path: "Sources/App/long.txt", status: .added, insertions: 5000, deletions: 0),
                                 ], recentCommits: GitOutputParser.log(log))
        }
        func diff(of file: ChangedFile, in changes: BranchChanges) async throws -> String {
            let head = "diff --git a/\(file.path) b/\(file.path)\n--- a/\(file.path)\n+++ b/\(file.path)\n"
            if file.path.hasSuffix("long.txt") {
                return head + "@@ -0,0 +1,5000 @@\n" + (1...5000).map { "+line \($0)" }.joined(separator: "\n") + "\n"
            }
            return head + (0..<4).map { block in
                let at = block * 40 + 1
                return "@@ -\(at),6 +\(at),7 @@ func example\(block)()\n     let name = \"example\"\n-    let count = \(block)\n"
                    + "+    let count = \(block + 1) // one more than before\n+    print(\"hello, \\(name)\", count)\n     return count\n }\n"
            }.joined()
        }
        func watchedFolders() async -> [String] { [] }
        func commit(_ sha: String) async throws -> CommitDetail {
            let all = try await changes(scope: .allChanges)
            guard let commit = all.recentCommits.first(where: { $0.sha == sha }), sha != "3" else {
                throw RepoError.gitFailed(command: "show", message: "gone")
            }
            let diffs = try await [all.files.last ?? ChangedFile(path: "Sources/App/long.txt", status: .added),
                                   ChangedFile(path: "Sources/App/Greeting.swift", status: .modified)].asyncMap { try await diff(of: $0, in: all) }
            return CommitDetail(commit: commit, body: "Greets each example by name, so a log line says which one it came from.\n\nThe count starts at one.",
                                committer: "Example Reviewer", committedAt: commit.date, parents: ["0123456789abcdef"],
                                refs: ["HEAD -> main", "tag: v1"], diff: diffs.reversed().joined(),
                                webAddress: "https://example.com/commit/\(sha)")
        }
    }

    private func model(choosing path: String? = nil, clean: Bool = false) async throws -> ChangesInspectorModel {
        let model = ChangesInspectorModel(source: Fixture(clean: clean))
        model.start()
        try await wait { model.changes != nil }
        if let path {
            model.selection = path
            try await wait { model.diffPhase == .ready }
        }
        return model
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }

    func testStepsThroughFilesInTheOutlinesOrderAndStopsAtTheEnds() async throws {
        let model = try await model()
        let order = model.filesInOrder.map(\.path)
        XCTAssertEqual(Set(order), ["README.md", "Sources/App/Greeting.swift", "Sources/App/long.txt"])
        XCTAssertNil(model.file(1), "nothing chosen, nowhere to step from")
        model.selection = order[0]
        XCTAssertNil(model.file(-1))
        try await wait { model.diffPhase == .ready }
        XCTAssertTrue(try XCTUnwrap(model.diff.hunks.first).patchText.hasPrefix("@@ -1,6 +1,7 @@ func example0()\n     let name"))
        XCTAssertTrue(try XCTUnwrap(model.diff.hunks.first).patchText.contains("\n-    let count = 0\n+    let count = 1"))
        model.stepFile(1); model.stepFile(1); model.stepFile(1)
        XCTAssertEqual(model.selection, order[2])
        model.stop()
    }

    func testTheWindowShowsAllOfALongDiffAndThePaneIsCappedAgainAfterwards() async throws {
        let model = try await model(choosing: "Sources/App/long.txt")
        XCTAssertEqual(model.diff.omittedRows, 5000 - PreparedDiff.rowCap)
        model.showsWholeDiff = true
        try await wait { model.diff.omittedRows == 0 }
        XCTAssertEqual(model.diff.hunks.first?.rows.count, 5000)
        model.showsWholeDiff = false
        model.selection = "README.md"
        model.selection = "Sources/App/long.txt"
        try await wait { model.diff.omittedRows > 0 }
        model.stop()
    }

    func testThePanelIsNamedForItsFileAndFollowsTheSelection() async throws {
        let model = try await model(choosing: "README.md")
        let panel = ChangeQuickLook().makePanel(model)
        settle(panel)
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.canBecomeMain, "the app's own window stays the main one")
        XCTAssertEqual(panel.title, "README.md")
        XCTAssertEqual(panel.contentView?.frame.width, ChangeQuickLook.startSize.width)
        model.selection = "Sources/App/Greeting.swift"
        settle(panel)
        XCTAssertEqual(panel.title, "Greeting.swift")
        panel.close()
        model.stop()
    }

    func testTheDiffIsInOnePlaceAtATime() async throws {
        let model = try await model(choosing: "README.md")
        XCTAssertFalse(model.diffIsElsewhere)
        model.quickLookIsOpen = true
        XCTAssertTrue(model.diffIsElsewhere, "the window has it, not the pane under the list")
        model.selection = nil
        XCTAssertFalse(model.diffIsElsewhere, "with no file chosen the pane has the commits")
        model.stop()
    }

    func testTheDiffsPlaceStaysKnownWhileItsPaneIsAway() throws {
        func height(showsBottom: Bool) throws -> CGFloat {
            let anchor = ChangesPaneAnchor()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ResizableSplit(showsBottom: showsBottom, place: anchor) { Color.gray } bottom: { Color.blue })
            settle(window)
            XCTAssertTrue(anchor.window === window)
            return try XCTUnwrap(anchor.view).frame.height
        }
        let shown = try height(showsBottom: true)
        XCTAssertGreaterThan(shown, 250)
        XCTAssertLessThan(shown, 400)
        XCTAssertEqual(try height(showsBottom: false), shown, accuracy: 1)
    }

    func testALongLineScrollsSideways() throws {
        func scroller(_ line: String, rows: Int = 200, name: String? = nil) throws -> (NSScrollView, NSWindow) {
            // The long line is far down, where no row is drawn yet.
            let text = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -0,0 +1,\(rows) @@\n"
                + (1..<rows).map { "+line \($0)\n" }.joined() + "+\(line)\n"
            let diff = DiffPreparation.prepare(text, file: ChangedFile(path: "a.txt", status: .modified))
            struct Host: View {
                let diff: PreparedDiff
                @FocusState var focus: ChangesInspectorView.Pane?
                var body: some View { DiffRows(diff: diff, focus: -1, paneFocus: $focus) }
            }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = NSHostingView(rootView: Host(diff: diff))
            settle(window)
            func find(_ view: NSView) -> NSScrollView? { (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first }
            return (try XCTUnwrap(find(try XCTUnwrap(window.contentView))), window)
        }
        let (short, first) = try scroller("short")
        XCTAssertEqual(try XCTUnwrap(short.documentView).frame.width, short.contentView.bounds.width, accuracy: 1, "nothing to scroll to")
        first.setContentSize(NSSize(width: 620, height: 300))
        settle(first)
        XCTAssertGreaterThan(short.contentView.bounds.width, 590)
        XCTAssertEqual(try XCTUnwrap(short.documentView).frame.width, short.contentView.bounds.width, accuracy: 1, "follows the column's width")
        let (long, second) = try scroller(String(repeating: "x", count: 200) + "END", rows: 5)
        let document = try XCTUnwrap(long.documentView)
        XCTAssertGreaterThan(document.frame.width, 203 * 7)
        let (deep, third) = try scroller(String(repeating: "x", count: 200) + "END")
        XCTAssertEqual(try XCTUnwrap(deep.documentView).frame.width, document.frame.width, accuracy: 1, "known before the row is drawn")
        if let path = ProcessInfo.processInfo.environment["CHANGES_RENDER_DIR"] {
            document.scroll(NSPoint(x: document.frame.width, y: 0))
            settle(second)
            try png(try XCTUnwrap(second.contentView)).write(to: URL(fileURLWithPath: path).appendingPathComponent("sideways.png"))
        }
        withExtendedLifetime((first, third)) {}
    }

    func testTheLightboxStepsThroughTheListedCommits() async throws {
        let source = Fixture(clean: true)
        let commits = try await source.changes(scope: .allChanges).recentCommits
        let model = CommitLightboxModel(commits: commits, showing: commits[1].sha, source: source)
        XCTAssertEqual(model.index, 1)
        model.step(-1)
        XCTAssertFalse(model.canStep(-1))
        model.step(-1)
        try await wait { if case .ready = model.phase { true } else { false } }
        guard case .ready(let detail, let patch) = model.phase else { return XCTFail("not read") }
        XCTAssertEqual(detail.commit.sha, commits[0].sha, "the last commit asked for is the one shown")
        XCTAssertEqual(patch.files.map(\.displayPath), ["Sources/App/Greeting.swift", "Sources/App/long.txt"])
        model.step(1); model.step(1)
        try await wait { if case .failed = model.phase { true } else { false } }
        model.step(1)
        try await wait { if case .ready = model.phase { true } else { false } }
    }

    func testThePaneIsMeasuredOnlyWhileItsWindowIsOnScreen() {
        let anchor = ChangesPaneAnchor()
        XCTAssertNil(anchor.screenFrame)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Color.clear.background { ChangesPaneAnchorView(anchor: anchor) })
        settle(window)
        XCTAssertTrue(anchor.window === window)
        XCTAssertNil(anchor.screenFrame, "never shown, so there is nothing to grow out of")
    }

    /// Pictures of the window, the list and a clean checkout, light and dark.
    /// Never on screen, and only when CHANGES_RENDER_DIR names a folder.
    func testRender() async throws {
        guard let path = ProcessInfo.processInfo.environment["CHANGES_RENDER_DIR"] else { throw XCTSkip("set CHANGES_RENDER_DIR") }
        let out = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for (suffix, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let model = try await model(choosing: "Sources/App/Greeting.swift")
            let panel = ChangeQuickLook().makePanel(model)
            panel.appearance = NSAppearance(named: name)
            settle(panel)
            try png(try XCTUnwrap(panel.contentView)).write(to: out.appendingPathComponent("window-\(suffix).png"))
            panel.close()
            try column(model, name).write(to: out.appendingPathComponent("list-\(suffix).png"))
            model.quickLookIsOpen = true
            try column(model, name).write(to: out.appendingPathComponent("list-window-open-\(suffix).png"))
            let clean = try await self.model(clean: true)
            try column(clean, name).write(to: out.appendingPathComponent("clean-\(suffix).png"))
            clean.stop(); model.stop()
            let source = Fixture(clean: true)
            let commits = try await source.changes(scope: .allChanges).recentCommits
            let box = CommitLightboxModel(commits: commits, showing: commits[1].sha, source: source)
            try await wait { if case .ready = box.phase { true } else { false } }
            let light = CommitLightbox().makePanel(box, frame: NSRect(x: 0, y: 0, width: 1400, height: 900), corner: CommitLightbox.windowCorner)
            light.appearance = NSAppearance(named: name)
            settle(light)
            try png(try XCTUnwrap(light.contentView)).write(to: out.appendingPathComponent("commit-\(suffix).png"))
        }
    }

    private func column(_ model: ChangesInspectorModel, _ appearance: NSAppearance.Name) throws -> Data {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: ChangesInspectorView(model: model))
        settle(window)
        return try png(try XCTUnwrap(window.contentView))
    }

    private func settle(_ window: NSWindow) {
        let end = Date().addingTimeInterval(0.8)
        while Date() < end {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func png(_ view: NSView) throws -> Data {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}

private extension Array where Element: Sendable {
    func asyncMap<T>(_ body: (Element) async throws -> T) async rethrows -> [T] {
        var result: [T] = []
        for element in self { result.append(try await body(element)) }
        return result
    }
}

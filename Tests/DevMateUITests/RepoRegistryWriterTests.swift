import DevMateCore
import DevMateGit
@testable import DevMateUI
import XCTest

@MainActor
final class RepoRegistryWriterTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("registry-writer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "registry-writer-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private final class Calls { var stopped: [String] = []; var tracked: [String] = [] }

    private func model(writer: RepoRegistryWriter?) -> RepoWorkspaceModel {
        let repo = DevRepo(id: "example/one", name: "one", path: root.appendingPathComponent("one").path,
                           remote: "example/one", provider: .github)
        let source = RegistryRepoSource(bundleID: "com.example.registry-writer",
                                        fallback: RepoCatalog(sections: [RepoSection(name: "Apps", repos: [repo])]),
                                        directory: root.appendingPathComponent("registry", isDirectory: true),
                                        lastGoodFile: root.appendingPathComponent("cache/last-good.json"))
        let model = RepoWorkspaceModel(source: source, slots: RepoWorkspaceSlots(registry: writer), defaults: defaults)
        model.reloadRecords()
        return model
    }

    func testWithoutAWriterTheListIsReadOnly() {
        let model = model(writer: nil)
        XCTAssertFalse(model.canChangeRegistry)
        XCTAssertFalse(model.needsCodeLocation)
    }

    func testFirstRunAsksOnceAndRemembersNotNow() {
        let calls = Calls()
        let writer = RepoRegistryWriter(stopTracking: { calls.stopped.append($0.id) }, track: { calls.tracked += $0.map(\.id) })
        let model = model(writer: writer)
        XCTAssertTrue(model.needsCodeLocation)
        model.dismissCodePrompt()
        XCTAssertFalse(model.needsCodeLocation)
        XCTAssertFalse(self.model(writer: writer).needsCodeLocation)
    }

    func testScanFindsNewClonesAndTrackingHandsThemToTheWriter() async throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("code/new/.git"), withIntermediateDirectories: true)
        let calls = Calls()
        let writer = RepoRegistryWriter(stopTracking: { calls.stopped.append($0.id) }, track: { calls.tracked += $0.map(\.id) })
        let model = model(writer: writer)
        model.setCodeFolders([root.appendingPathComponent("code").path])
        for _ in 0..<200 where model.foundClones.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.foundClones.map(\.name), ["new"])
        XCTAssertEqual(model.foundClones.first?.provider, .local)
        await model.track(model.foundClones)
        XCTAssertEqual(calls.tracked.count, 1)
        XCTAssertTrue(model.foundClones.isEmpty)
        XCTAssertFalse(model.needsCodeLocation)
    }

    func testStopTrackingCallsTheWriterAndLeavesTheFolder() async throws {
        let calls = Calls()
        let folder = root.appendingPathComponent("one")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let writer = RepoRegistryWriter(stopTracking: { calls.stopped.append($0.id) }, track: { _ in })
        let model = model(writer: writer)
        await model.stopTracking(model.allRepos[0])
        XCTAssertEqual(calls.stopped, ["example/one"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testChartBarsRankAndCap() {
        let counts = (1...9).map { DevelopmentStats.Count(label: "r\($0)", value: 10 - $0) }
        let bars = DevChartBar.ranked(counts)
        XCTAssertEqual(bars.count, 6)
        XCTAssertEqual(bars.first?.label, "r1")
    }
}

final class ChangedFilesWithheldTests: XCTestCase {
    func testWithheldPathsAreDroppedAndCounted() {
        let changes = [
            DevCommitChange(path: "/Sources/App.swift", kind: .modified),
            DevCommitChange(path: "/private/notes.md", kind: .added),
            DevCommitChange(path: "/docs/Private/readme.md", kind: .removed),
        ]
        let result = DevelopmentModel.withholding(changes, withheld: WithheldPaths(folderNames: ["private"]))
        XCTAssertEqual(result.files.map(\.path), ["/Sources/App.swift"])
        XCTAssertEqual(result.withheldFiles, 2)
        let none = DevelopmentModel.withholding(changes, withheld: .none)
        XCTAssertEqual(none.files.count, 3)
        XCTAssertEqual(none.withheldFiles, 0)
    }
}

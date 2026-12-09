import CoreServices
import DevMateCore
import SwiftUI
import XCTest
@testable import DevMateUI

@MainActor
final class ProjectsLastGapsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "devmate.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeModel(_ provider: FakeProvider) -> ProjectsModel {
        ProjectsModel(provider: provider, configuration: ProjectsConfiguration(containers: ["alpha"]), defaults: defaults)
    }

    private func until(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out", file: file, line: line)
    }

    // MARK: Due column

    func testTheTableHasADueColumnAmongElevenUniqueOnes() {
        XCTAssertEqual(WorkItemTable.columnIDs.count, 11)
        XCTAssertEqual(Set(WorkItemTable.columnIDs).count, 11)
        XCTAssertEqual(WorkItemTable.columnIDs.last, "due")
    }

    func testSortingByDueRoundTripsAndPutsUndatedLast() {
        let sort = WorkItemSort(column: .due, ascending: true)
        XCTAssertEqual(WorkItemSort(comparator: sort.comparator).column, .due)
        XCTAssertEqual(WorkItemSort(stored: sort.stored), sort)
        let soon = WorkItem(container: "alpha", number: 1, title: "a", isOpen: true, stateName: "Active",
                            dueDate: Date(timeIntervalSince1970: 100))
        let none = WorkItem(container: "alpha", number: 2, title: "b", isOpen: true, stateName: "Active")
        XCTAssertEqual([none, soon].sorted(using: sort.comparator).map(\.number), [1, 2])
    }

    func testHidingTheDueColumnIsSavedForTheNextLaunch() {
        let model = makeModel(FakeProvider())
        model.columnCustomization[visibility: "due"] = .hidden
        let again = makeModel(FakeProvider())
        XCTAssertEqual(again.columnCustomization[visibility: "due"], .hidden)
    }

    func testOverdueNeedsAnOpenItemPastItsDueDay() {
        let now = Date()
        let past = WorkItem(container: "a", number: 1, title: "t", isOpen: true, stateName: "Active",
                            dueDate: now.addingTimeInterval(-3 * 86_400))
        var closed = past
        closed.isOpen = false
        let today = WorkItem(container: "a", number: 2, title: "t", isOpen: true, stateName: "Active", dueDate: now)
        XCTAssertTrue(WorkDue.isOverdue(past, now: now))
        XCTAssertFalse(WorkDue.isOverdue(closed, now: now))
        XCTAssertFalse(WorkDue.isOverdue(today, now: now))
    }

    // MARK: Lightbox attachments

    func testTheLightboxReadsAttachmentsWhenTheProviderHasThem() async {
        let provider = FakeProvider()
        provider.extraFeatures = [.attachments]
        provider.rows = [WorkItem(container: "alpha", number: 1, title: "One", isOpen: true, stateName: "Active")]
        provider.attachmentList = [WorkAttachment(id: "f", name: "log.txt", url: "https://files.example.com/log.txt", size: 12)]
        let model = makeModel(provider)
        model.openLightbox("alpha#1")
        await until { model.lightboxAttachments["alpha#1"] != nil }
        XCTAssertEqual(model.lightboxAttachments["alpha#1"]?.map(\.name), ["log.txt"])
    }

    func testTheLightboxSkipsAttachmentsWithoutTheFeature() async {
        let provider = FakeProvider()
        provider.rows = [WorkItem(container: "alpha", number: 1, title: "One", isOpen: true, stateName: "Active")]
        provider.attachmentList = [WorkAttachment(id: "f", name: "log.txt", url: "https://files.example.com/log.txt")]
        let model = makeModel(provider)
        model.openLightbox("alpha#1")
        await until { model.isLightboxFull("alpha#1") }
        XCTAssertNil(model.lightboxAttachments["alpha#1"])
    }

    // MARK: Downloads

    func testADownloadIsSignedByTheProvider() async throws {
        let attachment = WorkAttachment(id: "f", name: "log.txt", url: "https://files.example.com/log.txt")
        let request = try await WorkAttachmentDownload.request(for: attachment, provider: FakeProvider())
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
        let local = WorkAttachment(id: "g", name: "x", url: "file:///etc/hosts")
        do {
            _ = try await WorkAttachmentDownload.request(for: local, provider: FakeProvider())
            XCTFail("a file address is not downloaded")
        } catch {}
    }

    func testDownloadsNeverOverwriteAndKeepTheExtension() {
        let folder = URL(fileURLWithPath: "/tmp/downloads", isDirectory: true)
        let taken: Set<String> = ["/tmp/downloads/log.txt", "/tmp/downloads/log 2.txt"]
        let url = WorkAttachmentDownload.destination(for: "log.txt", in: folder) { taken.contains($0.path) }
        XCTAssertEqual(url.lastPathComponent, "log 3.txt")
        XCTAssertEqual(WorkAttachmentDownload.fileName("../../etc/passwd"), "-..-etc-passwd")
        XCTAssertEqual(WorkAttachmentDownload.fileName(".hidden"), "hidden")
        XCTAssertEqual(WorkAttachmentDownload.fileName("  "), "Attachment")
    }

    func testARedirectToAnotherOriginDropsTheSignIn() {
        let original = URL(string: "https://dev.example.com/a")
        func followed(_ target: String) -> String? {
            var request = URLRequest(url: URL(string: target)!)
            request.setValue("Bearer test", forHTTPHeaderField: "Authorization")
            return WorkAttachmentDownload.follow(request, from: original).value(forHTTPHeaderField: "Authorization")
        }
        XCTAssertEqual(followed("https://dev.example.com/b"), "Bearer test")
        XCTAssertNil(followed("https://storage.example.net/b"))
        XCTAssertNil(followed("http://dev.example.com/b"))
        XCTAssertNil(followed("https://dev.example.com:8443/b"))
    }

    func testADownloadedFileIsQuarantined() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-q-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("log.txt")
        try Data("hello".utf8).write(to: file)
        try WorkAttachmentDownload.place(file, source: URL(string: "https://files.example.com/log.txt"), agent: "DevMate Tests")
        let size = getxattr(file.path, "com.apple.quarantine", nil, 0, 0, 0)
        XCTAssertGreaterThan(size, 0, "the quarantine attribute is set")
        let properties = try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        XCTAssertEqual(properties?[kLSQuarantineAgentNameKey as String] as? String, "DevMate Tests")
        XCTAssertEqual(properties?[kLSQuarantineTypeKey as String] as? String, kLSQuarantineTypeWebDownload as String)
    }

    func testAFileThatCannotBeQuarantinedIsRemoved() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-missing-\(UUID().uuidString)")
        XCTAssertThrowsError(try WorkAttachmentDownload.place(missing, source: nil, agent: "DevMate Tests"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }
}

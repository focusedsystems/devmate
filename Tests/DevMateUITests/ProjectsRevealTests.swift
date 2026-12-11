import DevMateCore
import XCTest
@testable import DevMateUI

/// A link or reference to a work item opens it in the Projects view, selected
/// in the list, and the app is asked to show that view; only an app without
/// one gets the lightbox.
@MainActor
final class ProjectsRevealTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "devmate.tests.reveal." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func items() -> [WorkItem] {
        [WorkItem(container: "alpha", number: 1, title: "One", tags: [WorkTag(name: "bug")], url: "https://example.com/1"),
         WorkItem(container: "beta", number: 2, title: "Two", url: "https://example.com/2")]
    }

    /// A model over `items()`, with the app's Projects view counted each
    /// time it is asked for.
    private func makeModel(rows extra: [WorkItem] = [], showsProjects: Bool = true) -> (ProjectsModel, Counter) {
        let provider = FakeProvider()
        provider.rows = items() + extra
        let model = ProjectsModel(provider: provider,
                                  configuration: ProjectsConfiguration(containers: ["alpha", "beta"]),
                                  defaults: defaults)
        model.setItemsForTesting(items())
        let shown = Counter()
        if showsProjects { model.onShowProjects = { shown.count += 1 } }
        return (model, shown)
    }

    final class Counter { var count = 0 }

    private func until(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out", file: file, line: line)
    }

    func testALinkOpensTheItemInProjectsNotTheLightbox() {
        let (model, shown) = makeModel()
        model.mode = .board
        model.query.tag = "bug"
        XCTAssertTrue(model.reveal(url: URL(string: "https://items.example.com/beta/2")!))
        XCTAssertNil(model.lightbox, "no overlay over the view the person was in")
        XCTAssertEqual(model.selectedItemID, "beta#2")
        XCTAssertEqual(model.mode, .recent, "a list that holds it")
        XCTAssertNil(model.query.tag, "filters that hid it are cleared")
        XCTAssertEqual(shown.count, 1, "the app is asked to show Projects")
    }

    func testOpenLightboxFromOutsideRevealsWhenTheAppHasProjects() {
        let (model, shown) = makeModel()
        model.openLightbox("alpha#1")
        XCTAssertNil(model.lightbox)
        XCTAssertEqual(model.selectedItemID, "alpha#1")
        XCTAssertEqual(shown.count, 1)
    }

    func testAnAppWithoutProjectsStillGetsTheLightbox() {
        let (model, _) = makeModel(showsProjects: false)
        model.openLightbox("alpha#1")
        XCTAssertEqual(model.lightbox?.current, "alpha#1")
        model.closeLightbox()
        model.reveal("beta#2")
        XCTAssertEqual(model.lightbox?.current, "beta#2")
    }

    func testAnExplicitLightboxRequestStillOpensIt() {
        let (model, shown) = makeModel()
        model.presentLightbox("alpha#1")
        XCTAssertEqual(model.lightbox?.current, "alpha#1")
        XCTAssertEqual(shown.count, 0)
    }

    func testAnItemNoListHoldsIsReadThenSelected() async {
        let hidden = WorkItem(container: "beta", number: 77, title: "Hidden", url: "https://example.com/77")
        let (model, shown) = makeModel(rows: [hidden])
        model.reveal(container: "beta", number: 77)
        XCTAssertEqual(model.revealing, "beta#77", "the detail says it is reading")
        await until { model.selectedItemID == "beta#77" }
        XCTAssertNil(model.revealing)
        XCTAssertEqual(model.selectedItem?.title, "Hidden")
        XCTAssertEqual(shown.count, 1)
    }

    func testTheHostsContainerWinsOverAGuessedOne() async {
        // Found whichever container is asked, and the host says which one
        // holds it, as Azure DevOps does for a work item id.
        let provider = FakeProvider()
        provider.rows = [WorkItem(container: "beta", number: 9, title: "Found", url: "https://example.com/9")]
        provider.findsInAnyContainer = true
        let model = ProjectsModel(provider: provider, configuration: ProjectsConfiguration(containers: ["alpha", "beta"]),
                                  defaults: defaults)
        model.onShowProjects = {}
        model.reveal(container: "alpha", number: 9)
        await until { model.selectedItemID == "beta#9" }
        XCTAssertEqual(model.selectedItem?.title, "Found")
        XCTAssertNil(model.revealing)
    }

    func testAnItemThatCannotBeReadSaysWhy() async {
        let (model, _) = makeModel()
        model.reveal(container: "beta", number: 404)
        await until { model.revealError != nil }
        XCTAssertEqual(model.revealing, "beta#404")
        XCTAssertNil(model.lightbox)
    }

    func testAnAzureBoardsReferenceIsFound() async {
        let (model, shown) = makeModel()
        let found = await model.reveal(reference: "AB#" + "2")
        XCTAssertTrue(found)
        XCTAssertEqual(model.selectedItemID, "beta#2")
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(ProjectsModel.plainReference(" ab#" + "5 "), "#5")
        XCTAssertEqual(ProjectsModel.plainReference("owner/repo#5"), "owner/repo#5")
    }

    func testAnAddressThatIsNotAnItemIsLeftToTheCaller() {
        let (model, shown) = makeModel()
        XCTAssertFalse(model.reveal(url: URL(string: "https://example.org/elsewhere")!))
        XCTAssertEqual(shown.count, 0)
        XCTAssertNil(model.selectedItemID)
    }

    func testTheDetailWalksBackAndForwardThroughLinkedItems() {
        let (model, _) = makeModel()
        model.selectedItemID = "alpha#1"
        XCTAssertFalse(model.canGoBackInDetail)
        model.navigate(to: "beta#2")
        XCTAssertEqual(model.selectedItemID, "beta#2")
        XCTAssertTrue(model.canGoBackInDetail)
        model.detailBack()
        XCTAssertEqual(model.selectedItemID, "alpha#1")
        XCTAssertTrue(model.canGoForwardInDetail)
        model.detailForward()
        XCTAssertEqual(model.selectedItemID, "beta#2")
        // Choosing a row in the list leaves the trail behind.
        model.selectedItemID = "alpha#1"
        XCTAssertFalse(model.canGoBackInDetail)
        XCTAssertFalse(model.canGoForwardInDetail)
    }

    func testALinkInTheDetailSelectsTheItemInPlace() {
        let (model, shown) = makeModel()
        model.selectedItemID = "alpha#1"
        XCTAssertTrue(model.openFromDetail(URL(string: "https://example.com/2")!))
        XCTAssertEqual(model.selectedItemID, "beta#2")
        XCTAssertNil(model.lightbox)
        XCTAssertEqual(shown.count, 0, "already in Projects")
        var foreign: URL?
        model.onOpenForeign = { foreign = $0; return true }
        XCTAssertTrue(model.openFromDetail(URL(string: "https://example.org/pull/3")!))
        XCTAssertEqual(foreign?.absoluteString, "https://example.org/pull/3")
    }

    func testOpenInProjectsFromTheLightboxShowsProjects() {
        let (model, shown) = makeModel()
        model.presentLightbox("beta#2")
        model.showInList("beta#2")
        XCTAssertNil(model.lightbox)
        XCTAssertEqual(model.selectedItemID, "beta#2")
        XCTAssertEqual(shown.count, 1)
    }
}

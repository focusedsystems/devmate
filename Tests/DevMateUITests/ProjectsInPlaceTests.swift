import AppKit
import DevMateCore
import XCTest
@testable import DevMateUI

/// A host that numbers versions and lets a test change an item behind the
/// model's back.
private final class VersionedHost: ProjectsProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [WorkItem.ID: WorkItem] = [:]
    private var sent: [WorkItemChange] = []
    private var beforeApply: [(inout WorkItem) -> Void] = []
    let listed: [WorkItem]

    init(_ items: [WorkItem]) {
        listed = items
        for item in items { rows[item.id] = item; rows[item.id]?.revision = 1 }
    }

    var vocabulary: ProjectsVocabulary { .generic }
    var features: ProjectFeatures { [.edit, .tags, .people, .plans, .fields, .assignedItems] }
    var changes: [WorkItemChange] { lock.withLock { sent } }
    func now(_ id: WorkItem.ID) -> WorkItem { lock.withLock { rows[id]! } }

    func touch(_ id: WorkItem.ID, _ change: (inout WorkItem) -> Void) {
        lock.withLock { change(&rows[id]!); rows[id]!.revision! += 1 }
    }

    /// Runs just before the next change is applied, after it was checked.
    func race(_ change: @escaping (inout WorkItem) -> Void) { lock.withLock { beforeApply.append(change) } }

    func items(in container: String) async throws -> [WorkItem] { listed.filter { $0.container == container } }
    func assignedItems() async throws -> [WorkItem] { listed }
    func item(container: String, number: Int) async throws -> WorkItem {
        guard let row = lock.withLock({ rows["\(container)#\(number)"] }) else { throw ProjectsProviderError("No such item.") }
        return row
    }
    func apply(_ change: WorkItemChange, to item: WorkItem) async throws {
        try lock.withLock {
            if !beforeApply.isEmpty { beforeApply.removeFirst()(&rows[item.id]!); rows[item.id]!.revision! += 1 }
            guard change.ifRevision == rows[item.id]!.revision else { throw WorkItemChangedError() }
            sent.append(change)
            rows[item.id] = rows[item.id]!.applying(change)
            rows[item.id]!.revision! += 1
        }
    }
}

@MainActor
final class ProjectsInPlaceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "devmate.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func until(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out", file: file, line: line)
    }

    private func item(_ container: String, _ number: Int, kind: String = "Task", title: String? = nil, parent: Int? = nil) -> WorkItem {
        var item = WorkItem(container: container, number: number, title: title ?? "Item \(number)", stateName: "Active",
                            people: [WorkPerson(id: "me")], body: "Old text", kind: kind, priority: 2)
        item.parentNumber = parent
        return item
    }

    private func open(_ items: [WorkItem], rollup: String? = nil) async -> (ProjectsModel, VersionedHost) {
        let host = VersionedHost(items)
        let containers = Array(Set(items.map(\.container))).sorted()
        let model = ProjectsModel(provider: host, configuration: ProjectsConfiguration(containers: containers, rollupType: rollup),
                                  defaults: defaults)
        model.setPersonForTesting("me")
        model.load(force: true)
        await until { !model.isLoading && model.items.count == items.count && model.assignedLoaded }
        model.selectedItemID = items[0].id
        await until { model.detail?.revision != nil }
        return (model, host)
    }

    // MARK: Editing

    func testOneFieldIsSavedAlone() async {
        let (model, host) = await open([item("alpha", 1)])
        model.beginEdit(.title, of: model.detail!)
        model.beginEdit(.body, of: model.detail!)
        model.setDraft("  New title ", for: .title, of: "alpha#1")
        model.setDraft("New text", for: .body, of: "alpha#1")
        await model.saveEdit(.title, of: model.detail!)
        XCTAssertEqual(host.changes, [WorkItemChange(title: "New title", ifRevision: 1)])
        XCTAssertNil(model.edit(.title, of: model.detail!))
        XCTAssertEqual(model.edit(.body, of: model.detail!)?.draft, "New text", "the other editor stays open")
        XCTAssertEqual(model.detail?.title, "New title")
        XCTAssertEqual(model.items.first?.title, "New title")
    }

    func testAnUnchangedOrEmptyTitleSendsNothing() async {
        let (model, host) = await open([item("alpha", 1)])
        model.beginEdit(.title, of: model.detail!)
        model.setDraft("   ", for: .title, of: "alpha#1")
        await model.saveEdit(.title, of: model.detail!)
        XCTAssertNotNil(model.edit(.title, of: model.detail!)?.error)
        model.setDraft("Item 1", for: .title, of: "alpha#1")
        await model.saveEdit(.title, of: model.detail!)
        XCTAssertNil(model.edit(.title, of: model.detail!))
        XCTAssertEqual(host.changes, [])
    }

    func testAFieldChangedElsewhereIsNotOverwritten() async {
        let (model, host) = await open([item("alpha", 1)])
        model.beginEdit(.title, of: model.detail!)
        model.setDraft("Mine", for: .title, of: "alpha#1")
        host.touch("alpha#1") { $0.title = "Theirs" }
        await model.saveEdit(.title, of: model.detail!)
        XCTAssertEqual(host.changes, [])
        XCTAssertEqual(host.now("alpha#1").title, "Theirs")
        let edit = model.edit(.title, of: model.detail!)
        XCTAssertEqual(edit?.draft, "Mine")
        XCTAssertTrue(edit?.error?.contains("Theirs") == true)
        await model.saveEdit(.title, of: model.detail!)
        XCTAssertEqual(host.now("alpha#1").title, "Mine", "a second save is a choice")
    }

    func testAnotherFieldChangedElsewhereIsKept() async {
        let (model, host) = await open([item("alpha", 1)])
        model.beginEdit(.title, of: model.detail!)
        model.setDraft("Mine", for: .title, of: "alpha#1")
        host.touch("alpha#1") { $0.priority = 4 }
        // And once more in the moment between the check and the change.
        host.race { $0.body = "Their text" }
        await model.saveEdit(.title, of: model.detail!)
        let now = host.now("alpha#1")
        XCTAssertEqual([now.title, now.body, now.priority.map(String.init)], ["Mine", "Their text", "4"])
    }

    func testTheSameFieldChangedAtTheLastMomentIsNotOverwritten() async {
        let (model, host) = await open([item("alpha", 1)])
        model.beginEdit(.body, of: model.detail!)
        model.setDraft("Mine", for: .body, of: "alpha#1")
        host.race { $0.body = "Theirs" }
        await model.saveEdit(.body, of: model.detail!)
        XCTAssertEqual(host.now("alpha#1").body, "Theirs")
        XCTAssertNotNil(model.edit(.body, of: model.detail!)?.error)
    }

    func testAMenuChoiceChecksTheFieldToo() async {
        let (model, host) = await open([item("alpha", 1)])
        let shown = model.detail!
        host.touch("alpha#1") { $0.priority = 1 }
        let saved = await model.saveNow(shown, WorkItemChange(setFields: [WorkFieldKey.priority: "3"]), field: .field(WorkFieldKey.priority))
        XCTAssertFalse(saved)
        XCTAssertEqual(host.now("alpha#1").priority, 1)
        XCTAssertTrue(model.actionError?.contains("1") == true)
        model.setField(WorkFieldKey.priority, to: "3", on: model.detail!)
        await until { host.now("alpha#1").priority == 3 }
    }

    func testAnEditOutlivesLookingAtAnotherItem() async {
        let (model, _) = await open([item("alpha", 1), item("alpha", 2)])
        model.beginEdit(.body, of: model.detail!)
        model.setDraft("Half a thought", for: .body, of: "alpha#1")
        model.selectedItemID = "alpha#2"
        await until { model.detail?.id == "alpha#2" }
        XCTAssertNil(model.edit(.body, of: model.detail!))
        model.selectedItemID = "alpha#1"
        await until { model.detail?.id == "alpha#1" }
        XCTAssertEqual(model.edit(.body, of: model.detail!)?.draft, "Half a thought")
    }

    func testAnHTMLDescriptionSaysWhatSavingDoes() {
        XCTAssertNil(ProjectsModel.conversionNotice(html: nil))
        XCTAssertNil(ProjectsModel.conversionNotice(html: " "))
        XCTAssertEqual(ProjectsModel.conversionNotice(html: "<p>One <b>two</b></p>"),
                       "This description is kept as HTML. Saving turns it into Markdown for good.")
        let mention = ProjectsModel.conversionNotice(html: ##"<p><a href="#" data-vss-mention="version:2.0,x">@Sam</a></p>"##)
        XCTAssertTrue(mention?.contains("the link behind a mention") == true)
    }

    // MARK: Filters

    func testChartsAndPickersFilterByContainerAndRollup() async {
        let (model, _) = await open([
            item("plans", 1, kind: "Initiative", title: "Faster"), item("plans", 2, kind: "Initiative", title: "Calmer"),
            item("cloud", 10, parent: 1), item("cloud", 11, parent: 10), item("identity", 20, parent: 2),
            item("identity", 21), item("identity", 22, parent: 999),
        ], rollup: "Initiative")
        model.mode = .mine
        XCTAssertEqual(model.projectCounts.map { "\($0.label) \($0.count)" }, ["identity 3", "cloud 2", "plans 2"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: model.rollupCounts.map { ($0.label, $0.count) }),
                       ["Faster": 3, "Calmer": 2, "Unassigned": 1, "Unavailable": 1])
        XCTAssertEqual(model.pickerRollups, ["Calmer", "Faster"])
        for count in model.rollupCounts {
            model.query.rollup = count.label
            XCTAssertEqual(model.visible.count, count.count, "the bar for \(count.label) shows what it counts")
        }
        model.query.rollup = "Faster"
        model.query.container = "cloud"
        XCTAssertEqual(Set(model.visible.map(\.number)), [10, 11])
        XCTAssertEqual(model.pickerRollups, ["Faster"])
        model.query.container = "identity"
        XCTAssertEqual(model.pickerRollups, ["Calmer", "Faster"], "the chosen one is still offered")
        XCTAssertTrue(model.query.isFiltered)
        let saved = try? JSONDecoder().decode(IssueQuery.self, from: JSONEncoder().encode(model.query))
        XCTAssertEqual(saved, model.query)
        model.clearFilters()
        XCTAssertEqual(model.visible.count, 7)
    }

    /// All the work in one container, divided by area, in an app that also
    /// names containers with nothing in them.
    func testOneContainerDividesByTheLevelUnderIt() async {
        func at(_ number: Int, _ area: String, in container: String = "Work", parent: Int? = nil, kind: String = "Task") -> WorkItem {
            var row = item(container, number, kind: kind, title: kind == "Initiative" ? "Top \(number)" : nil, parent: parent)
            row.area = area
            return row
        }
        var rows = [at(1, "Work", kind: "Initiative"), at(2, "Work\\Garden", kind: "Initiative")]
        rows += (10..<18).map { at($0, $0 % 2 == 0 ? "Work\\Garden\\Beds" : "Work\\Garden\\Paths", parent: 2) }
        rows += (20..<25).map { at($0, "Work\\Kitchen", parent: 1) }
        rows += [at(30, "Work\\Roof\\Tiles"), at(40, "Kitchen", in: "Kitchen")]
        let (model, _) = await open(rows, rollup: "Initiative")
        model.mode = .mine
        XCTAssertEqual(model.projects.divided, "Work", "one stray elsewhere changes nothing")
        XCTAssertEqual(model.projectCounts.map { "\($0.label) \($0.count)" }, ["Garden 9", "Kitchen 6", "No \(model.vocabulary.container) 1", "Roof 1"])
        XCTAssertEqual(model.pickerProjects, ["Garden", "Kitchen", "Roof", "No \(model.vocabulary.container)"])
        for count in model.projectCounts {
            model.chosenProject = count.label
            XCTAssertEqual(model.chosenProject, count.label)
            XCTAssertEqual(model.visible.count, count.count, count.label)
        }
        model.chosenProject = "Garden"
        XCTAssertEqual(model.pickerRollups, ["Top 2"])
        XCTAssertEqual(model.newItemContainer, "Work")
        XCTAssertTrue(model.query.isFiltered)
        let saved = try? JSONDecoder().decode(IssueQuery.self, from: JSONEncoder().encode(model.query))
        XCTAssertEqual(saved, model.query)
        model.chosenProject = nil
        // A filter saved on the whole container shows all of it.
        model.query.container = "Work"
        XCTAssertNil(model.chosenProject)
        XCTAssertEqual(model.visible.count, rows.count)
    }

    func testSeveralContainersStayProjectsWhateverTheirAreas() {
        func at(_ container: String, _ number: Int, _ area: String?) -> WorkItem {
            var row = item(container, number)
            row.area = area
            return row
        }
        let split = [at("one", 1, "one\\a"), at("one", 2, "one\\b"), at("two", 3, "two\\a")]
        XCTAssertNil(WorkProjects(items: split).divided)
        XCTAssertNil(WorkProjects(items: [at("one", 1, "one\\a"), at("one", 2, "one\\a\\x")]).divided)
        let mixed = WorkProjects(items: [at("one", 1, "one\\a"), at("one", 2, "one\\b"), at("repo", 3, nil), at("repo", 4, nil)])
        XCTAssertEqual(mixed.divided, "one")
        XCTAssertEqual(mixed.key(for: at("repo", 3, nil)), "repo", "a repository is still a project")
    }

    func testOneContainerNeedsNoPickerOrChart() async {
        let (model, _) = await open([item("alpha", 1)])
        XCTAssertFalse(model.offersProjectPicker)
        XCTAssertFalse(model.offersRollupPicker)
        XCTAssertEqual(model.projectCounts, [])
    }

    // MARK: Colours

    private func luminance(_ color: NSColor) -> Double {
        func linear(_ value: CGFloat) -> Double { value <= 0.03928 ? Double(value) / 12.92 : pow((Double(value) + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    }

    private func contrast(_ one: NSColor, _ two: NSColor) -> Double {
        let values = [luminance(one), luminance(two)].sorted()
        return (values[1] + 0.05) / (values[0] + 0.05)
    }

    func testEveryTypeCanBeReadInLightAndDark() {
        typealias Shade = WorkKindStyle.Shade
        let white = Shade.color(0xFFFFFF), lightWindow = Shade.color(0xECECEC), darkWindow = Shade.color(0x323232)
        for kind in ["Initiative", "Workstream", "Deliverable", "Task", "Bug", "Issue", "Anything else"] {
            let shade = WorkKindStyle.shade(kind)
            XCTAssertGreaterThanOrEqual(contrast(white, Shade.color(shade.deep)), 4.5, "\(kind): text on its pill")
            XCTAssertGreaterThanOrEqual(contrast(Shade.color(shade.deep), lightWindow), 3, "\(kind): icon in light")
            XCTAssertGreaterThanOrEqual(contrast(Shade.color(shade.bright), darkWindow), 3, "\(kind): icon in dark")
        }
    }
}

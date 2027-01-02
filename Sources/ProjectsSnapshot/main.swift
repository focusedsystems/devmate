import AppKit
import DevMateCore
import DevMateUI
import SwiftUI

// Draws the Projects views offscreen from made-up items and writes PNGs. It
// opens no visible window and reads nothing outside itself.
// Usage: ProjectsSnapshot <output-directory>

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".", isDirectory: true)
try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
_ = NSApplication.shared

let people = [WorkPerson(id: "sam@example.com", name: "Sam Example"), WorkPerson(id: "kit@example.com", name: "Kit Example-Longname"),
              WorkPerson(id: "ash@example.com", name: "Ash Example")]

/// Days since an item was made and last changed, and until it is due, where
/// they are not the usual ones, so every tile has something to draw.
let ages: [Int: (made: Double, changed: Double, due: Double?)] = [
    211: (1, 0.2, nil), 212: (3, 1, nil), 2141: (3, 2, nil), 2142: (5, 2, nil), 2211: (0, 0, nil), 230: (0, 0, nil),
    110: (300, 41, -12), 111: (120, 3, -3), 213: (80, 4, -5), 310: (400, 130, -60), 311: (200, 95, -45), 1111: (90, 35, nil),
    221: (150, 70, 9),
]

func item(_ number: Int, _ kind: String, _ title: String, parent: Int? = nil, state: String = "Active", tags: [String] = [],
          person: Int? = nil, in container: String = "orchard") -> WorkItem {
    let open = !["Closed", "Done"].contains(state)
    let age = ages[number] ?? (made: 90, changed: Double(number % 17) * 0.46, due: nil)
    var item = WorkItem(container: container, number: number, title: title, isOpen: open, stateName: state,
                    tags: tags.map { WorkTag(name: $0) }, people: person.map { [people[$0]] } ?? [],
                    createdAt: Date(timeIntervalSinceNow: -age.made * 86400), updatedAt: Date(timeIntervalSinceNow: -age.changed * 86400),
                    url: "https://example.org/\(container)/\(number)", kind: kind, priority: number % 4 + 1, parentNumber: parent)
    item.dueDate = age.due.map { Date(timeIntervalSinceNow: $0 * 86400) }
    return item
}

let orchard: [WorkItem] = [
    item(100, "Initiative", "Make every note findable in under a second", tags: ["2026"], person: 0),
    item(110, "Feature", "Tag index", parent: 100, tags: ["search", "storage"], person: 1),
    item(120, "Feature", "Search that understands dates and people", parent: 100, tags: ["search"], person: 2),
    item(130, "Feature", "Import from other apps", parent: 100, state: "New", tags: ["import"]),
    item(111, "Deliverable", "Store tags in lower case and merge the duplicates people already have", parent: 110,
         tags: ["storage", "migration", "needs-review"], person: 1),
    item(112, "Deliverable", "Suggest tags while typing", parent: 110, state: "Resolved", person: 0),
    item(113, "Deliverable", "Show a tag's notes in a stable order", parent: 110, state: "Closed", person: 1),
    item(121, "Deliverable", "Read “last Tuesday” as a date", parent: 120, person: 2),
    item(122, "Deliverable", "Find notes that mention a person", parent: 120, state: "New", tags: ["contacts"]),
    item(131, "Deliverable", "Read exported archives", parent: 130, state: "New"),
    item(1111, "Task", "Write the migration", parent: 111, person: 1),
    item(1112, "Task", "Ask before merging tags that differ only in case", parent: 111, state: "New", tags: ["design"], person: 0),
    item(1113, "Bug", "Merging loses the colour of the second tag", parent: 111, tags: ["regression"], person: 2),
    item(1114, "Task", "Measure the index on a large library", parent: 111, state: "Closed", person: 1),
    item(140, "Issue", "Search field loses focus after a sync", state: "Active", tags: ["sync"], person: 2),
    item(200, "Initiative", "Offline by default", person: 1, in: "meadow"),
    item(210, "Workstream", "Keep edits made on a train", parent: 200, person: 1, in: "meadow"),
    item(211, "Task", "Queue what could not be sent", parent: 210, state: "New", person: 1, in: "meadow"),
    item(212, "Task", "Show what is waiting", parent: 210, tags: ["blocked"], person: 1, in: "meadow"),
    item(213, "Bug", "Two queues start after sleep", parent: 210, state: "Resolved", person: 1, in: "meadow"),
    item(214, "Deliverable", "Say which copy of a note won", parent: 210, tags: ["conflicts", "copy", "history", "needs-review"], person: 1, in: "meadow"),
    item(2141, "Task", "Keep both copies for a week", parent: 214, person: 1, in: "meadow"),
    item(2142, "Task", "Show the two side by side", parent: 214, state: "New", tags: ["design"], person: 1, in: "meadow"),
    item(220, "Workstream", "Open without a connection", parent: 200, person: 2, in: "meadow"),
    item(221, "Deliverable", "Start from the last saved state", parent: 220, person: 1, in: "meadow"),
    item(2211, "Task", "Measure a cold start", parent: 221, tags: ["blocked"], person: 1, in: "meadow"),
    item(2212, "Bug", "A blank window when the disk is full", parent: 221, tags: ["regression"], person: 1, in: "meadow"),
    item(230, "Task", "Reply to the survey", state: "New", person: 1, in: "meadow"),
    item(310, "Deliverable", "Weekly harbour report", parent: 100, person: 1, in: "harbour"),
    item(311, "Task", "Collect the figures", parent: 310, person: 1, in: "harbour"),
]
let containers = ["orchard", "meadow", "harbour"]
let byNumber = Dictionary(uniqueKeysWithValues: orchard.map { ($0.number, $0) })
/// Each pair: the first has to finish before the second.
let blocking = [(111, 122), (121, 111), (1111, 1113)]
let related = [(111, 140)]

struct OrchardProvider: ProjectsProvider {
    var vocabulary: ProjectsVocabulary { .generic }
    var features: ProjectFeatures { [.create, .edit, .comment, .commentEditing, .tags, .people, .queries, .relations, .boards, .assignedItems, .fields, .plans] }

    func items(in container: String) async throws -> [WorkItem] { orchard.filter { $0.isOpen && $0.container == container } }
    func assignedItems() async throws -> [WorkItem] { orchard.filter { $0.isOpen && $0.people.contains(people[1]) } }
    func currentPerson() async throws -> String? { people[1].id }
    func metadata(for container: String) async throws -> WorkMetadata {
        var metadata = WorkMetadata()
        metadata.people = people
        metadata.plans = [WorkPlan(id: "s4", title: "Sprint 4", dueOn: Date(timeIntervalSinceNow: 9 * 86400))]
        return metadata
    }

    func item(container: String, number: Int) async throws -> WorkItem {
        guard var item = byNumber[number] else { throw ProjectsProviderError("No such item.") }
        item.body = "Tags typed as **Work** and *work* are two tags today. Keep one, in lower case.\n\n- Merge what exists\n- Keep the first colour"
        item.comments = [
            WorkComment(id: "1", author: people[0], body: "The merge should be **one undo step**. See `TagIndex.merge`.\n\n1. Merge\n2. Rename",
                        createdAt: Date(timeIntervalSinceNow: -7200), url: nil),
            WorkComment(id: "2", author: people[1], body: "Agreed. I'll measure it on a large library first.",
                        createdAt: Date(timeIntervalSinceNow: -3600), url: nil, isOwn: true),
        ]
        return item
    }

    func fieldSchema(for item: WorkItem) async throws -> [WorkFieldDescriptor] {
        [WorkFieldDescriptor(key: WorkFieldKey.state, label: "State", kind: .picker, options: ["New", "Active", "Resolved", "Closed"]),
         WorkFieldDescriptor(key: WorkFieldKey.kind, label: "Type", kind: .picker, options: ["Task", "Bug", "Deliverable"]),
         WorkFieldDescriptor(key: WorkFieldKey.priority, label: "Priority", kind: .picker, options: ["1", "2", "3", "4"]),
         WorkFieldDescriptor(key: WorkFieldKey.area, label: "Area", kind: .picker, options: ["orchard", "orchard\\Storage"]),
         WorkFieldDescriptor(key: WorkFieldKey.dueDate, label: "Due Date", kind: .date),
         WorkFieldDescriptor(key: WorkFieldKey.effortRemaining, label: "Remaining Work", kind: .number)]
    }

    func relations(for item: WorkItem) async throws -> [WorkRelation] {
        func relation(_ kind: WorkRelation.Kind, _ number: Int) -> WorkRelation? {
            byNumber[number].map { WorkRelation(kind: kind, container: $0.container, number: number, title: $0.title,
                                                stateName: $0.stateName, itemKind: $0.kind, url: $0.url) }
        }
        var found: [WorkRelation?] = [item.parentNumber.flatMap { relation(.parent, $0) }]
        for child in orchard where child.parentNumber == item.number { found.append(relation(.child, child.number)) }
        for (from, to) in blocking {
            if to == item.number { found.append(relation(.predecessor, from)) }
            if from == item.number { found.append(relation(.successor, to)) }
        }
        for (from, to) in related where from == item.number { found.append(relation(.related, to)) }
        return found.compactMap { $0 }
    }

    func descendants(of item: WorkItem) async throws -> [WorkItem]? {
        var found: [WorkItem] = [], level = [item.number]
        while !level.isEmpty {
            let next = orchard.filter { child in child.parentNumber.map(level.contains) ?? false }
            found += next
            level = next.map(\.number)
        }
        return found
    }

    func dependencies() async throws -> WorkDependencies {
        WorkDependencies(links: blocking.compactMap { from, to in
            guard let from = byNumber[from], let to = byNumber[to] else { return nil }
            return WorkItemLink(kind: .blocks, from: from.id, to: to.id)
        }, items: orchard)
    }

    func savedQueries() async throws -> [WorkQuerySummary] {
        [WorkQuerySummary(id: "tree", title: "Everything under way", container: "orchard", kind: .tree)]
    }

    func results(of query: WorkQuerySummary) async throws -> WorkQueryResult {
        let links = orchard.filter { $0.number != 140 }.map { (source: $0.parentNumber, target: $0.number) }
        return WorkQueryResult.tree(links: links, items: byNumber, truncated: false)
    }
}

@MainActor func render<V: View>(_ view: V, size: NSSize, dark: Bool, settle: () -> Void) -> Data? {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    NSApp.appearance = appearance
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    func wait(_ turns: Int) {
        for _ in 0..<turns {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }
    wait(20)
    settle()
    wait(40)
    host.displayIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep.representation(using: .png, properties: [:])
}

@MainActor func draw(_ name: String, _ width: CGFloat, _ height: CGFloat, pencils: Bool = false, settle: (ProjectsModel) -> Void) {
    for dark in [false, true] {
        let suite = "ProjectsSnapshot.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { continue }
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ProjectsModel(provider: OrchardProvider(), configuration: ProjectsConfiguration(containers: containers, rollupType: "Initiative"),
                                  defaults: defaults)
        let view = ProjectsView(model: model, controls: .pane)
            .environment(\.devMateShowsPencils, pencils).background(Color(nsColor: .windowBackgroundColor))
        guard let png = render(view, size: NSSize(width: width, height: height), dark: dark, settle: { settle(model) }) else {
            print("could not draw \(name)")
            continue
        }
        let url = outputDirectory.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
        try? png.write(to: url)
        print(url.path)
    }
}

MainActor.assumeIsolated {
    let focus = "orchard#111"
    for dark in [false, true] {
        let hours = (6..<18).map { hour in DevTileGraph.Bar("\(hour)", name: "\(hour):00", count: (hour * 7) % 11, isCurrent: hour == 17) }
        let view = VStack(spacing: 8) {
            DevTileRow {
                DevMetricTile("Used", value: "59.2M", spokenValue: "59,200,000", graph: .bars(hours), isOn: true) {}
                DevMetricTile("Share", value: "16", graph: .share(0.16, of: "the week")) {}
                DevMetricTile("Most", value: "41%", detail: "an-example-with-quite-a-long-name") {}.devTileShare(minimum: 150)
                DevMetricTile("Kinds", value: 1_204, graph: .segments([.init("Large", count: 980, color: .pink), .init("Medium", count: 215, color: .orange),
                                                                       .init("Small", count: 9, color: .teal)], chosen: nil) { _ in }) {}
                DevMetricTile("Blocked", value: "–", spokenValue: "unknown", graph: .links([.init("Measure a start", help: "Measure a start") {}], more: 2)) {}
            }
            DevTileRow {
                DevMetricTile("Kinds", value: 10_000, graph: .segments((1...4).map { .init("Example part \($0)", count: 1_000 * $0, color: [.pink, .orange, .teal, .indigo][$0 - 1]) },
                                                                       chosen: nil) { _ in }) {}
                DevMetricTile("Used", value: "59.2M", graph: .bars(hours)) {}.devTileShare(weight: 20)
            }
        }
        .tint(.pink).padding(12).frame(maxHeight: .infinity, alignment: .top).background(Color(nsColor: .windowBackgroundColor))
        if let png = render(view, size: NSSize(width: 1200, height: 170), dark: dark, settle: {}) {
            try? png.write(to: outputDirectory.appendingPathComponent("tile-forms-\(dark ? "dark" : "light").png"))
        }
    }
    draw("tiles", 2000, 700) { $0.mode = .mine }
    draw("tiles-chosen", 1500, 800) { $0.mode = .mine; $0.query.stateNames = ["Active"] }
    draw("tiles-on", 1500, 800) { $0.mode = .mine; $0.tile = .assignedToMe }
    draw("tiles-narrow", 1100, 900) { $0.mode = .mine }
    draw("mine", 1500, 900) { $0.mode = .mine; $0.load(force: true) }
    draw("mine-filtered", 1500, 900) { $0.mode = .mine; $0.query.container = "meadow"; $0.query.rollup = "Offline by default"; $0.selectedItemID = "meadow#210" }
    draw("tree-initiative", 1500, 1000) { $0.mode = .mine; $0.query.rollup = "Offline by default"; $0.expandHierarchy(true); $0.selectedItemID = "meadow#214" }
    draw("tree-all", 1500, 1000) { $0.mode = .mine; $0.expandHierarchy(true); $0.selectedItemID = "meadow#212" }
    draw("tree-wide", 1500, 1000) { $0.mode = .mine; $0.expandHierarchy(true) }
    draw("fields", 1700, 900, pencils: true) { $0.mode = .recent; $0.selectedItemID = focus }
    draw("edit-description", 1700, 900, pencils: true) { model in
        model.mode = .recent
        model.selectedItemID = focus
        for _ in 0..<100 where model.selectedFullItem?.body == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        model.editDescription()
        model.editTitle()
    }
    draw("lightbox", 1600, 900, pencils: true) { $0.mode = .recent; $0.selectedItemID = focus; $0.presentLightbox(focus) }
    draw("recent", 1500, 900) { $0.mode = .recent; $0.selectedItemID = focus }
    draw("queries", 1900, 900) { $0.mode = .queries; $0.loadQueries(); $0.expandedQueryIDs = ["tree"]; $0.selectedItemID = focus }
    draw("board", 1500, 900) { $0.mode = .board }
    draw("map-branch", 1500, 900) { $0.showMap(of: focus) }
    draw("map-expanded", 1900, 1000) { $0.showMap(of: focus); $0.expandWholeMap(); $0.selectedItemID = nil }
    draw("map-overview", 1200, 700) { $0.mode = .map }
    draw("map-lightbox", 1700, 950) { $0.mode = .recent; $0.selectedItemID = focus; $0.presentMap(of: focus) }
    draw("comment", 1900, 900) {
        $0.mode = .recent
        $0.setCommentDraft("The merge is **one undo step** now. @Sam Example\n\n- Colours are kept\n- `TagIndex` is unchanged", for: focus)
        $0.selectedItemID = focus
    }
}

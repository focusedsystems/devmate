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

func item(_ number: Int, _ kind: String, _ title: String, parent: Int? = nil, state: String = "Active", tags: [String] = [],
          person: Int? = nil) -> WorkItem {
    let open = !["Closed", "Done"].contains(state)
    return WorkItem(container: "orchard", number: number, title: title, isOpen: open, stateName: state,
                    tags: tags.map { WorkTag(name: $0) }, people: person.map { [people[$0]] } ?? [],
                    createdAt: Date(timeIntervalSinceNow: -90 * 86400), updatedAt: Date(timeIntervalSinceNow: -Double(number % 17) * 40_000),
                    url: "https://example.org/orchard/\(number)", kind: kind, priority: number % 4 + 1, parentNumber: parent)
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
]
let byNumber = Dictionary(uniqueKeysWithValues: orchard.map { ($0.number, $0) })
/// Each pair: the first has to finish before the second.
let blocking = [(111, 122), (121, 111), (1111, 1113)]
let related = [(111, 140)]

struct OrchardProvider: ProjectsProvider {
    var vocabulary: ProjectsVocabulary { .generic }
    var features: ProjectFeatures { [.create, .edit, .comment, .commentEditing, .tags, .people, .queries, .relations, .boards, .assignedItems] }

    func items(in container: String) async throws -> [WorkItem] { orchard.filter(\.isOpen) }
    func currentPerson() async throws -> String? { people[1].id }
    func metadata(for container: String) async throws -> WorkMetadata {
        var metadata = WorkMetadata()
        metadata.people = people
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

@MainActor func draw(_ name: String, _ width: CGFloat, _ height: CGFloat, settle: (ProjectsModel) -> Void) {
    for dark in [false, true] {
        let suite = "ProjectsSnapshot.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { continue }
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ProjectsModel(provider: OrchardProvider(), configuration: ProjectsConfiguration(containers: ["orchard"]),
                                  defaults: defaults)
        let view = ProjectsView(model: model, controls: .pane).background(Color(nsColor: .windowBackgroundColor))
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

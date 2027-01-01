import DevMateCore
import Foundation

/// What a read of one or more lists has brought so far.
struct WorkListReading {
    enum Event: Sendable {
        case page(WorkListScope, WorkListPage)
        case failed(WorkListScope, String)
    }

    private let scopes: [WorkListScope]
    private var rows: [WorkItem.ID: WorkItem] = [:]
    private var totals: [WorkListScope: Int] = [:]
    private var failed: Set<WorkListScope> = []
    private(set) var errors: [String] = []
    private(set) var truncated = false

    init(_ scopes: [WorkListScope]) { self.scopes = scopes }

    var isEmpty: Bool { rows.isEmpty }

    /// The total is known once every list's is.
    var progress: WorkLoadProgress {
        let known = scopes.allSatisfy { totals[$0] != nil }
        return WorkLoadProgress(loaded: rows.count, total: known ? totals.values.reduce(0, +) : nil)
    }

    mutating func take(_ event: Event) {
        switch event {
        case .page(let scope, let page):
            for item in page.items { rows[item.id] = item }
            totals[scope] = page.total
            truncated = truncated || page.truncated
        case .failed(let scope, let message):
            failed.insert(scope)
            totals[scope] = totals[scope] ?? 0
            if case .container(let name) = scope { errors.append("\(name): \(message)") } else { errors.append(message) }
            errors.sort()
        }
    }

    /// The list while the read goes on: nothing leaves it yet.
    func joined(to shown: [WorkItem], keeping changed: Set<WorkItem.ID>) -> [WorkItem] {
        var all = rows
        for item in shown where all[item.id] == nil || changed.contains(item.id) { all[item.id] = item }
        return Self.ordered(all)
    }

    /// The list when the read is done: what was read, what changed here while
    /// it was out, and what a list that failed was already showing.
    func finished(replacing shown: [WorkItem], keeping changed: Set<WorkItem.ID>) -> [WorkItem] {
        var all = rows
        for item in shown {
            if changed.contains(item.id) || (all[item.id] == nil && isFailed(item)) { all[item.id] = item }
        }
        return Self.ordered(all)
    }

    private func isFailed(_ item: WorkItem) -> Bool {
        failed.contains(.everything) || failed.contains(.assigned) || failed.contains(.container(item.container))
    }

    private static func ordered(_ items: [WorkItem.ID: WorkItem]) -> [WorkItem] {
        items.values.sorted {
            let first = $0.updatedAt ?? .distantPast, second = $1.updatedAt ?? .distantPast
            return first != second ? first > second : $0.id < $1.id
        }
    }

    /// Reads the lists, a few at a time. One that fails is named and the rest
    /// are still read. Stops when whoever reads the events stops.
    static func events(_ scopes: [WorkListScope], options: WorkListOptions, provider: any ProjectsProvider,
                       atOnce: Int) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    var waiting = scopes.makeIterator()
                    func addNext() {
                        guard let scope = waiting.next() else { return }
                        group.addTask { await read(scope, options: options, provider: provider, into: continuation) }
                    }
                    for _ in 0..<atOnce { addNext() }
                    while await group.next() != nil { addNext() }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One list's pages, or why it failed. The catch lives here, not inline in
    /// the child task's closure: optimized builds of that inline form let a
    /// child finish after its group was gone, which aborts the app.
    private static func read(_ scope: WorkListScope, options: WorkListOptions, provider: any ProjectsProvider,
                             into continuation: AsyncStream<Event>.Continuation) async {
        do {
            for try await page in provider.pages(of: scope, options: options) { continuation.yield(.page(scope, page)) }
        } catch is CancellationError {
        } catch {
            continuation.yield(.failed(scope, error.localizedDescription))
        }
    }
}

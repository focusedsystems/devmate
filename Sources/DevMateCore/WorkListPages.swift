import Foundation

/// What a list read covers.
public enum WorkListScope: Hashable, Sendable {
    case container(String)
    /// Every container the provider has.
    case everything
    /// What is assigned to the signed-in person.
    case assigned
}

/// Part of a list as it arrives.
public struct WorkListPage: Sendable {
    /// An item may come again in a later page, and the later one counts.
    public var items: [WorkItem]
    /// How many the whole list has, once that is known.
    public var total: Int?
    /// True when the host would not give the rest.
    public var truncated: Bool

    public init(items: [WorkItem], total: Int? = nil, truncated: Bool = false) {
        self.items = items
        self.total = total
        self.truncated = truncated
    }
}

public typealias WorkListPages = AsyncThrowingStream<WorkListPage, Error>

/// How far a list has been read.
public struct WorkLoadProgress: Equatable, Sendable {
    public var loaded: Int
    public var total: Int?

    public init(loaded: Int, total: Int? = nil) {
        self.loaded = loaded
        self.total = total
    }

    public var text: String {
        guard let total, total > loaded else { return "loading \(loaded.formatted())…" }
        return "loading \(loaded.formatted()) of \(total.formatted())…"
    }
}

extension AsyncThrowingStream where Element == WorkListPage, Failure == Error {
    /// Pages from `body`, stopped when whoever reads them stops.
    public static func pages(_ body: @escaping @Sendable (Continuation) async throws -> Void) -> WorkListPages {
        WorkListPages { continuation in
            let task = Task {
                do {
                    try await body(continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension ProjectsProvider {
    /// For a provider that does not page: the first items, when a number to
    /// show first is given, then all of them.
    public func pages(of scope: WorkListScope, options: WorkListOptions) -> WorkListPages {
        let provider = self
        return .pages { continuation in
            func read(_ options: WorkListOptions) async throws -> WorkListResult {
                switch scope {
                case .assigned: return WorkListResult(items: try await provider.assignedItems())
                case .everything: return try await provider.allItems(options: options)
                case .container(let container):
                    // Without either option the provider decides what a list
                    // holds, which for some includes closed items.
                    guard options.limit != nil || options.includeClosed else {
                        return WorkListResult(items: try await provider.items(in: container))
                    }
                    return try await provider.items(in: container, options: options)
                }
            }
            let first = try await read(options)
            let more = first.truncated && options.limit != nil
            continuation.yield(WorkListPage(items: first.items, total: more ? nil : first.items.count,
                                            truncated: first.truncated && !more))
            guard more else { return }
            try Task.checkCancellation()
            var rest = try await provider.unlimited(scope, options: options)
            if case .container = scope, !options.includeClosed { rest.items = rest.items.filter(\.isOpen) }
            continuation.yield(WorkListPage(items: rest.items, total: rest.items.count, truncated: rest.truncated))
        }
    }

    private func unlimited(_ scope: WorkListScope, options: WorkListOptions) async throws -> WorkListResult {
        let options = WorkListOptions(includeClosed: options.includeClosed)
        switch scope {
        case .assigned: return WorkListResult(items: try await assignedItems())
        case .everything: return try await allItems(options: options)
        case .container(let container): return try await items(in: container, options: options)
        }
    }
}

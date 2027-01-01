import Foundation

/// The projects that work divides into. Usually that is the container: a
/// repository, or a host's own project. Some teams keep all their work in one
/// container and divide it by area path instead, and there the level under the
/// container is what they call a project.
public struct WorkProjects: Equatable, Sendable {
    /// The container divided by area, or nil when containers are the projects.
    public let divided: String?

    public init(divided: String?) { self.divided = divided }

    /// Divides a container by area when nearly all the work that has areas is
    /// in it, and its areas name more than one project. A few strays
    /// elsewhere, such as old items in a container no longer used, do not
    /// turn that off.
    public init(items: some Sequence<WorkItem>) {
        var counts: [String: Int] = [:], names: [String: Set<String>] = [:]
        for item in items {
            guard let area = item.area, !area.isEmpty else { continue }
            counts[item.container, default: 0] += 1
            names[item.container, default: []].insert(Self.level(in: area) ?? "")
        }
        let total = counts.values.reduce(0, +)
        guard let largest = counts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }),
              largest.value * 10 >= total * 9, (names[largest.key]?.count ?? 0) > 1 else {
            divided = nil
            return
        }
        divided = largest.key
    }

    /// The item's project, or `IssueQuery.noProject` for one that sits at the
    /// top of a divided container.
    public func key(for item: WorkItem) -> String {
        guard let divided, item.container == divided else { return item.container }
        return item.area.flatMap(Self.level) ?? IssueQuery.noProject
    }

    /// The part of an area path just under its root. Deeper parts stay
    /// together, so a project is not broken into its own areas.
    private static func level(in area: String) -> String? {
        let parts = area.split(separator: "\\")
        return parts.count > 1 ? String(parts[1]) : nil
    }
}

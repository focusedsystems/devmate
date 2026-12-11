import Foundation

/// How often the run list reads again, so refreshing stays bounded even when
/// pipelines run all day. A fast cadence while runs are going and the list is
/// showing, a slow one otherwise, backing off after failures, and a wider
/// look for new repositories only now and then.
public struct PipelineRefreshPolicy: Sendable {
    public private(set) var checkedAt: Date?
    public private(set) var discoveredAt: Date?
    public private(set) var failures = 0

    /// Seconds between reads while runs are active and the list shows.
    public static let activeCadence: TimeInterval = 15
    /// Seconds between reads otherwise.
    public static let idleCadence: TimeInterval = 60
    /// The longest wait after repeated failures.
    public static let maxBackoff: TimeInterval = 300
    /// Seconds between wider looks beyond the known repositories.
    public static let discoveryCadence: TimeInterval = 900
    /// How far back a finished run is kept.
    public static let window: TimeInterval = 7 * 24 * 3600
    /// How long an active run may go unlisted before it is dropped.
    public static let staleActiveAge: TimeInterval = 24 * 3600

    public init() {}

    public func isDue(now: Date, visible: Bool, activeRuns: Bool) -> Bool {
        guard let checkedAt else { return true }
        let cadence = visible && activeRuns ? Self.activeCadence : Self.idleCadence
        let delay = failures == 0 ? cadence : min(Self.maxBackoff, cadence * pow(2, Double(failures)))
        return now.timeIntervalSince(checkedAt) >= delay
    }

    public func needsDiscovery(now: Date) -> Bool {
        discoveredAt.map { now.timeIntervalSince($0) >= Self.discoveryCadence } ?? true
    }

    public mutating func finish(now: Date, succeeded: Bool, discovery: Bool) {
        checkedAt = now
        failures = succeeded ? 0 : min(failures + 1, 5)
        if succeeded && discovery { discoveredAt = now }
    }

    /// Merges a read into what is known, by run identity, so a repository
    /// that failed or was not asked keeps its rows. Active runs and runs from
    /// the last week stay; at most `limit` remain, active ones first, newest first.
    public static func merge(_ existing: [DevPipelineRun], updates: [DevPipelineRun], now: Date,
                             limit: Int = 500) -> [DevPipelineRun] {
        var byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        for run in updates { byID[run.id] = run }
        let cutoff = now.addingTimeInterval(-window)
        func sortDate(_ run: DevPipelineRun) -> Date { run.startedAt ?? run.updatedAt ?? .distantPast }
        func newer(_ lhs: DevPipelineRun, _ rhs: DevPipelineRun) -> Bool {
            sortDate(lhs) == sortDate(rhs) ? lhs.id < rhs.id : sortDate(lhs) > sortDate(rhs)
        }
        let fresh = Set(updates.map(\.id))
        let staleActive = now.addingTimeInterval(-staleActiveAge)
        // An active run the host no longer lists and that began long ago has
        // ended without our seeing it; keeping it would show it running forever.
        let kept = byID.values.filter {
            $0.isFinished ? sortDate($0) >= cutoff : (fresh.contains($0.id) || sortDate($0) >= staleActive)
        }.sorted(by: newer)
        let active = Array(kept.filter { !$0.isFinished }.prefix(limit))
        return (active + kept.filter(\.isFinished).prefix(max(0, limit - active.count))).sorted(by: newer)
    }
}

import CoreServices
import Foundation

/// File events for a checkout, as one coalesced signal. Only the checkout's
/// visible inspector owns one, and it is stopped when the inspector goes.
final class ChangesWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "devmate.changes.watcher", qos: .utility)
    private let handler: @Sendable () -> Void

    /// Folders whose contents never say anything about what changed.
    static let ignored = ["/.build/", "/node_modules/", "/DerivedData/", "/.worktrees/", "/.swiftpm/", "/__pycache__/", ".DS_Store"]

    init(folders: [String], handler: @escaping @Sendable () -> Void) {
        self.handler = handler
        guard !folders.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
                                           copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<ChangesWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.received(Array(list.prefix(count)))
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, folders as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6, flags) else { return }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit { stop() }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func received(_ paths: [String]) {
        if paths.contains(where: Self.matters) { handler() }
    }

    /// Whether a changed path can move the changed-file list. A commit or a checkout writes the HEAD reflog; the
    /// rest of a git folder (the index git rewrites on every status, lock files, objects) does not matter.
    static func matters(_ path: String) -> Bool {
        if path.hasSuffix("/logs/HEAD") { return true }
        if path.contains("/.git/") || path.hasSuffix("/.git") { return false }
        return !ignored.contains { path.contains($0) }
    }
}

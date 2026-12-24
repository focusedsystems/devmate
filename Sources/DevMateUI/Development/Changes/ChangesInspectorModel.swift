import AppKit
import DevMateCore
import DevMateGit
import Foundation
import SwiftUI

/// One diff, ready to draw: parsed, coloured and capped, off the main thread.
struct PreparedDiff: Equatable {
    struct Row: Identifiable, Equatable {
        enum Kind { case context, addition, deletion, note }
        let id: Int
        let kind: Kind
        let old: Int?
        let new: Int?
        let text: AttributedString
    }

    struct Hunk: Identifiable, Equatable {
        let id: Int
        let header: String
        let rows: [Row]

        /// The hunk as git writes it, to paste elsewhere.
        var patchText: String {
            ([header] + rows.map { row in
                let sign = switch row.kind { case .addition: "+"; case .deletion: "-"; case .context: " "; case .note: "\\ " }
                return sign + String(row.text.characters)
            }).joined(separator: "\n") + "\n"
        }
    }

    var hunks: [Hunk] = []
    /// What to say when there are no hunks: binary, renamed without edits, empty.
    var emptyReason: String?
    /// Rows left out past the cap.
    var omittedRows = 0
    /// The width that shows the longest line whole. The rows are drawn only as
    /// they are reached, so the scroll view cannot find it from them.
    var contentWidth: CGFloat = 0

    /// The most rows the pane under the file list draws.
    static let rowCap = 3000
    /// The most the Quick Look window draws, which is there to show all of it.
    static let wholeRowCap = 100_000
}

@MainActor
public final class ChangesInspectorModel: ObservableObject {
    public enum Phase: Equatable {
        case loading
        case ready(BranchChanges)
        case notRepository
        case failed(String)
        /// The Mac the checkout is on did not answer.
        case unreachable(host: String, detail: String)
    }

    public enum DiffPhase: Equatable {
        case none
        case loading
        case failed(String)
        case ready
    }

    @Published public private(set) var phase: Phase = .loading
    @Published public var scope: ChangeScope = .allChanges {
        didSet { if scope != oldValue { selection = nil; refresh(force: true) } }
    }
    /// The selected file's path. Choosing a file shows its diff below.
    @Published public var selection: String? {
        didSet { if selection != oldValue { loadDiff() } }
    }
    @Published public private(set) var diffPhase: DiffPhase = .none
    @Published private(set) var diff = PreparedDiff()
    /// Folders the person collapsed; every other folder is open.
    @Published var collapsed: Set<String> = []
    /// Whether to prepare all of a long diff, as the Quick Look window asks while it is open.
    var showsWholeDiff = false {
        didSet { if showsWholeDiff, !oldValue, diff.omittedRows > 0 { loadDiff(quiet: true) } }
    }
    /// Whether the Quick Look window is open. It has the diff then, and the pane under the list does not.
    @Published var quickLookIsOpen = false
    var diffIsElsewhere: Bool { quickLookIsOpen && selectedFile != nil }
    /// The hunk the navigation last moved to.
    @Published var hunkIndex = -1

    /// Which Mac the checkout is on.
    @Published public private(set) var place: ChangesPlace

    private(set) var source: ChangesSource
    private var watcher: ChangesWatcher?
    private var pollTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var pending = false
    private var lastStart = Date.distantPast
    private var running = false
    private var active: Bool { windowActive || quickLookActive }
    private var windowActive = true
    private var quickLookActive = false
    private var dirty = false

    /// The fewest seconds between two reads while files keep changing.
    static let minimumInterval: TimeInterval = 1.5
    /// How often a checkout on another Mac is read while it is on screen and
    /// the window is in front. It has no file events to say it changed.
    static let remotePollInterval: TimeInterval = 30

    public init(source: ChangesSource) {
        self.source = source
        self.place = source.place
    }

    public var changes: BranchChanges? {
        if case .ready(let changes) = phase { return changes }
        return nil
    }

    var tree: [ChangeTreeNode] { changes.map { ChangeTree.build($0.files) } ?? [] }
    var selectedFile: ChangedFile? { changes?.files.first { $0.path == selection } }

    /// Point the inspector at another checkout, such as when the lane in front changes.
    public func use(_ source: ChangesSource) {
        self.source = source
        place = source.place
        selection = nil
        collapsed = []
        phase = .loading
        diffPhase = .none
        diff = PreparedDiff()
        restartWatching()
        refresh(force: true)
    }

    /// Start reading and watching. Called when the inspector appears.
    public func start() {
        guard !running else { return }
        running = true
        restartWatching()
        refresh(force: true)
    }

    /// Read again after a failure, as the person asked.
    public func retry() {
        if case .ready = phase {} else { phase = .loading }
        refresh(force: true)
    }

    /// Stop everything. A hidden inspector does no work at all.
    public func stop() {
        running = false
        watcher?.stop()
        watcher = nil
        pollTask?.cancel()
        pollTask = nil
        refreshTask?.cancel()
        diffTask?.cancel()
    }

    /// Whether the window is in front. A window behind only notes that something changed.
    public func setActive(_ value: Bool) { setActive(window: value, quickLook: quickLookActive) }

    /// The Quick Look window in front counts as this one in front: its diff has to stay current.
    func setQuickLookActive(_ value: Bool) { setActive(window: windowActive, quickLook: value) }

    private func setActive(window: Bool, quickLook: Bool) {
        let value = window || quickLook
        let cameForward = value && !active
        (windowActive, quickLookActive) = (window, quickLook)
        // A remote checkout says nothing when it changes, so coming forward is a reason to look.
        if value, dirty || (cameForward && place.isRemote) { refresh(force: false) }
        restartPolling()
    }

    /// Something moved: a file event, or the agent finished a turn.
    public func refresh(force: Bool = false) {
        guard running else { return }
        guard active else { dirty = true; return }
        let wait = max(0, Self.minimumInterval - Date().timeIntervalSince(lastStart))
        if force || wait == 0 { run() } else if !pending {
            pending = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                self?.pending = false
                self?.run()
            }
        }
    }

    private func run() {
        dirty = false
        lastStart = Date()
        refreshTask?.cancel()
        let source = source, scope = scope
        refreshTask = Task { [weak self] in
            do {
                let result = try await source.changes(scope: scope)
                guard !Task.isCancelled, let self else { return }
                if self.phase != .ready(result) { self.phase = .ready(result) }
                if let selection = self.selection, !result.files.contains(where: { $0.path == selection }) {
                    self.selection = nil
                } else if self.selection != nil {
                    self.loadDiff(quiet: true)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                switch error {
                case RepoError.notAGitRepository: self.phase = .notRepository
                case RemoteChangesError.unreachable(let host, let detail): self.phase = .unreachable(host: host, detail: detail)
                default: self.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// A remote checkout is read every ``remotePollInterval`` seconds, only
    /// while the inspector is on screen and its window is in front.
    private func restartPolling() {
        pollTask?.cancel()
        pollTask = nil
        guard running, active, place.isRemote else { return }
        let interval = Self.remotePollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                self.refresh(force: false)
            }
        }
    }

    private func restartWatching() {
        watcher?.stop()
        watcher = nil
        restartPolling()
        guard running, !place.isRemote else { return }
        let source = source
        Task { [weak self] in
            let folders = await source.watchedFolders()
            guard let self, self.running else { return }
            self.watcher = ChangesWatcher(folders: folders) { [weak self] in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    private func loadDiff(quiet: Bool = false) {
        diffTask?.cancel()
        hunkIndex = -1
        guard let file = selectedFile, let changes else {
            diffPhase = .none
            diff = PreparedDiff()
            return
        }
        if !quiet { diffPhase = .loading }
        let source = source, cap = showsWholeDiff ? PreparedDiff.wholeRowCap : PreparedDiff.rowCap
        diffTask = Task { [weak self] in
            do {
                let text = try await source.diff(of: file, in: changes)
                let prepared = await Task.detached(priority: .userInitiated) { DiffPreparation.prepare(text, file: file, cap: cap) }.value
                guard !Task.isCancelled, let self, self.selection == file.path else { return }
                if self.diff != prepared { self.diff = prepared }
                self.diffPhase = .ready
            } catch {
                guard !Task.isCancelled, let self, self.selection == file.path else { return }
                self.diffPhase = .failed(error.localizedDescription)
            }
        }
    }

    func isExpanded(_ id: String) -> Binding<Bool> {
        Binding(get: { !self.collapsed.contains(id) }, set: { open in
            if open { self.collapsed.remove(id) } else { self.collapsed.insert(id) }
        })
    }

    /// The files in the outline's order, top to bottom.
    var filesInOrder: [ChangedFile] {
        func files(_ nodes: [ChangeTreeNode]) -> [ChangedFile] {
            nodes.flatMap { node in node.children.map(files) ?? node.file.map { [$0] } ?? [] }
        }
        return files(tree)
    }

    /// The file `delta` places from the chosen one, or nil past either end.
    func file(_ delta: Int) -> ChangedFile? {
        let files = filesInOrder
        guard let here = files.firstIndex(where: { $0.path == selection }), files.indices.contains(here + delta) else { return nil }
        return files[here + delta]
    }

    /// Choose the next or previous file, here and in the outline.
    func stepFile(_ delta: Int) {
        if let file = file(delta) { selection = file.path }
    }

    /// Move to the next or previous hunk; the diff view scrolls to `hunkIndex`.
    func stepHunk(_ delta: Int) {
        guard !diff.hunks.isEmpty else { return }
        hunkIndex = min(max(hunkIndex + delta, 0), diff.hunks.count - 1)
    }
}

/// Turns git's patch text into rows, with the syntax colours DevMate's editor uses.
enum DiffPreparation {
    static func prepare(_ text: String, file: ChangedFile, cap: Int = PreparedDiff.rowCap) -> PreparedDiff {
        let patch = DiffParser.parse(text)
        let hunks = patch.files.flatMap(\.hunks)
        guard !hunks.isEmpty else {
            var empty = PreparedDiff()
            if file.isBinary && file.status != .deleted { empty.emptyReason = "Binary file" }
            else if file.status == .renamed { empty.emptyReason = "Renamed with no other change" }
            else if text.contains("Binary files") { empty.emptyReason = "Binary file" }
            else { empty.emptyReason = "No textual change" }
            return empty
        }
        let language = CodeLanguage.detect(path: file.path, source: "")
        var remaining = cap
        var omitted = 0
        var prepared: [PreparedDiff.Hunk] = []
        var rowID = 0
        for (index, hunk) in hunks.enumerated() {
            let lines = Array(hunk.lines.prefix(max(0, remaining)))
            omitted += hunk.lines.count - lines.count
            remaining -= lines.count
            let joined = lines.map(\.content).joined(separator: "\n")
            let tokens = CodeHighlighter.tokens(in: joined, language: language)
            var offset = 0
            var rows: [PreparedDiff.Row] = []
            for line in lines {
                let length = (line.content as NSString).length
                var text = AttributedString(line.content)
                for token in tokens where token.range.location >= offset && NSMaxRange(token.range) <= offset + length {
                    let local = NSRange(location: token.range.location - offset, length: token.range.length)
                    guard let range = Range(local, in: line.content),
                          let lower = AttributedString.Index(range.lowerBound, within: text),
                          let upper = AttributedString.Index(range.upperBound, within: text) else { continue }
                    text[lower..<upper].foregroundColor = color(for: token.kind)
                }
                offset += length + 1
                let kind: PreparedDiff.Row.Kind
                switch line.kind {
                case .addition: kind = .addition
                case .deletion: kind = .deletion
                case .context: kind = .context
                case .noNewline: kind = .note
                }
                rows.append(.init(id: rowID, kind: kind, old: line.oldLine, new: line.newLine, text: text))
                rowID += 1
            }
            prepared.append(.init(id: index, header: hunk.header, rows: rows))
            if remaining <= 0 { break }
        }
        return PreparedDiff(hunks: prepared, emptyReason: nil, omittedRows: omitted, contentWidth: contentWidth(of: prepared))
    }

    /// Measures only the few lines that look longest: a long diff has too many to measure them all.
    static func contentWidth(of hunks: [PreparedDiff.Hunk]) -> CGFloat {
        let size = NSFont.preferredFont(forTextStyle: .callout).pointSize
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        func columns(_ text: String) -> Int {
            text.unicodeScalars.reduce(0) { $0 + ($1 == "\t" ? 4 : $1.isASCII ? 1 : 2) }
        }
        func widest(_ lines: [String]) -> CGFloat {
            lines.map { (text: $0, columns: columns($0)) }.sorted { $0.columns > $1.columns }.prefix(8)
                .map { ($0.text as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        }
        let rows = widest(hunks.flatMap { $0.rows.map { String($0.text.characters) } }) + DiffRow.gutterWidth + DiffRow.trailingPadding
        let headers = widest(hunks.map(\.header)) + DiffRows.headerPadding * 2
        // A little over, so rounding never cuts the last character.
        return max(rows, headers).rounded(.up) + 4
    }

    private static func color(for kind: CodeTokenKind) -> Color {
        switch kind {
        case .comment: Color(nsColor: .secondaryLabelColor)
        case .string: Color(nsColor: .systemTeal)
        case .keyword: Color(nsColor: .systemPurple)
        case .number: Color(nsColor: .systemIndigo)
        }
    }
}

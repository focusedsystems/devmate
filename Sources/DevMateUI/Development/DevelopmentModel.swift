import AppKit
import DevMateCore
import DevMateGit
import SwiftUI

/// A list read from the provider, with when it was read and what failed.
public struct DevLoaded<Value: Sendable>: Sendable {
    public var value: Value
    public var loadedAt: Date?
    public var isLoading = false
    public var errors: [String] = []
    /// How many repositories the last read got an answer from.
    public var succeeded = 0

    /// Older than this, showing the list reads it again.
    static var freshness: TimeInterval { 5 * 60 }
    var isStale: Bool { loadedAt.map { Date().timeIntervalSince($0) > Self.freshness } ?? true }

    init(value: Value, loadedAt: Date? = nil, errors: [String] = []) {
        self.value = value
        self.loadedAt = loadedAt
        self.errors = errors
    }
}

extension DevLoaded where Value: Equatable {
    /// The state after a read finished. The rows are replaced only when they
    /// differ, so an unchanged background read leaves the list as it was.
    func finished(with rows: Value, errors: [String], succeeded: Int = 0) -> DevLoaded {
        var next = self
        if next.value != rows { next.value = rows }
        next.errors = errors
        next.succeeded = succeeded
        next.loadedAt = Date()
        next.isLoading = false
        return next
    }

    /// Rows and failures so far, while the read goes on.
    func partial(rows: Value, errors: [String]) -> DevLoaded {
        var next = self
        if next.value != rows { next.value = rows }
        next.errors = errors
        return next
    }
}

/// What a list needs to say whether it holds rows.
protocol LoadEmptiness { var isEmptyForLoad: Bool { get } }
extension Array: LoadEmptiness { var isEmptyForLoad: Bool { isEmpty } }
extension DevLoaded where Value: LoadEmptiness {
    /// Every repository the read tried failed, and nothing was found.
    var failedEntirely: Bool { value.isEmptyForLoad && succeeded == 0 && !errors.isEmpty }
}

/// Rows and failures collected from several threads. Once closed it takes
/// nothing more, so a read that ran past its deadline cannot change what was
/// already shown.
private final class Gathered<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int
    private var cursor = 0
    private var finished = 0
    private var succeeded = 0
    private var closed = false
    private var lastPublished = Date.distantPast
    private var rows: [T] = []
    private var errors: [String] = []

    init(total: Int) { self.total = total }

    /// The next repository to read, or nil when none is left or time ran out.
    func next() -> Int? {
        lock.withLock {
            guard !closed, cursor < total else { return nil }
            defer { cursor += 1 }
            return cursor
        }
    }

    func add(_ result: Result<[T], Error>, from repo: String) {
        lock.withLock {
            guard !closed else { return }
            finished += 1
            switch result {
            case .success(let found):
                succeeded += 1
                rows += found
            case .failure(let error): errors.append("\(repo): \(error.localizedDescription)")
            }
        }
    }

    /// What was read so far, at most once every `interval` seconds.
    func snapshotIfDue(every interval: TimeInterval) -> ([T], [String])? {
        lock.withLock {
            guard !closed, Date().timeIntervalSince(lastPublished) >= interval else { return nil }
            lastPublished = Date()
            return (rows, errors.sorted())
        }
    }

    /// Stops taking results. Repositories still being read are one more failure.
    func close(deadline: TimeInterval) -> (rows: [T], errors: [String], succeeded: Int) {
        lock.withLock {
            closed = true
            var all = errors
            let unread = total - finished
            if unread > 0 {
                all.append("\(unread) \(unread == 1 ? "repository was" : "repositories were") not read within \(Int(deadline)) seconds")
            }
            return (rows, all.sorted(), succeeded)
        }
    }
}

/// Lets the first of two racing finishers through.
private final class LinkOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func first() -> Bool { lock.withLock { defer { taken = true }; return !taken } }
}

struct LinkTimeout: LocalizedError {
    var seconds: TimeInterval
    var errorDescription: String? { "The host did not answer within \(Int(seconds)) seconds." }
}

/// Views an app adds to the Development tab. DevMate knows nothing about
/// what they do.
@MainActor
public struct DevelopmentSlots {
    /// Toolbar items after the repository filter, such as a status button.
    public var toolbar: () -> AnyView
    /// Shown in the pull request viewer, under the overview.
    public var pullDetail: (DevPullRequest) -> AnyView
    /// Hands a run to the agent working in its repository, with a prompt
    /// DevMate built from the run and its log. Nil hides Send to Agent.
    public var sendRunToAgent: (@MainActor (DevPipelineRun, String) -> Void)?
    /// Names the pull request or run a web address points at, and its host,
    /// so a link clicked in a description opens in the lightbox. The app
    /// checks every part of the address. Nil sends every link to the browser.
    public var itemAddress: (@MainActor (URL) -> (DevItemAddress, RepoProviderKind)?)?
    /// Pastes pull requests, commits and runs into the app's agent session,
    /// never pressing Return. Nil hides Send to Agent and Copy for Agent.
    public var sendToAgent: DevAgentSend?

    public init(toolbar: @escaping () -> AnyView = { AnyView(EmptyView()) },
                pullDetail: @escaping (DevPullRequest) -> AnyView = { _ in AnyView(EmptyView()) },
                sendRunToAgent: (@MainActor (DevPipelineRun, String) -> Void)? = nil,
                itemAddress: (@MainActor (URL) -> (DevItemAddress, RepoProviderKind)?)? = nil,
                sendToAgent: DevAgentSend? = nil) {
        self.sendToAgent = sendToAgent
        self.sendRunToAgent = sendRunToAgent
        self.itemAddress = itemAddress
        self.toolbar = toolbar
        self.pullDetail = pullDetail
    }
}

/// The Development tab: Repos, Pulls, Commits, Pipelines and Skills. An app
/// keeps one for its lifetime, so switching tabs keeps what was read.
@MainActor
public final class DevelopmentModel: ObservableObject {
    public enum Segment: String, CaseIterable, Hashable, Sendable {
        case repos = "Repos"
        case pullRequests = "Pulls"
        case commits = "Commits"
        case pipelines = "Pipelines"
        case skills = "Skills"

        public var title: String { rawValue }
    }

    /// A pull request waiting for the person to confirm its checkout, and why.
    public struct PendingCheckout: Identifiable {
        public let pull: DevPullRequest
        public let risk: PullRequestRisk
        let request: SafeLaneRequest
        public var id: String { pull.id }
    }

    public let repos: RepoWorkspaceModel
    /// One provider per host, in the order the host chips show. Every list
    /// mixes the hosts' rows, and each row is read and acted on through the
    /// provider of its repository's host.
    public let providers: [any DevelopmentProvider]
    /// The first host's provider.
    public var provider: any DevelopmentProvider { providers[0] }
    let slots: DevelopmentSlots
    private let cache: DiskCache?
    private let defaults: UserDefaults
    private let home: URL
    /// The longest a list read takes in all. A repository not read by then is
    /// reported as a failure, and what was read shows.
    private let loadDeadline: TimeInterval
    private let linkTimeout: TimeInterval

    /// Opens a plain shell lane in a pull request's checkout.
    public var onOpenCheckout: ((DevRepo, SafeLaneRequest, URL) -> Void)?

    @Published public var segment: Segment {
        didSet { defaults.set(segment.rawValue, forKey: Self.segmentKey) }
    }
    /// Commits, Pipelines and Pulls show one repository, by registry id, or all.
    @Published public var repoFilter: String? {
        didSet { defaults.set(repoFilter, forKey: Self.filterKey) }
    }
    @Published public var search = ""
    /// Pulls, Commits and Pipelines show one host's rows, or every host's.
    @Published public var hostFilter: RepoProviderKind? {
        didSet { defaults.set(hostFilter?.rawValue, forKey: Self.hostKey) }
    }
    /// Pipelines shows runs in one state, or all.
    @Published var runFilter: DevRunFilter?

    @Published private(set) var commits = DevLoaded<[DevCommit]>(value: [])
    @Published private(set) var runs = DevLoaded<[DevPipelineRun]>(value: [])
    @Published private(set) var pulls = DevLoaded<[DevPullRequest]>(value: [])
    @Published private(set) var skills = DevLoaded<[SkillCatalog.Skill]>(value: [])

    /// The item a link named, and how reading it is going. Separate from the lists.
    @Published public private(set) var link: DevLinkState?
    @Published private(set) var linked: DevLinkedItem?
    private var linkToken = 0
    private var linkHost: RepoProviderKind?

    @Published var selectedCommit: DevCommit.ID?
    @Published public var selectedRun: DevPipelineRun.ID?
    @Published public var selectedPull: DevPullRequest.ID?
    @Published var selectedSkill: SkillCatalog.Skill.ID?
    @Published public var actionError: String?
    @Published var pendingCheckout: PendingCheckout?
    /// A run waiting for the person to confirm cancelling it.
    @Published var pendingCancel: DevPipelineRun?
    @Published private(set) var busyRuns: Set<DevPipelineRun.ID> = []
    @Published private(set) var checkingOut: Set<DevPullRequest.ID> = []

    /// Pulls shows only pull requests the signed-in person opened or reviews.
    /// Turning it on turns Others off.
    @Published public var pullsOnlyMine: Bool {
        didSet {
            defaults.set(pullsOnlyMine, forKey: Self.mineKey)
            if pullsOnlyMine, pullsOnlyOthers { pullsOnlyOthers = false }
        }
    }
    /// Pulls shows only pull requests someone else opened, the opposite of
    /// Mine. Turning it on turns Mine off.
    @Published public var pullsOnlyOthers: Bool {
        didSet {
            defaults.set(pullsOnlyOthers, forKey: Self.othersKey)
            if pullsOnlyOthers, pullsOnlyMine { pullsOnlyMine = false }
        }
    }
    /// Pulls lists the least recently changed first.
    @Published public var pullsOldestFirst: Bool {
        didSet { defaults.set(pullsOldestFirst, forKey: Self.oldestKey) }
    }
    /// Pulls groups its rows under their repository.
    @Published public var pullsGroupedByRepo: Bool {
        didSet { defaults.set(pullsGroupedByRepo, forKey: Self.groupedKey) }
    }
    /// Repository groups the person collapsed, by repository name.
    @Published public var collapsedPullGroups: Set<String> {
        didSet { defaults.set(collapsedPullGroups.sorted(), forKey: Self.collapsedKey) }
    }
    /// Who is signed in to each host, once read. A host missing here has not
    /// answered yet or cannot say; Mine and Others then leave its rows out.
    @Published public private(set) var viewers: [RepoProviderKind: DevViewer] = [:]
    @Published private(set) var viewerProblem: String?
    private var readingViewers: Set<RepoProviderKind> = []

    /// Who is signed in to the first host.
    public var viewer: DevViewer? { viewers[provider.kind] }

    private static let segmentKey = "devmate.development.segment"
    private static let filterKey = "devmate.development.repoFilter"
    private static let mineKey = "devmate.development.pullsOnlyMine"
    private static let othersKey = "devmate.development.pullsOnlyOthers"
    private static let hostKey = "devmate.development.host"
    /// The lightbox over the view, and the places it has shown.
    @Published public var lightbox: LightboxHistory<DevLightboxItem>?
    private static let oldestKey = "devmate.development.pullsOldestFirst"
    private static let groupedKey = "devmate.development.pullsGroupedByRepo"
    private static let collapsedKey = "devmate.development.pullsCollapsedGroups"

    public convenience init(provider: any DevelopmentProvider, source: RegistryRepoSource,
                            protectedBranches: Set<String> = ["main", "master"], cache: DiskCache? = nil,
                            repoSlots: RepoWorkspaceSlots = RepoWorkspaceSlots(),
                            slots: DevelopmentSlots = DevelopmentSlots(), repoOrder: [String] = [],
                            defaults: UserDefaults = .standard,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            loadDeadline: TimeInterval = 90, linkTimeout: TimeInterval = 25) {
        self.init(providers: [provider], source: source, protectedBranches: protectedBranches, cache: cache,
                  repoSlots: repoSlots, slots: slots, repoOrder: repoOrder, defaults: defaults, home: home,
                  loadDeadline: loadDeadline, linkTimeout: linkTimeout)
    }

    /// A model over several hosts, one provider each, such as GitHub and
    /// Azure DevOps. Its lists mix the hosts' rows, with host chips to show one.
    /// A second provider of a host already given is ignored.
    public init(providers: [any DevelopmentProvider], source: RegistryRepoSource,
                protectedBranches: Set<String> = ["main", "master"], cache: DiskCache? = nil,
                repoSlots: RepoWorkspaceSlots = RepoWorkspaceSlots(), slots: DevelopmentSlots = DevelopmentSlots(),
                repoOrder: [String] = [],
                defaults: UserDefaults = .standard,
                home: URL = FileManager.default.homeDirectoryForCurrentUser,
                loadDeadline: TimeInterval = 90, linkTimeout: TimeInterval = 25) {
        precondition(!providers.isEmpty, "A development model needs at least one provider.")
        var unique: [any DevelopmentProvider] = []
        for candidate in providers where !unique.contains(where: { $0.kind == candidate.kind }) { unique.append(candidate) }
        let providers = unique
        self.loadDeadline = loadDeadline
        self.linkTimeout = linkTimeout
        self.providers = providers
        self.cache = cache
        self.slots = slots
        self.defaults = defaults
        self.home = home
        repos = RepoWorkspaceModel(source: source, protectedBranches: protectedBranches, slots: repoSlots,
                                   preferredOrder: repoOrder, defaults: defaults)
        repos.worktrees.mergedHeads = { repo, base in
            guard let provider = providers.first(where: { $0.kind == repo.provider }), repo.kind == .repo,
                  repo.remote != nil else {
                return .unavailable("this app cannot look up its pull requests")
            }
            // Provider calls block.
            return await Task.detached {
                do {
                    return MergedHeads.known(try provider.mergedHeads(in: repo, base: base))
                } catch {
                    return .unavailable((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                }
            }.value
        }
        segment = Segment(rawValue: defaults.string(forKey: Self.segmentKey) ?? "") ?? .repos
        repoFilter = defaults.string(forKey: Self.filterKey)
        pullsOnlyMine = defaults.bool(forKey: Self.mineKey)
        pullsOnlyOthers = defaults.bool(forKey: Self.othersKey) && !defaults.bool(forKey: Self.mineKey)
        let savedHost = defaults.string(forKey: Self.hostKey).flatMap(RepoProviderKind.init(rawValue:))
        hostFilter = providers.count > 1 && providers.contains(where: { $0.kind == savedHost }) ? savedHost : nil
        pullsOldestFirst = defaults.bool(forKey: Self.oldestKey)
        pullsGroupedByRepo = defaults.bool(forKey: Self.groupedKey)
        collapsedPullGroups = Set(defaults.stringArray(forKey: Self.collapsedKey) ?? [])
        if let cached = cache?.load([DevCommit].self, key: "development.commits") { commits.value = cached.value }
        if let cached = cache?.load([DevPipelineRun].self, key: "development.runs") { runs.value = cached.value }
        if let cached = cache?.load([DevPullRequest].self, key: "development.pulls") { pulls.value = cached.value }
        repos.reloadRecords()
        if !segments.contains(segment) { segment = .repos }
    }

    /// The segments this provider supports, in their fixed order.
    public var segments: [Segment] {
        Segment.allCases.filter { segment in
            switch segment {
            case .repos, .skills: return true
            case .pullRequests: return providers.contains { $0.capabilities.contains(.pullRequests) }
            case .commits: return providers.contains { $0.capabilities.contains(.commits) }
            case .pipelines: return providers.contains { $0.capabilities.contains(.pipelines) }
            }
        }
    }

    /// The hosts this model reads, in chip order.
    public var hosts: [RepoProviderKind] { providers.map(\.kind) }

    /// Repositories one of the providers can read.
    var hostedRepos: [DevRepo] {
        let kinds = Set(hosts)
        return repos.allRepos.filter { kinds.contains($0.provider) && $0.kind == .repo && $0.remote != nil }
    }

    /// The provider for a repository's host; the first one for a host none reads.
    func provider(for repo: DevRepo) -> any DevelopmentProvider {
        providers.first { $0.kind == repo.provider } ?? provider
    }

    /// The host of the repository with this registry id.
    /// What Send to Agent hands over for a pull request, commit or run.
    func agentContext(_ pull: DevPullRequest) -> DevAgentContext {
        .pull(pull, host: host(ofRepo: pull.repoID).chipTitle)
    }

    func agentContext(_ commit: DevCommit) -> DevAgentContext {
        .commit(commit, host: host(ofRepo: commit.repoID).chipTitle)
    }

    func agentContext(_ run: DevPipelineRun) -> DevAgentContext {
        .run(run, host: host(ofRepo: run.repoID).chipTitle)
    }

    func host(ofRepo id: String) -> RepoProviderKind {
        repoHosts[id] ?? provider.kind
    }

    /// The provider for the repository with this registry id.
    func provider(forRepo id: String) -> any DevelopmentProvider {
        let kind = host(ofRepo: id)
        return providers.first { $0.kind == kind } ?? provider
    }

    /// Each listed repository's host, by registry id.
    private var repoHosts: [String: RepoProviderKind] {
        var found: [String: RepoProviderKind] = [:]
        for repo in repos.allRepos where found[repo.id] == nil { found[repo.id] = repo.provider }
        return found
    }

    /// Whether a row of the repository with this id passes the host filter.
    private func matchesHost(_ repoID: String, in hosts: [String: RepoProviderKind]) -> Bool {
        guard let hostFilter else { return true }
        return (hosts[repoID] ?? provider.kind) == hostFilter
    }

    /// A host chip: shows that host only, or every host again. The repository
    /// filter belongs to one host, so it clears.
    public func toggleHost(_ host: RepoProviderKind) {
        hostFilter = hostFilter == host ? nil : host
        repoFilter = nil
    }

    /// The one repository with this registry id. Refuses a missing or
    /// repeated id rather than act on a guess.
    func resolve(_ id: String) throws -> DevRepo {
        let found = hostedRepos.filter { $0.id == id }
        guard found.count == 1, let repo = found.first else {
            throw RepoError.invalidArgument(found.isEmpty
                ? "This repository is no longer in the app's list."
                : "More than one repository in the app's list has the id \(id), so nothing was done.")
        }
        return repo
    }

    // MARK: Loading

    /// Reads the open segment's list again when it is older than `age`
    /// seconds. For an app's own cadence and for the window becoming key: it
    /// is quiet, replacing rows only when they changed.
    public func refreshIfOlder(than age: TimeInterval) {
        let loaded: Date?
        switch segment {
        case .commits: loaded = commits.loadedAt
        case .pipelines: loaded = runs.loadedAt
        case .pullRequests: loaded = pulls.loadedAt
        case .skills: loaded = skills.loadedAt
        case .repos:
            // The workspace reads its own status every half minute while shown.
            repos.reloadRecords()
            return
        }
        guard loaded.map({ Date().timeIntervalSince($0) > age }) ?? true else { return }
        load(force: true)
    }

    /// Reads the open segment's list when it is stale, or always with `force`.
    public func load(_ segment: Segment? = nil, force: Bool = false) {
        repos.reloadRecords()
        switch segment ?? self.segment {
        case .repos:
            if force { Task { await repos.refreshStatuses() } }
        case .commits: loadCommits(force: force)
        case .pipelines: loadRuns(force: force)
        case .pullRequests: loadPulls(force: force)
        case .skills: loadSkills(force: force)
        }
    }

    /// One list from every repository, within `loadDeadline`. A repository that
    /// fails or is not read in time is named in the errors, and the rest still
    /// show. `progress` gets what was read so far, about once a second.
    private func gather<T: Sendable>(progress: @escaping @MainActor @Sendable ([T], [String]) -> Void,
                                     _ read: @escaping @Sendable (any DevelopmentProvider, DevRepo) throws -> [T]) async
        -> (rows: [T], errors: [String], succeeded: Int) {
        let targets = hostedRepos.map { (repo: $0, provider: provider(for: $0)) }
        let deadline = loadDeadline
        return await Self.offMain {
            let gathered = Gathered<T>(total: targets.count)
            let group = DispatchGroup()
            let workers = min(targets.count, max(4, min(12, ProcessInfo.processInfo.activeProcessorCount)))
            for _ in 0..<workers {
                group.enter()
                // Their own threads: a link's read never waits behind these.
                Thread.detachNewThread {
                    while let index = gathered.next() {
                        let (repo, provider) = targets[index]
                        gathered.add(Result { try read(provider, repo) }, from: repo.name)
                        if let (rows, errors) = gathered.snapshotIfDue(every: 1) {
                            Task { @MainActor in progress(rows, errors) }
                        }
                    }
                    group.leave()
                }
            }
            _ = group.wait(timeout: .now() + deadline)
            let result = gathered.close(deadline: deadline)
            return (result.rows, result.errors, result.succeeded)
        }
    }

    /// Provider calls block on a process, so they never run on the main actor
    /// or a Swift concurrency thread.
    nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    nonisolated static func offMainThrowing<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await offMain { Result { try work() } }.get()
    }

    func loadCommits(force: Bool = false) {
        guard !commits.isLoading, force || commits.isStale else { return }
        commits.isLoading = true
        Task {
            let newest: @Sendable ([DevCommit]) -> [DevCommit] = { $0.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) } }
            let found = await gather(progress: { [weak self] rows, errors in
                guard let self, self.commits.isLoading else { return }
                self.commits = self.commits.partial(rows: newest(rows), errors: errors)
            }) { provider, repo in try provider.commits(in: repo) }
            let sorted = newest(found.rows)
            commits = commits.finished(with: sorted, errors: found.errors, succeeded: found.succeeded)
            if !commits.failedEntirely { cache?.save(sorted, key: "development.commits") }
        }
    }

    func loadRuns(force: Bool = false) {
        guard !runs.isLoading, force || runs.isStale else { return }
        runs.isLoading = true
        Task {
            let newest: @Sendable ([DevPipelineRun]) -> [DevPipelineRun] = { $0.sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) } }
            let found = await gather(progress: { [weak self] rows, errors in
                guard let self, self.runs.isLoading else { return }
                self.runs = self.runs.partial(rows: newest(rows), errors: errors)
            }) { provider, repo in try provider.runs(in: repo) }
            let sorted = newest(found.rows)
            runs = runs.finished(with: sorted, errors: found.errors, succeeded: found.succeeded)
            if !runs.failedEntirely { cache?.save(sorted, key: "development.runs") }
        }
    }

    /// Reads who is signed in to each host, once, for Mine and Others.
    func loadViewer() {
        for provider in providers where viewers[provider.kind] == nil && !readingViewers.contains(provider.kind) {
            readingViewers.insert(provider.kind)
            let kind = provider.kind
            Task {
                defer { readingViewers.remove(kind) }
                do {
                    if let found = try await Self.offMainThrowing({ try provider.viewer() }) {
                        viewers[kind] = found
                        viewerProblem = nil
                    } else if viewers.isEmpty {
                        viewerProblem = "This host does not say who is signed in."
                    }
                } catch {
                    if viewers.isEmpty { viewerProblem = "Could not read who is signed in: \(error.localizedDescription)" }
                }
            }
        }
    }

    /// Whether the signed-in person opened this pull request or reviews it.
    public func isMine(_ pull: DevPullRequest) -> Bool {
        pull.involves(viewers[host(ofRepo: pull.repoID)])
    }

    /// Whether someone other than the signed-in person opened it. False while
    /// the host has not said who is signed in.
    public func isOthers(_ pull: DevPullRequest) -> Bool {
        guard let viewer = viewers[host(ofRepo: pull.repoID)], !viewer.names.isEmpty else { return false }
        return !pull.isAuthored(by: viewer)
    }

    func loadPulls(force: Bool = false) {
        loadViewer()
        guard !pulls.isLoading, force || pulls.isStale else { return }
        pulls.isLoading = true
        Task {
            let newest: @Sendable ([DevPullRequest]) -> [DevPullRequest] = { $0.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) } }
            let found = await gather(progress: { [weak self] rows, errors in
                guard let self, self.pulls.isLoading else { return }
                self.pulls = self.pulls.partial(rows: newest(rows), errors: errors)
            }) { provider, repo in try provider.pullRequests(in: repo) }
            let sorted = newest(found.rows)
            pulls = pulls.finished(with: sorted, errors: found.errors, succeeded: found.succeeded)
            if !pulls.failedEntirely { cache?.save(sorted, key: "development.pulls") }
        }
    }

    func loadSkills(force: Bool = false) {
        guard !skills.isLoading, force || skills.isStale else { return }
        skills.isLoading = true
        let folders = repos.allRepos.map { (name: $0.name, path: $0.localPath) }
        let home = self.home
        Task {
            let found = await Self.offMain {
                SkillCatalog.scan(repos: folders.map { (name: $0.name, folder: URL(fileURLWithPath: $0.path, isDirectory: true)) },
                                  home: home)
            }
            skills = DevLoaded(value: found, loadedAt: Date())
        }
    }

    // MARK: Filtering

    private func matchesRepo(_ repoID: String) -> Bool { repoFilter.map { $0 == repoID } ?? true }
    private var needle: String { search.trimmingCharacters(in: .whitespaces).lowercased() }

    /// The link's item goes first when the list does not hold it, unless the
    /// person has narrowed the list.
    private var showsLinkedItem: Bool { repoFilter == nil && needle.isEmpty }

    var visibleCommits: [DevCommit] {
        let hosts = repoHosts
        var rows = commits.value.filter { commit in
            matchesHost(commit.repoID, in: hosts) && matchesRepo(commit.repoID) && (needle.isEmpty
                || commit.message.lowercased().contains(needle)
                || (commit.author ?? "").lowercased().contains(needle)
                || commit.sha.hasPrefix(needle))
        }
        if showsLinkedItem, let commit = linkedCommit, !rows.contains(where: { $0.id == commit.id }) { rows.insert(commit, at: 0) }
        return rows
    }

    var visibleRuns: [DevPipelineRun] {
        var rows = scopedRuns.filter { run in
            (runFilter.map { $0.includes(run.state) } ?? true) && (needle.isEmpty
                || run.title.lowercased().contains(needle)
                || run.pipeline.lowercased().contains(needle)
                || run.repo.lowercased().contains(needle)
                || (run.branch ?? "").lowercased().contains(needle))
        }
        if showsLinkedItem, runFilter == nil, let run = linkedRun, !rows.contains(where: { $0.id == run.id }) { rows.insert(run, at: 0) }
        return rows
    }

    /// Runs on the chosen host and repository, before the state filter, so
    /// the state pills' counts stay put while one is picked.
    private var scopedRuns: [DevPipelineRun] {
        let hosts = repoHosts
        return runs.value.filter { matchesHost($0.repoID, in: hosts) && matchesRepo($0.repoID) }
    }

    /// How many runs a state pill would show.
    func runCount(_ filter: DevRunFilter) -> Int { scopedRuns.filter { filter.includes($0.state) }.count }

    /// A state pill: shows runs in that state, or all again.
    func toggleRunFilter(_ filter: DevRunFilter) { runFilter = runFilter == filter ? nil : filter }

    /// Rows on one host, before any other filter, for its chip's count.
    func pullCount(host: RepoProviderKind) -> Int { count(pulls.value.map(\.repoID), on: host) }
    func runCount(host: RepoProviderKind) -> Int { count(runs.value.map(\.repoID), on: host) }
    func commitCount(host: RepoProviderKind) -> Int { count(commits.value.map(\.repoID), on: host) }

    private func count(_ repoIDs: [String], on host: RepoProviderKind) -> Int {
        let hosts = repoHosts
        return repoIDs.filter { (hosts[$0] ?? provider.kind) == host }.count
    }

    /// The repository menu's entries for one list: the repositories on the
    /// chosen host that have rows, with how many each has.
    func repoEntries(_ repoIDs: [String]) -> [DevRepoFilterEntry] {
        let hosts = repoHosts
        var counts: [String: Int] = [:]
        for id in repoIDs where matchesHost(id, in: hosts) { counts[id, default: 0] += 1 }
        return hostedRepos.compactMap { repo in
            guard let count = counts[repo.id] else { return nil }
            return DevRepoFilterEntry(repo: repo, count: count)
        }
    }

    var visiblePulls: [DevPullRequest] {
        let hosts = repoHosts
        var rows = pulls.value.filter { pull in
            matchesHost(pull.repoID, in: hosts) && matchesRepo(pull.repoID) && (needle.isEmpty
                || pull.title.lowercased().contains(needle)
                || "\(pull.number)" == needle.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                || (pull.author ?? "").lowercased().contains(needle)
                || (pull.headBranch ?? "").lowercased().contains(needle))
        }
        if pullsOnlyMine { rows = rows.filter(isMine) }
        if pullsOnlyOthers { rows = rows.filter(isOthers) }
        rows = Self.sortedPulls(rows, oldestFirst: pullsOldestFirst)
        if showsLinkedItem, let pull = linkedPull, !rows.contains(where: { $0.id == pull.id }) { rows.insert(pull, at: 0) }
        return rows
    }

    /// Most recently changed first, or least recently with `oldestFirst`.
    /// Ties keep the host's order by number, newest first.
    nonisolated static func sortedPulls(_ rows: [DevPullRequest], oldestFirst: Bool) -> [DevPullRequest] {
        rows.sorted { lhs, rhs in
            let left = lhs.updatedAt ?? .distantPast
            let right = rhs.updatedAt ?? .distantPast
            if left == right { return lhs.number > rhs.number }
            return oldestFirst ? left < right : left > right
        }
    }

    /// Visible pull requests under their repository, the busiest first.
    var visiblePullGroups: [(repo: String, pulls: [DevPullRequest])] {
        Self.groupedPulls(visiblePulls)
    }

    nonisolated static func groupedPulls(_ rows: [DevPullRequest]) -> [(repo: String, pulls: [DevPullRequest])] {
        var order: [String] = []
        var groups: [String: [DevPullRequest]] = [:]
        for pull in rows {
            if groups[pull.repo] == nil { order.append(pull.repo) }
            groups[pull.repo, default: []].append(pull)
        }
        return order.map { ($0, groups[$0] ?? []) }
            .sorted { $0.1.count == $1.1.count ? $0.0.localizedStandardCompare($1.0) == .orderedAscending : $0.1.count > $1.1.count }
    }

    /// Open pull requests read, before any filter. For an app's own host
    /// switch, so its counts stay put while the person filters.
    public var openPullCount: Int { pulls.value.count }

    /// How many of the open pull requests the signed-in person is part of,
    /// on the chosen host.
    public var minePullCount: Int { hostScopedPulls.filter(isMine).count }

    /// How many of the open pull requests someone else opened, on the chosen host.
    public var othersPullCount: Int { hostScopedPulls.filter(isOthers).count }

    private var hostScopedPulls: [DevPullRequest] {
        let hosts = repoHosts
        return pulls.value.filter { matchesHost($0.repoID, in: hosts) }
    }

    /// Collapses or expands one repository group, or every group with `all`.
    public func togglePullGroup(_ repo: String, all: Bool) {
        let collapse = !collapsedPullGroups.contains(repo)
        if all {
            setAllPullGroups(collapsed: collapse)
        } else if collapse {
            collapsedPullGroups.insert(repo)
        } else {
            collapsedPullGroups.remove(repo)
        }
    }

    public func setAllPullGroups(collapsed: Bool) {
        collapsedPullGroups = collapsed ? Set(visiblePulls.map(\.repo)) : []
    }

    var visibleSkills: [SkillCatalog.Skill] {
        skills.value.filter { skill in
            needle.isEmpty || skill.name.lowercased().contains(needle)
                || skill.description.lowercased().contains(needle) || skill.source.lowercased().contains(needle)
        }
    }

    var commit: DevCommit? { commits.value.first { $0.id == selectedCommit } ?? linkedCommit.flatMap { $0.id == selectedCommit ? $0 : nil } }
    public var run: DevPipelineRun? { runs.value.first { $0.id == selectedRun } ?? linkedRun.flatMap { $0.id == selectedRun ? $0 : nil } }
    public var pull: DevPullRequest? { pulls.value.first { $0.id == selectedPull } ?? linkedPull.flatMap { $0.id == selectedPull ? $0 : nil } }
    var skill: SkillCatalog.Skill? { skills.value.first { $0.id == selectedSkill } }

    /// The address of what is selected in the open segment.
    public var selectedURL: String? {
        switch segment {
        case .repos, .skills: return nil
        case .commits: return commit?.url
        case .pipelines: return run?.url
        case .pullRequests: return pull?.url
        }
    }


    // MARK: Links

    public struct DevLinkState: Equatable, Sendable {
        public enum Phase: Equatable, Sendable {
            case reading
            case shown
            case failed(String)
        }

        public var address: DevItemAddress
        public var phase: Phase
    }

    private var linkedPull: DevPullRequest? { if case .pull(let item)? = linked { item } else { nil } }
    private var linkedCommit: DevCommit? { if case .commit(let item)? = linked { item } else { nil } }
    private var linkedRun: DevPipelineRun? { if case .run(let item)? = linked { item } else { nil } }

    /// The last two parts of a remote, in lower case, so `owner/repo`, a clone
    /// address and `Project/Repo` compare alike.
    static func remoteKey(_ remote: String) -> String {
        var text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(".git") { text.removeLast(4) }
        let parts = text.replacingOccurrences(of: ":", with: "/").split(separator: "/").map(String.init)
        return parts.suffix(2).joined(separator: "/").lowercased()
    }

    /// The listed repository a link names, or a stand-in for one the app does
    /// not list, so its item still reads.
    func repo(for address: DevItemAddress, host: RepoProviderKind? = nil) -> DevRepo {
        let kind = host.flatMap { hosts.contains($0) ? $0 : nil } ?? Self.host(of: address, among: hosts)
        let key = Self.remoteKey(address.remote)
        if let found = hostedRepos.first(where: { $0.provider == kind && Self.remoteKey($0.remote ?? "") == key }) {
            return found
        }
        return DevRepo(id: "link:" + address.remote, name: address.repoName, path: "", remote: address.remote,
                       provider: kind)
    }

    /// The host an address is on: Azure DevOps when it names an
    /// organisation, else the first host other than Azure DevOps.
    nonisolated static func host(of address: DevItemAddress, among hosts: [RepoProviderKind]) -> RepoProviderKind {
        if address.organization != nil, hosts.contains(.azureDevOps) { return .azureDevOps }
        return hosts.first { $0 != .azureDevOps } ?? hosts.first ?? .github
    }

    /// Shows what a link names: switches to its segment and reads that one
    /// item, apart from the list, which loads as it always does. The item
    /// appears as soon as it arrives. If it cannot be read within `linkTimeout`
    /// seconds, `link` says why, and `retryLink()` tries again.
    /// `host` names the host the address is on; without it, an address that
    /// names an organisation is on Azure DevOps and any other on the first
    /// other host.
    public func openLink(_ address: DevItemAddress, host: RepoProviderKind? = nil) {
        linkToken += 1
        let token = linkToken
        linked = nil
        // Whatever was selected before is not what the link names, and its
        // details must not stay on screen while the item is read.
        clearSelection()
        let target: Segment = switch address.kind {
        case .pull: .pullRequests
        case .commit: .commits
        case .run: .pipelines
        }
        repoFilter = nil
        hostFilter = nil
        search = ""
        guard segments.contains(target) else {
            link = DevLinkState(address: address, phase: .failed("This host cannot show \(address.title)."))
            return
        }
        segment = target
        link = DevLinkState(address: address, phase: .reading)
        let repo = repo(for: address, host: host)
        linkHost = repo.provider
        let provider = provider(for: repo)
        let timeout = linkTimeout
        Task {
            let result = await Self.readItem(within: timeout) { try provider.item(at: address, in: repo) }
            guard token == linkToken else { return }
            switch result {
            case .success(let item): show(Self.placed(item, address: address, in: hostedRepos), for: address)
            case .failure(let error):
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                link = DevLinkState(address: address, phase: .failed(message))
            }
        }
    }

    /// A build names no repository; the listed one with its name takes it.
    static func placed(_ item: DevLinkedItem, address: DevItemAddress, in hosted: [DevRepo]) -> DevLinkedItem {
        guard case .run(var run) = item else { return item }
        let project = address.remote.split(separator: "/").first.map(String.init) ?? ""
        let key = remoteKey(project + "/" + run.repo)
        guard let found = hosted.first(where: { remoteKey($0.remote ?? "") == key }) else { return item }
        run.repoID = found.id
        run.repo = found.name
        return .run(run)
    }

    private func show(_ item: DevLinkedItem, for address: DevItemAddress) {
        linked = item
        link = DevLinkState(address: address, phase: .shown)
        switch item {
        case .pull(let pull): selectedPull = pull.id
        case .commit(let commit): selectedCommit = commit.id
        case .run(let run): selectedRun = run.id
        }
    }

    /// Reads the link's item again after it failed.
    public func retryLink() {
        guard let address = link?.address else { return }
        openLink(address, host: linkHost)
    }

    /// For the app's refresh command: a failed link is tried again.
    public func retryLinkIfFailed() {
        if case .failed? = link?.phase { retryLink() }
    }

    public func dismissLink() {
        linkToken += 1
        if let item = linked {
            switch item {
            case .pull(let pull): if selectedPull == pull.id { selectedPull = nil }
            case .commit(let commit): if selectedCommit == commit.id { selectedCommit = nil }
            case .run(let run): if selectedRun == run.id { selectedRun = nil }
            }
        }
        link = nil
        linked = nil
    }

    /// Selects nothing in Pulls, Commits and Pipelines, so no details show.
    public func clearSelection() {
        selectedPull = nil
        selectedCommit = nil
        selectedRun = nil
    }

    /// Runs a blocking read on a thread of its own and gives up waiting after
    /// `seconds`. The read is not interrupted, but its answer is dropped.
    nonisolated static func readItem<T: Sendable>(within seconds: TimeInterval,
                                                  _ work: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        await withCheckedContinuation { continuation in
            let once = LinkOnce()
            Thread.detachNewThread {
                let result = Result { try work() }
                if once.first() { continuation.resume(returning: result) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if once.first() { continuation.resume(returning: .failure(LinkTimeout(seconds: seconds))) }
            }
        }
    }

    // MARK: Pipelines

    public func rerun(_ run: DevPipelineRun, failedOnly: Bool) {
        perform(on: run) { provider, repo in try provider.rerun(run, in: repo, failedOnly: failedOnly) }
    }

    /// Asks first: cancelling stops work that is running.
    public func requestCancel(_ run: DevPipelineRun) { pendingCancel = run }

    func confirmCancel() {
        guard let run = pendingCancel else { return }
        pendingCancel = nil
        perform(on: run) { provider, repo in try provider.cancel(run, in: repo) }
    }

    private func perform(on run: DevPipelineRun,
                         _ work: @escaping @Sendable (any DevelopmentProvider, DevRepo) throws -> Void) {
        let repo: DevRepo
        do {
            repo = try resolve(run.repoID)
        } catch {
            actionError = error.localizedDescription
            return
        }
        let provider = provider(for: repo)
        busyRuns.insert(run.id)
        Task {
            defer { busyRuns.remove(run.id) }
            do {
                try await Self.offMainThrowing { try work(provider, repo) }
                // The host takes a moment to queue the new attempt.
                try? await Task.sleep(for: .seconds(2))
                loadRuns(force: true)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// Read a run's log, then copy it with its header line, or hand it to
    /// the app's agent with the whole text in a private temporary file.
    func copyLog(of run: DevPipelineRun) {
        Task {
            do { DevWeb.copy(RunReport.copy(run, log: try await log(of: run))) } catch { actionError = error.localizedDescription }
        }
    }

    func sendToAgent(_ run: DevPipelineRun, log known: String? = nil) {
        guard let send = slots.sendRunToAgent else { return }
        Task {
            do {
                let text: String
                if let known { text = known } else { text = try await log(of: run) }
                let file = RunReport.writeFullLog(RunReport.copy(run, log: text), runID: run.runID)
                send(run, RunReport.prompt(run, log: text, fullLog: file))
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    func log(of run: DevPipelineRun) async throws -> String {
        let repo = try resolve(run.repoID)
        let provider = provider(for: repo)
        return try await Self.offMainThrowing { try provider.log(of: run, in: repo) }
    }

    /// What the run view reads from, or nil when the host cannot show a run's
    /// stages, jobs and steps.
    func runDetailProvider(for run: DevPipelineRun) -> (any RunDetailProvider)? {
        guard let repo = try? resolve(run.repoID) else { return nil }
        return provider(for: repo).runDetail(for: run, in: repo)
    }

    public func isBusy(_ run: DevPipelineRun) -> Bool { busyRuns.contains(run.id) }

    // MARK: Commits

    /// One commit's diff, with any withheld path taken out. Nil when the host
    /// could not produce it.
    func diff(of commit: DevCommit) async throws -> (text: String, withheldFiles: Int, isWithheld: Bool)? {
        let repo = try resolve(commit.repoID)
        let provider = provider(for: repo)
        guard let text = try await Self.offMainThrowing({ try provider.commitDiff(of: commit, in: repo) }) else { return nil }
        let filtered = WithheldDiff.filter(text, withheld: repos.slots.withheld)
        return (filtered.text, filtered.removedFiles, filtered.isWithheldEntirely)
    }

    /// Visible commits under their repository, the most recently changed first.
    var visibleCommitGroups: [(repoID: String, repo: String, commits: [DevCommit])] {
        var order: [String] = []
        var groups: [String: [DevCommit]] = [:]
        for commit in visibleCommits {
            if groups[commit.repoID] == nil { order.append(commit.repoID) }
            groups[commit.repoID, default: []].append(commit)
        }
        return order.map { id in (id, groups[id]?.first?.repo ?? id, groups[id] ?? []) }
    }

    // MARK: Pull requests

    func detail(of pull: DevPullRequest) async throws -> DevPullDetail {
        let repo = try resolve(pull.repoID)
        let provider = provider(for: repo)
        var detail = try await Self.offMainThrowing { try provider.detail(of: pull, in: repo) }
        let filtered = WithheldDiff.filter(detail.diff, withheld: repos.slots.withheld)
        detail.diff = filtered.text
        detail.diffIsWithheld = filtered.isWithheldEntirely
        detail.withheldFiles = filtered.removedFiles
        return detail
    }

    func perform(_ action: DevPullAction, on pull: DevPullRequest) async throws {
        let repo = try resolve(pull.repoID)
        let provider = provider(for: repo)
        try await Self.offMainThrowing { try provider.perform(action, on: pull, in: repo) }
        loadPulls(force: true)
    }

    /// Checks the pull request out in its own worktree and opens a shell lane
    /// there, for any author; no agent starts. It first reads who opened it
    /// and what it changes, and anything worth knowing waits for confirmation.
    public func checkOutInLane(_ pull: DevPullRequest) {
        let repo: DevRepo
        do {
            repo = try resolve(pull.repoID)
        } catch {
            actionError = error.localizedDescription
            return
        }
        guard FileManager.default.fileExists(atPath: repo.localPath) else {
            actionError = "\(repo.name) is not cloned on this Mac."
            return
        }
        let provider = provider(for: repo)
        checkingOut.insert(pull.id)
        Task {
            do {
                let risk = try await Self.offMainThrowing { try provider.risk(of: pull, in: repo) }
                checkingOut.remove(pull.id)
                let request = LaneSafety.pullRequestRequest(risk, title: pull.title)
                if risk.needsReview {
                    pendingCheckout = PendingCheckout(pull: pull, risk: risk, request: request)
                } else {
                    checkOut(pull, request: request, repo: repo)
                }
            } catch {
                checkingOut.remove(pull.id)
                actionError = "Could not check who opened #\(pull.number) or what it changes, so it was not checked out: \(error.localizedDescription)"
            }
        }
    }

    /// The person has seen the findings: check it out and open its shell lane.
    func confirmPendingCheckout() {
        guard let pending = pendingCheckout else { return }
        pendingCheckout = nil
        do {
            checkOut(pending.pull, request: pending.request, repo: try resolve(pending.pull.repoID))
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func checkOut(_ pull: DevPullRequest, request: SafeLaneRequest, repo: DevRepo) {
        let provider = provider(for: repo)
        checkingOut.insert(pull.id)
        Task {
            defer { checkingOut.remove(pull.id) }
            do {
                let worktree = try await Self.offMainThrowing { try provider.checkOut(request, in: repo) }
                onOpenCheckout?(repo, request, worktree)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    public func isCheckingOut(_ pull: DevPullRequest) -> Bool { checkingOut.contains(pull.id) }
}

// MARK: - Lightbox

extension DevelopmentModel {
    /// Shows `item` in the lightbox, or adds it to the trail when the
    /// lightbox is already up.
    public func openLightbox(_ item: DevLightboxItem) {
        if lightbox == nil { lightbox = LightboxHistory(item) } else { lightbox?.push(item) }
    }

    public func closeLightbox() {
        if lightbox != nil { lightbox = nil }
    }

    func lightboxBack() { lightbox?.back() }
    func lightboxForward() { lightbox?.forward() }
    func showLightboxCrumb(at position: Int) { lightbox?.go(to: position) }

    /// Closes the lightbox and selects the item in its own list, clearing the
    /// filters that would hide it.
    func showInList(_ item: DevLightboxItem) {
        closeLightbox()
        switch item {
        case .pull(let pull):
            segment = .pullRequests
            reveal(repoID: pull.repoID)
            pullsOnlyMine = false
            pullsOnlyOthers = false
            if !pulls.value.contains(where: { $0.id == pull.id }) { linked = .pull(pull) }
            selectedPull = pull.id
        case .run(let run):
            segment = .pipelines
            reveal(repoID: run.repoID)
            runFilter = nil
            if !runs.value.contains(where: { $0.id == run.id }) { linked = .run(run) }
            selectedRun = run.id
        case .commit(let commit):
            segment = .commits
            reveal(repoID: commit.repoID)
            if !commits.value.contains(where: { $0.id == commit.id }) { linked = .commit(commit) }
            selectedCommit = commit.id
        case .address(let address, let host):
            openLink(address, host: host)
        }
    }

    private func reveal(repoID: String) {
        if let hostFilter, host(ofRepo: repoID) != hostFilter { self.hostFilter = nil }
        if let repoFilter, repoFilter != repoID { self.repoFilter = nil }
        search = ""
    }

    /// Reads the one item an address names, for the lightbox.
    func readLightboxItem(_ address: DevItemAddress, host: RepoProviderKind) async -> Result<DevLinkedItem, Error> {
        let repo = repo(for: address, host: host)
        let provider = provider(for: repo)
        let hosted = hostedRepos
        return await Self.readItem(within: linkTimeout) { try provider.item(at: address, in: repo) }
            .map { Self.placed($0, address: address, in: hosted) }
    }

    /// A crumb's name.
    func lightboxTitle(_ item: DevLightboxItem) -> String {
        switch item {
        case .pull(let pull): return "#\(pull.number) \(pull.title)"
        case .run(let run): return "\(run.pipeline) \(run.title)"
        case .commit(let commit): return "\(commit.repo) \(commit.shortSHA)"
        case .address(let address, _): return "\(address.repoName) \(address.title)"
        }
    }

    /// A link clicked in a description or comment: an item the app can name
    /// opens in the lightbox. False leaves the link to the browser.
    func openInLightbox(_ url: URL) -> Bool {
        guard let parse = slots.itemAddress, let (address, host) = parse(url), hosts.contains(host) else { return false }
        openLightbox(.address(address, host: host))
        return true
    }
}

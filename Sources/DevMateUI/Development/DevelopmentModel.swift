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
    /// Sits in a column beside the pull request viewer when there is room,
    /// for whatever the app wants next to a pull request. DevMate shows
    /// nothing there and knows nothing of its content.
    public var pullDetailSidebar: (DevPullRequest) -> AnyView
    /// Offered a web address DevMate does not own, such as a link in a
    /// description. True means the app handled it; false sends it to the
    /// browser.
    public var routeLink: (@MainActor (URL) -> Bool)?

    public init(toolbar: @escaping () -> AnyView = { AnyView(EmptyView()) },
                pullDetail: @escaping (DevPullRequest) -> AnyView = { _ in AnyView(EmptyView()) },
                sendRunToAgent: (@MainActor (DevPipelineRun, String) -> Void)? = nil,
                itemAddress: (@MainActor (URL) -> (DevItemAddress, RepoProviderKind)?)? = nil,
                sendToAgent: DevAgentSend? = nil,
                pullDetailSidebar: @escaping (DevPullRequest) -> AnyView = { _ in AnyView(EmptyView()) },
                routeLink: (@MainActor (URL) -> Bool)? = nil) {
        self.pullDetailSidebar = pullDetailSidebar
        self.routeLink = routeLink
        self.sendToAgent = sendToAgent
        self.sendRunToAgent = sendRunToAgent
        self.itemAddress = itemAddress
        self.toolbar = toolbar
        self.pullDetail = pullDetail
    }
}

/// The Development tab: Pipelines, Pulls, Commits, Repos and Skills. An app
/// keeps one for its lifetime, so switching tabs keeps what was read.
@MainActor
public final class DevelopmentModel: ObservableObject {
    public enum Segment: String, CaseIterable, Hashable, Sendable {
        case pipelines = "Pipelines"
        case pullRequests = "Pulls"
        case commits = "Commits"
        case repos = "Repos"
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
    let cache: DiskCache?
    let defaults: UserDefaults
    let home: URL
    /// The longest a list read takes in all. A repository not read by then is
    /// reported as a failure, and what was read shows.
    let loadDeadline: TimeInterval
    let linkTimeout: TimeInterval

    /// Opens a plain shell lane in a pull request's checkout.
    public var onOpenCheckout: ((DevRepo, SafeLaneRequest, URL) -> Void)?
    /// Called just before the lightbox shows an item, so an app can close its
    /// own overlays or note where the person was.
    public var onWillPresentLightbox: (@MainActor (DevLightboxItem) -> Void)?
    /// Called with the text just copied, so an app can show a preview of it.
    public var onCopied: (@MainActor (String) -> Void)? {
        didSet { DevWeb.copied = onCopied }
    }
    /// The host's notification inbox, when the app has one.
    public let notifications: (any NotificationsProvider)?
    /// Folders the Skills list reads besides the repositories and the
    /// person's own, such as shared agent setup. Takes effect at the next read.
    public var extraSkillFolders: [SkillCatalog.ExtraFolder] = []

    /// Replaces the extra skill folders and reads Skills again when it has
    /// been read, so a change made in Settings shows at once.
    public func setExtraSkillFolders(_ folders: [SkillCatalog.ExtraFolder]) {
        guard folders != extraSkillFolders else { return }
        extraSkillFolders = folders
        if skills.loadedAt != nil || segment == .skills { loadSkills(force: true) }
    }
    /// Reads Commits only back to this long ago, when set.
    public var commitWindow: TimeInterval?
    /// Keeps Pipelines reads bounded: a quick cadence while runs are going
    /// and the list shows, a slow one otherwise, backing off after failures,
    /// and old finished runs dropped. Off by default, which reads every list
    /// the same way each time.
    public var usesPipelineRefreshPolicy = false
    var pipelineRefresh = PipelineRefreshPolicy()
    /// What the last Pipelines discovery failed with. A read that skips
    /// discovery keeps showing these until a discovery succeeds.
    var runDiscoveryErrors: [String] = []
    /// Repositories rows named that the registry does not list, by id.
    var standIns: [String: DevRepo] = [:]
    /// Pull requests dropped right after an action, until the host agrees.
    var removedPulls: [DevPullRequest.ID: Date] = [:]
    /// The approvals holding each active run, by run id.
    @Published var pendingApprovals: [DevPipelineRun.ID: [RunApproval]] = [:]
    /// The run whose approval sheet is open.
    @Published public var reviewingApprovalRun: DevPipelineRun.ID?
    var backgroundTasks: [Task<Void, Never>] = []

    // The notification inbox.
    @Published public internal(set) var inbox: [DevNotification] = []
    @Published public var inboxShowsRead = false
    @Published public internal(set) var inboxLoadedAt: Date?
    @Published public internal(set) var inboxIsLoading = false
    @Published public internal(set) var inboxError: String?
    @Published public internal(set) var inboxBusy: Set<String> = []
    var inboxTask: Task<Void, Never>?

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

    @Published var commits = DevLoaded<[DevCommit]>(value: [])
    @Published var runs = DevLoaded<[DevPipelineRun]>(value: [])
    @Published var pulls = DevLoaded<[DevPullRequest]>(value: [])
    @Published var skills = DevLoaded<[SkillCatalog.Skill]>(value: [])

    /// The item a link named, and how reading it is going. Separate from the lists.
    @Published public private(set) var link: DevLinkState?
    @Published var linked: DevLinkedItem?
    var linkToken = 0
    var linkHost: RepoProviderKind?

    @Published var selectedCommit: DevCommit.ID?
    @Published public var selectedRun: DevPipelineRun.ID?
    @Published public var selectedPull: DevPullRequest.ID?
    @Published var selectedSkill: SkillCatalog.Skill.ID?
    @Published public var actionError: String?
    @Published var pendingCheckout: PendingCheckout?
    /// A run waiting for the person to confirm cancelling it.
    @Published var pendingCancel: DevPipelineRun?
    @Published var busyRuns: Set<DevPipelineRun.ID> = []
    @Published private(set) var checkingOut: Set<DevPullRequest.ID> = []

    /// Mine: Pulls shows only pull requests the signed-in person opened or
    /// reviews, and Commits only the commits they made. Turning it on turns
    /// Others off.
    @Published public var pullsOnlyMine: Bool {
        didSet {
            defaults.set(pullsOnlyMine, forKey: Self.mineKey)
            if pullsOnlyMine, pullsOnlyOthers { pullsOnlyOthers = false }
        }
    }
    /// Others: Pulls and Commits show only what someone else opened or made,
    /// the opposite of Mine. Turning it on turns Mine off.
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
    /// Repository groups the person collapsed, by registry id.
    @Published public var collapsedPullGroups: Set<String> {
        didSet { defaults.set(collapsedPullGroups.sorted(), forKey: Self.collapsedKey) }
    }
    /// Who is signed in to each host, once read. A host missing here has not
    /// answered yet or cannot say; Mine and Others then leave its rows out.
    @Published public internal(set) var viewers: [RepoProviderKind: DevViewer] = [:]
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
                            loadDeadline: TimeInterval = 90, linkTimeout: TimeInterval = 25,
                            notifications: (any NotificationsProvider)? = nil) {
        self.init(providers: [provider], source: source, protectedBranches: protectedBranches, cache: cache,
                  repoSlots: repoSlots, slots: slots, repoOrder: repoOrder, defaults: defaults, home: home,
                  loadDeadline: loadDeadline, linkTimeout: linkTimeout, notifications: notifications)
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
                loadDeadline: TimeInterval = 90, linkTimeout: TimeInterval = 25,
                notifications: (any NotificationsProvider)? = nil) {
        precondition(!providers.isEmpty, "A development model needs at least one provider.")
        var unique: [any DevelopmentProvider] = []
        for candidate in providers where !unique.contains(where: { $0.kind == candidate.kind }) { unique.append(candidate) }
        let providers = unique
        self.notifications = notifications
        self.loadDeadline = loadDeadline
        self.linkTimeout = linkTimeout
        self.providers = providers
        self.cache = cache
        self.slots = slots
        self.defaults = defaults
        self.home = home
        var repoSlots = repoSlots
        if repoSlots.sendToAgent == nil { repoSlots.sendToAgent = slots.sendToAgent }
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
        segment = Segment(rawValue: defaults.string(forKey: Self.segmentKey) ?? "") ?? .pipelines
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
        // The view last used wins; without one, or when no host has it, the first view opens.
        if !segments.contains(segment) { segment = segments.first ?? .repos }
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
    var repoHosts: [String: RepoProviderKind] {
        var found: [String: RepoProviderKind] = [:]
        for repo in repos.allRepos where found[repo.id] == nil { found[repo.id] = repo.provider }
        for (id, repo) in standIns where found[id] == nil { found[id] = repo.provider }
        return found
    }

    /// Whether a row of the repository with this id passes the host filter.
    func matchesHost(_ repoID: String, in hosts: [String: RepoProviderKind]) -> Bool {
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
        if let standIn = standIns[id], !hostedRepos.contains(where: { $0.id == id }) { return standIn }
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
    func gather<T: Sendable>(progress: @escaping @MainActor @Sendable ([T], [String]) -> Void,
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

    /// Rows the providers find beyond the registry's repositories, and what
    /// failed. A row that names a stand-in repository is remembered so it can
    /// still be read and acted on.
    func discover<T: Sendable>(repository: (T) -> (id: String, name: String),
                               _ read: @escaping @Sendable (any DevelopmentProvider) async throws -> [T]?) async
        -> (rows: [T], errors: [String], succeeded: Int) {
        var rows: [T] = []
        var errors: [String] = []
        var succeeded = 0
        for provider in providers {
            do {
                if let found = try await read(provider) {
                    rows += found
                    succeeded += 1
                    registerStandIns(found.map(repository), host: provider.kind)
                }
            } catch {
                errors.append("\(provider.kind.chipTitle): \(error.localizedDescription)")
            }
        }
        return (rows, errors, succeeded)
    }

    /// Remembers the repositories rows name that the registry does not list.
    func registerStandIns(_ repos: [(id: String, name: String)], host: RepoProviderKind) {
        let listed = Set(hostedRepos.map(\.id))
        for (id, name) in repos where !listed.contains(id) && standIns[id] == nil && id.hasPrefix(Self.standInPrefix) {
            let remote = String(id.dropFirst(Self.standInPrefix.count))
            standIns[id] = DevRepo(id: id, name: name, path: "", remote: remote, provider: host)
        }
    }

    /// What a stand-in repository's id starts with, followed by its remote.
    public static let standInPrefix = "link:"

    @discardableResult
    func loadCommits(force: Bool = false) -> Task<Void, Never>? {
        loadViewer()
        guard !commits.isLoading, force || commits.isStale else { return nil }
        commits.isLoading = true
        // Rows read so far show only while the list has none; a refresh keeps
        // the last rows, and the selection with them, until it finishes.
        let showsProgress = commits.value.isEmpty
        let since = commitWindow.map { Date().addingTimeInterval(-$0) }
        return Task {
            let newest: @Sendable ([DevCommit]) -> [DevCommit] = { $0.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) } }
            let found = await gather(progress: { [weak self] rows, errors in
                guard let self, showsProgress, self.commits.isLoading else { return }
                self.commits = self.commits.partial(rows: newest(rows), errors: errors)
            }) { provider, repo in
                if let since { return try provider.commits(in: repo, since: since) }
                return try provider.commits(in: repo)
            }
            let extra = await discover(repository: { ($0.repoID, $0.repo) }) { try await $0.discoverCommits(since: since) }
            let known = Set(found.rows.map(\.id))
            let sorted = newest(found.rows + extra.rows.filter { !known.contains($0.id) })
            commits = commits.finished(with: sorted, errors: (found.errors + extra.errors).sorted(),
                                       succeeded: found.succeeded + extra.succeeded)
            if !commits.failedEntirely { cache?.save(sorted, key: "development.commits") }
        }
    }

    @discardableResult
    func loadRuns(force: Bool = false) -> Task<Void, Never>? {
        guard !runs.isLoading, force || runs.isStale else { return nil }
        runs.isLoading = true
        // Rows read so far show only while the list has none; a refresh keeps
        // the last rows, and the selection with them, until it finishes.
        let showsProgress = runs.value.isEmpty
        let discovering = !usesPipelineRefreshPolicy || pipelineRefresh.needsDiscovery(now: Date())
        return Task {
            let newest: @Sendable ([DevPipelineRun]) -> [DevPipelineRun] = { $0.sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) } }
            let found = await gather(progress: { [weak self] rows, errors in
                guard let self, showsProgress, self.runs.isLoading, !self.usesPipelineRefreshPolicy else { return }
                self.runs = self.runs.partial(rows: newest(rows), errors: errors)
            }) { provider, repo in try provider.runs(in: repo) }
            var extra: (rows: [DevPipelineRun], errors: [String], succeeded: Int)
            if discovering {
                extra = await discover(repository: { ($0.repoID, $0.repo) }) { try await $0.discoverRuns() }
                runDiscoveryErrors = extra.errors
            } else {
                // Between discoveries, the hosts read their discovered runs
                // again where they can; the last discovery's errors stay.
                extra = await discover(repository: { ($0.repoID, $0.repo) }) { try await $0.refreshDiscoveredRuns() }
                extra.errors = (runDiscoveryErrors + extra.errors).sorted()
            }
            let known = Set(found.rows.map(\.id))
            var sorted = newest(found.rows + extra.rows.filter { !known.contains($0.id) })
            let errors = (found.errors + extra.errors).sorted()
            let succeeded = found.succeeded + extra.succeeded
            if usesPipelineRefreshPolicy {
                sorted = PipelineRefreshPolicy.merge(runs.value, updates: sorted, now: Date())
            }
            runs = runs.finished(with: sorted, errors: errors, succeeded: succeeded)
            if usesPipelineRefreshPolicy {
                pipelineRefresh.finish(now: Date(), succeeded: !runs.failedEntirely && found.errors.isEmpty,
                                       discovery: discovering && extra.errors.isEmpty)
            }
            if !runs.failedEntirely { cache?.save(sorted, key: "development.runs") }
            await refreshApprovals()
        }
    }

    /// Reads the runs again when the policy says it is time. For an app's own
    /// timer: it does nothing until `usesPipelineRefreshPolicy` is on, and a
    /// call before the cadence has passed does nothing either.
    public func refreshRunsIfDue(visible: Bool) {
        guard usesPipelineRefreshPolicy,
              pipelineRefresh.isDue(now: Date(), visible: visible, activeRuns: runs.value.contains { !$0.isFinished })
        else { return }
        loadRuns(force: true)
    }

    // MARK: Approvals

    /// Whether the run is held on an approval.
    public func isAwaitingApproval(_ run: DevPipelineRun) -> Bool {
        guard !run.isFinished else { return false }
        return run.awaitingApproval || !(pendingApprovals[run.id] ?? []).isEmpty
    }

    /// The approvals holding a run, as last read.
    public func approvals(for run: DevPipelineRun) -> [RunApproval] {
        run.isFinished ? [] : (pendingApprovals[run.id] ?? [])
    }

    /// How many runs are held on an approval, on the chosen host and repository.
    public var approvalRunCount: Int { scopedRuns.filter(isAwaitingApproval).count }

    /// Runs still going: the listed ones, and an opened link's run the list
    /// does not hold, so its approval counts as soon as it shows.
    var activeRuns: [DevPipelineRun] {
        var active = runs.value.filter { !$0.isFinished }
        if let run = linkedRun, !run.isFinished, !active.contains(where: { $0.id == run.id }) { active.append(run) }
        return active
    }

    /// Asks each host which of the active runs wait on an approval. A host
    /// that fails keeps what it said last time, so one blip does not clear a badge.
    func refreshApprovals() async {
        let active = activeRuns
        var next = pendingApprovals.filter { id, _ in active.contains { $0.id == id } }
        let byRepo = Dictionary(grouping: active, by: \.repoID)
        for (repoID, group) in byRepo {
            guard let repo = try? resolve(repoID) else { continue }
            let provider = provider(for: repo)
            do {
                let found = try await provider.pendingApprovals(for: group, in: repo)
                for run in group { next[run.id] = found[run.runID] }
                for run in group where (found[run.runID] ?? []).isEmpty { next[run.id] = nil }
            } catch {
                continue
            }
        }
        if next != pendingApprovals { pendingApprovals = next }
        clearApprovalFilterIfEmpty()
    }

    /// Approving the last waiting run would otherwise leave the list empty
    /// behind a pill with nothing to show.
    func clearApprovalFilterIfEmpty() {
        if runFilter == .approval, approvalRunCount == 0 { runFilter = nil }
    }

    /// Answers one approval as the signed-in person, drops it from the list
    /// at once and reads the run again.
    public func respond(to approval: RunApproval, for run: DevPipelineRun, approve: Bool, comment: String) async throws {
        guard let detail = runDetailProvider(for: run) else {
            throw RunDetailError("This host does not take approvals from here.")
        }
        try await detail.respond(to: approval, approve: approve, comment: comment)
        pendingApprovals[run.id]?.removeAll { $0.id == approval.id }
        if pendingApprovals[run.id]?.isEmpty == true { pendingApprovals[run.id] = nil }
        clearApprovalFilterIfEmpty()
        loadRuns(force: true)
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
        pull.isMine(viewer: viewers[host(ofRepo: pull.repoID)])
    }

    /// Whether the signed-in person made this commit.
    public func isMine(_ commit: DevCommit) -> Bool {
        commit.isAuthored(by: viewers[host(ofRepo: commit.repoID)])
    }

    /// Whether someone other than the signed-in person made it. False while
    /// the host has not said who is signed in.
    public func isOthers(_ commit: DevCommit) -> Bool {
        guard let viewer = viewers[host(ofRepo: commit.repoID)], !viewer.names.isEmpty else { return false }
        return !commit.isAuthored(by: viewer)
    }

    /// Whether someone other than the signed-in person opened it. False while
    /// the host has not said who is signed in.
    public func isOthers(_ pull: DevPullRequest) -> Bool {
        pull.isOthers(viewer: viewers[host(ofRepo: pull.repoID)])
    }

    @discardableResult
    func loadPulls(force: Bool = false) -> Task<Void, Never>? {
        loadViewer()
        guard !pulls.isLoading, force || pulls.isStale else { return nil }
        pulls.isLoading = true
        // Rows read so far show only while the list has none; a refresh keeps
        // the last rows, and the selection with them, until it finishes.
        let showsProgress = pulls.value.isEmpty
        return Task {
            let newest: @Sendable ([DevPullRequest]) -> [DevPullRequest] = { Self.sortedPulls($0, oldestFirst: false) }
            let found = await gather(progress: { [weak self] rows, errors in
                guard let self, showsProgress, self.pulls.isLoading else { return }
                self.pulls = self.pulls.partial(rows: self.withoutRemoved(newest(rows)), errors: errors)
            }) { provider, repo in try provider.pullRequests(in: repo) }
            let extra = await discover(repository: { ($0.repoID, $0.repo) }) { try await $0.discoverPulls() }
            let known = Set(found.rows.map(\.id))
            let sorted = withoutRemoved(newest(found.rows + extra.rows.filter { !known.contains($0.id) }))
            pulls = pulls.finished(with: sorted, errors: (found.errors + extra.errors).sorted(),
                                   succeeded: found.succeeded + extra.succeeded)
            if !pulls.failedEntirely { cache?.save(sorted, key: "development.pulls") }
        }
    }

    /// Drops pull requests that were just merged, closed or abandoned here,
    /// until the host stops listing them or a minute has passed.
    func withoutRemoved(_ rows: [DevPullRequest]) -> [DevPullRequest] {
        let now = Date()
        removedPulls = removedPulls.filter { now.timeIntervalSince($0.value) < Self.removalGrace }
        guard !removedPulls.isEmpty else { return rows }
        return rows.filter { removedPulls[$0.id] == nil }
    }

    static let removalGrace: TimeInterval = 60

    /// Takes a pull request out of the list at once, after it was merged,
    /// closed or abandoned here, and reads the list again a moment later.
    /// The host can lag, so the row stays out for a minute.
    public func noteActionCompleted(_ pull: DevPullRequest) {
        removedPulls[pull.id] = Date()
        pulls.value.removeAll { $0.id == pull.id }
        if selectedPull == pull.id { selectedPull = nil }
        Task {
            try? await Task.sleep(for: .seconds(2))
            loadPulls(force: true)
        }
    }

    func loadSkills(force: Bool = false) {
        guard !skills.isLoading, force || skills.isStale else { return }
        skills.isLoading = true
        let folders = repos.allRepos.map { (name: $0.name, path: $0.localPath) }
        let home = self.home
        let extra = extraSkillFolders
        Task {
            let found = await Self.offMain {
                SkillCatalog.scan(repos: folders.map { (name: $0.name, folder: URL(fileURLWithPath: $0.path, isDirectory: true)) },
                                  home: home, extraFolders: extra)
            }
            skills = DevLoaded(value: found, loadedAt: Date())
        }
    }

    // MARK: Filtering

    func matchesRepo(_ repoID: String) -> Bool { repoFilter.map { $0 == repoID } ?? true }
    var needle: String { search.trimmingCharacters(in: .whitespaces).lowercased() }

    /// The link's item goes first when the list does not hold it, unless the
    /// person has narrowed the list.
    var showsLinkedItem: Bool { repoFilter == nil && needle.isEmpty }

    // MARK: Graph filters

    /// The bucket each list is narrowed to by a click in its graphs, by segment.
    @Published public internal(set) var chartFilters: [Segment: DevChartFilter] = [:]

    /// The open segment's graph filter.
    public var chartFilter: DevChartFilter? { chartFilters[segment] }

    /// A click on a bar or wedge: narrows the segment's list to it, or shows
    /// everything again when it is the bucket already chosen.
    public func toggleChartFilter(_ filter: DevChartFilter, in segment: Segment) {
        chartFilters[segment] = chartFilters[segment] == filter ? nil : filter
    }

    public func clearChartFilter(in segment: Segment) {
        if chartFilters[segment] != nil { chartFilters[segment] = nil }
    }

    /// Commits the list shows: the graphs' rows, narrowed to any bucket clicked.
    var visibleCommits: [DevCommit] {
        guard let filter = chartFilters[.commits] else { return chartCommits }
        return chartCommits.filter { filter.matches($0) }
    }

    /// Commits the graphs chart: every filter but the graph's own.
    var chartCommits: [DevCommit] {
        let hosts = repoHosts
        var rows = commits.value.filter { commit in
            matchesHost(commit.repoID, in: hosts) && matchesRepo(commit.repoID) && (needle.isEmpty
                || commit.message.lowercased().contains(needle)
                || (commit.author ?? "").lowercased().contains(needle)
                || commit.sha.hasPrefix(needle))
        }
        if pullsOnlyMine { rows = rows.filter { isMine($0) } }
        if pullsOnlyOthers { rows = rows.filter { isOthers($0) } }
        if showsLinkedItem, let commit = linkedCommit, !rows.contains(where: { $0.id == commit.id }) { rows.insert(commit, at: 0) }
        return rows
    }

    var visibleRuns: [DevPipelineRun] {
        guard let filter = chartFilters[.pipelines] else { return chartRuns }
        return chartRuns.filter { filter.matches($0) }
    }

    var chartRuns: [DevPipelineRun] {
        let latest = latestRunIDs(in: scopedRuns)
        var rows = scopedRuns.filter { run in
            (runFilter.map { matches(run, filter: $0, latest: latest) } ?? true) && Self.matches(run, needle: needle)
        }
        if showsLinkedItem, runFilter == nil, let run = linkedRun, !rows.contains(where: { $0.id == run.id }) { rows.insert(run, at: 0) }
        return rows
    }

    /// Runs on the chosen host and repository, before the state filter, so
    /// the state pills' counts stay put while one is picked.
    var scopedRuns: [DevPipelineRun] {
        let hosts = repoHosts
        let listed = runs.value
        let extra = activeRuns.filter { run in !listed.contains { $0.id == run.id } }
        return (listed + extra).filter { matchesHost($0.repoID, in: hosts) && matchesRepo($0.repoID) }
    }

    /// Whether a run's own words match what was typed.
    nonisolated static func matches(_ run: DevPipelineRun, needle: String) -> Bool {
        needle.isEmpty
            || run.title.lowercased().contains(needle)
            || run.pipeline.lowercased().contains(needle)
            || run.repo.lowercased().contains(needle)
            || (run.branch ?? "").lowercased().contains(needle)
            || (run.triggeredBy ?? "").lowercased().contains(needle)
            || (run.runNumber ?? "").lowercased().contains(needle)
    }

    /// The most recent run of every pipeline, by start.
    nonisolated static func latestRunIDs(in runs: [DevPipelineRun]) -> Set<DevPipelineRun.ID> {
        var latest: [String: DevPipelineRun] = [:]
        for run in runs {
            let date = run.startedAt ?? .distantPast
            if let current = latest[run.pipelineKey], (current.startedAt ?? .distantPast) >= date { continue }
            latest[run.pipelineKey] = run
        }
        return Set(latest.values.map(\.id))
    }

    func latestRunIDs(in runs: [DevPipelineRun]) -> Set<DevPipelineRun.ID> { Self.latestRunIDs(in: runs) }

    /// Running matches any active run. Failed matches only a pipeline whose
    /// latest run failed or partly failed: an old red run under a green one
    /// is history, not something to act on. Succeeded matches every green
    /// run, and Approval only runs held on one.
    func matches(_ run: DevPipelineRun, filter: DevRunFilter, latest: Set<DevPipelineRun.ID>) -> Bool {
        switch filter {
        case .approval: return isAwaitingApproval(run)
        case .running: return !run.isFinished && (run.state == .running || run.state == .queued)
        case .failed: return run.isFailing && latest.contains(run.id)
        case .succeeded: return run.state == .succeeded && !run.isPartial
        }
    }

    /// How many runs a state pill would show.
    func runCount(_ filter: DevRunFilter) -> Int {
        let runs = scopedRuns
        let latest = latestRunIDs(in: runs)
        return runs.filter { matches($0, filter: filter, latest: latest) }.count
    }

    /// A state pill: shows runs in that state, or all again.
    func toggleRunFilter(_ filter: DevRunFilter) { runFilter = runFilter == filter ? nil : filter }

    /// Rows on one host, before any other filter, for its chip's count.
    func pullCount(host: RepoProviderKind) -> Int { count(pulls.value.map(\.repoID), on: host) }
    func runCount(host: RepoProviderKind) -> Int {
        let listed = runs.value
        let extra = activeRuns.filter { run in !listed.contains { $0.id == run.id } }
        return count((listed + extra).map(\.repoID), on: host)
    }
    func commitCount(host: RepoProviderKind) -> Int { count(commits.value.map(\.repoID), on: host) }

    func count(_ repoIDs: [String], on host: RepoProviderKind) -> Int {
        let hosts = repoHosts
        return repoIDs.filter { (hosts[$0] ?? provider.kind) == host }.count
    }

    /// The repository menu's entries for one list: the repositories on the
    /// chosen host that have rows, with how many each has.
    func repoEntries(_ repoIDs: [String]) -> [DevRepoFilterEntry] {
        let hosts = repoHosts
        var counts: [String: Int] = [:]
        for id in repoIDs where matchesHost(id, in: hosts) { counts[id, default: 0] += 1 }
        return (hostedRepos + standIns.values.sorted { $0.id < $1.id }).compactMap { repo in
            guard let count = counts[repo.id] else { return nil }
            return DevRepoFilterEntry(repo: repo, count: count)
        }
    }

    var visiblePulls: [DevPullRequest] {
        guard let filter = chartFilters[.pullRequests] else { return chartPulls }
        let now = Date()
        return chartPulls.filter { filter.matches($0, now: now) }
    }

    var chartPulls: [DevPullRequest] {
        let hosts = repoHosts
        var rows = pulls.value.filter { pull in
            matchesHost(pull.repoID, in: hosts) && matchesRepo(pull.repoID) && Self.matches(pull, needle: needle)
        }
        if pullsOnlyMine { rows = rows.filter(isMine) }
        if pullsOnlyOthers { rows = rows.filter(isOthers) }
        rows = Self.sortedPulls(rows, oldestFirst: pullsOldestFirst)
        if showsLinkedItem, let pull = linkedPull, !rows.contains(where: { $0.id == pull.id }) { rows.insert(pull, at: 0) }
        return rows
    }

    /// Whether what was typed names a pull request: part of its title,
    /// author or branch, or its number, bare or with `#` or the host's own
    /// prefix, such as `!`.
    nonisolated static func matches(_ pull: DevPullRequest, needle: String) -> Bool {
        guard !needle.isEmpty else { return true }
        // A number, typed bare or after `#` or `!`, which a host's own prefix may be.
        let bare = needle.drop { $0 == "#" || $0 == "!" }
        if !bare.isEmpty, String(pull.number) == String(bare) { return true }
        return pull.title.lowercased().contains(needle)
            || (pull.author ?? "").lowercased().contains(needle)
            || (pull.headBranch ?? "").lowercased().contains(needle)
    }

    /// Most recently active first, or least recently with `oldestFirst`.
    /// Ties keep the host's order by number, newest first.
    nonisolated static func sortedPulls(_ rows: [DevPullRequest], oldestFirst: Bool) -> [DevPullRequest] {
        rows.sorted { lhs, rhs in
            let left = lhs.lastActivity
            let right = rhs.lastActivity
            if left == right { return lhs.number > rhs.number }
            return oldestFirst ? left < right : left > right
        }
    }

    /// Visible pull requests under their repository, the one with the most
    /// recent activity first (the least recent first when the list is sorted
    /// oldest first).
    var visiblePullGroups: [(repoID: String, repo: String, pulls: [DevPullRequest])] {
        Self.groupedPulls(visiblePulls, oldestFirst: pullsOldestFirst)
    }

    /// Rows grouped by registry id, each group in the rows' order. Groups run
    /// from the most recent activity to the least, or the reverse with
    /// `oldestFirst`; ties go by name.
    nonisolated static func groupedPulls(_ rows: [DevPullRequest], oldestFirst: Bool = false)
        -> [(repoID: String, repo: String, pulls: [DevPullRequest])] {
        var order: [String] = []
        var groups: [String: [DevPullRequest]] = [:]
        for pull in rows {
            if groups[pull.repoID] == nil { order.append(pull.repoID) }
            groups[pull.repoID, default: []].append(pull)
        }
        func newest(_ rows: [DevPullRequest]) -> Date { rows.map(\.lastActivity).max() ?? .distantPast }
        func oldest(_ rows: [DevPullRequest]) -> Date { rows.map(\.lastActivity).min() ?? .distantPast }
        return order.map { id in (id, groups[id]?.first?.repo ?? id, groups[id] ?? []) }
            .sorted { lhs, rhs in
                let left = oldestFirst ? oldest(lhs.2) : newest(lhs.2)
                let right = oldestFirst ? oldest(rhs.2) : newest(rhs.2)
                if left == right { return lhs.1.localizedStandardCompare(rhs.1) == .orderedAscending }
                return oldestFirst ? left < right : left > right
            }
    }

    /// Open pull requests read, before any filter. For an app's own host
    /// switch, so its counts stay put while the person filters.
    public var openPullCount: Int { pulls.value.count }

    /// How many of the open pull requests the signed-in person is part of,
    /// on the chosen host.
    public var minePullCount: Int { hostScopedPulls.filter(isMine).count }

    /// How many of the open pull requests someone else opened, on the chosen host.
    public var othersPullCount: Int { hostScopedPulls.filter(isOthers).count }

    /// How many of the commits read the signed-in person made, on the chosen host.
    public var mineCommitCount: Int { hostScopedCommits.filter { isMine($0) }.count }

    /// How many of the commits read someone else made, on the chosen host.
    public var othersCommitCount: Int { hostScopedCommits.filter { isOthers($0) }.count }

    var hostScopedCommits: [DevCommit] {
        let hosts = repoHosts
        return commits.value.filter { matchesHost($0.repoID, in: hosts) }
    }

    var hostScopedPulls: [DevPullRequest] {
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
        collapsedPullGroups = collapsed ? Set(visiblePulls.map(\.repoID)) : []
    }

    var visibleSkills: [SkillCatalog.Skill] {
        guard let filter = chartFilters[.skills] else { return chartSkills }
        return chartSkills.filter { filter.matches($0) }
    }

    var chartSkills: [SkillCatalog.Skill] {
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

    var linkedPull: DevPullRequest? { if case .pull(let item)? = linked { item } else { nil } }
    var linkedCommit: DevCommit? { if case .commit(let item)? = linked { item } else { nil } }
    var linkedRun: DevPipelineRun? { if case .run(let item)? = linked { item } else { nil } }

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
        case .run, .pipeline: .pipelines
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

    func show(_ item: DevLinkedItem, for address: DevItemAddress) {
        linked = item
        link = DevLinkState(address: address, phase: .shown)
        switch item {
        case .pull(let pull): selectedPull = pull.id
        case .commit(let commit): selectedCommit = commit.id
        case .run(let run):
            registerStandIns([(run.repoID, run.repo)], host: linkHost ?? host(ofRepo: run.repoID))
            selectedRun = run.id
            Task { await refreshApprovals() }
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

    func perform(on run: DevPipelineRun,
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

    /// The files a commit changed, for a host that cannot give its diff, with
    /// any withheld path taken out and counted. Nil when the host cannot list
    /// them either.
    func changedFiles(of commit: DevCommit) async -> (files: [DevCommitChange], withheldFiles: Int)? {
        guard let repo = try? resolve(commit.repoID) else { return nil }
        let provider = provider(for: repo)
        guard let all = try? await Self.offMainThrowing({ try provider.commitChanges(of: commit, in: repo) }) else { return nil }
        return Self.withholding(all, withheld: repos.slots.withheld)
    }

    /// The changes whose paths this app may show, and how many it took out.
    nonisolated static func withholding(_ changes: [DevCommitChange], withheld: WithheldPaths)
        -> (files: [DevCommitChange], withheldFiles: Int) {
        let shown = changes.filter { !withheld.withholds($0.path) }
        return (shown, changes.count - shown.count)
    }

    /// Each stage's whole log, jobs in order, for the stages that failed or
    /// for every stage. Empty when the host cannot show a run's stages.
    func stageLogs(of run: DevPipelineRun, failedOnly: Bool) async throws -> [RunStageLog] {
        guard let detail = runDetailProvider(for: run) else { return [] }
        let timeline = try await detail.timeline()
        let stages = failedOnly ? RunReport.failedStages(timeline) : timeline.stages
        var out: [RunStageLog] = []
        for stage in stages {
            var parts: [String] = []
            for job in stage.jobs { parts.append(try await detail.log(job: job, step: nil)) }
            out.append(RunStageLog(stage: stage, text: parts.joined(separator: "\n")))
        }
        return out
    }

    /// Copies the failed stages, or every stage, each under its header line.
    func copyStages(of run: DevPipelineRun, failedOnly: Bool) {
        Task {
            do {
                let stages = try await stageLogs(of: run, failedOnly: failedOnly)
                if stages.isEmpty {
                    actionError = failedOnly ? "No stage of this run failed." : "This host cannot show this run's stages."
                } else {
                    DevWeb.copy(RunReport.copy(run, stages: stages))
                }
            } catch { actionError = error.localizedDescription }
        }
    }

    /// Hands the failed stages to the app's agent, with the whole text in a
    /// private temporary file.
    func sendStagesToAgent(_ run: DevPipelineRun) {
        guard let send = slots.sendRunToAgent else { return }
        Task {
            do {
                let stages = try await stageLogs(of: run, failedOnly: true)
                guard !stages.isEmpty else { sendToAgent(run); return }
                let file = RunReport.writeFullLog(RunReport.copy(run, stages: stages), runID: run.runID)
                send(run, RunReport.prompt(run, stages: stages, fullLog: file))
            } catch { actionError = error.localizedDescription }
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
        switch action {
        case .merge, .close: noteActionCompleted(pull)
        default: loadPulls(force: true)
        }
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
        onWillPresentLightbox?(item)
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

    func reveal(repoID: String) {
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
        if let parse = slots.itemAddress, let (address, host) = parse(url), hosts.contains(host) {
            openLightbox(.address(address, host: host))
            return true
        }
        return slots.routeLink?(url) ?? false
    }
}

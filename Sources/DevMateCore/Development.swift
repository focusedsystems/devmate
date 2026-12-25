import Foundation

/// One commit on a repository's default branch.
public struct DevCommit: Codable, Hashable, Identifiable, Sendable {
    /// The registry id of the repository. Names can repeat across owners.
    public var repoID: String
    /// The repository's name, for display.
    public var repo: String
    public var sha: String
    public var message: String
    public var author: String?
    /// The author's account on the host, when the host gives one apart
    /// from the name shown.
    public var authorLogin: String?
    public var date: Date?
    public var url: String
    /// The branch the commit was read from, the repository's default.
    public var branch: String?

    public var id: String { repoID + "@" + sha }

    /// Whether `viewer` made it, by the name shown or the account. Names are
    /// compared without case.
    public func isAuthored(by viewer: DevViewer?) -> Bool {
        guard let viewer, !viewer.names.isEmpty else { return false }
        return [author, authorLogin].contains { $0.map { viewer.names.contains($0.lowercased()) } ?? false }
    }
    public var shortSHA: String { String(sha.prefix(7)) }
    public var subject: String { message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? message }

    public init(repoID: String, repo: String, sha: String, message: String, author: String?, date: Date?, url: String,
                branch: String? = nil, authorLogin: String? = nil) {
        self.branch = branch
        self.authorLogin = authorLogin
        self.repoID = repoID
        self.repo = repo
        self.sha = sha
        self.message = message
        self.author = author
        self.date = date
        self.url = url
    }
}

/// One pipeline or workflow run.
public struct DevPipelineRun: Codable, Hashable, Identifiable, Sendable {
    public enum State: String, Codable, CaseIterable, Sendable {
        case running = "Running"
        case queued = "Queued"
        case succeeded = "Succeeded"
        case failed = "Failed"
        case cancelled = "Cancelled"
        case needsAction = "Needs Action"
        case skipped = "Skipped"
    }

    /// The registry id of the repository. Names can repeat across owners.
    public var repoID: String
    /// The repository's name, for display.
    public var repo: String
    public var runID: Int
    public var title: String
    public var pipeline: String
    public var branch: String?
    public var event: String?
    public var state: State
    public var isFinished: Bool
    /// The provider's own words for the state, for a tooltip.
    public var detail: String
    public var startedAt: Date?
    public var updatedAt: Date?
    public var url: String
    /// Who or what started it, when the host says.
    public var triggeredBy: String?
    /// The host's number for the run, such as a build number. Nil when it
    /// has none beyond `runID`.
    public var runNumber: String?
    /// The commit the run built.
    public var commitSHA: String?
    /// The pipeline's own id on its host, to find its latest run.
    public var definitionID: Int?
    /// Held on an approval, when the host's own listing says so. Approvals a
    /// provider reads separately are in `DevelopmentProvider.pendingApprovals`.
    public var awaitingApproval = false
    /// Finished with some steps failed and the rest passed. Counts as failed
    /// when asking whether a pipeline is failing.
    public var isPartial = false

    public var id: String { "\(repoID)/\(runID)" }

    /// A key shared by every run of one pipeline in one repository.
    public var pipelineKey: String { "\(repoID)/" + (definitionID.map(String.init) ?? pipeline) }

    /// Failed, or partly failed.
    public var isFailing: Bool { state == .failed || isPartial }

    public init(repoID: String, repo: String, runID: Int, title: String, pipeline: String, branch: String?,
                event: String?, state: State, isFinished: Bool, detail: String, startedAt: Date?, updatedAt: Date?,
                url: String, triggeredBy: String? = nil, runNumber: String? = nil, commitSHA: String? = nil,
                definitionID: Int? = nil, awaitingApproval: Bool = false, isPartial: Bool = false) {
        self.triggeredBy = triggeredBy
        self.runNumber = runNumber
        self.commitSHA = commitSHA
        self.definitionID = definitionID
        self.awaitingApproval = awaitingApproval
        self.isPartial = isPartial
        self.repoID = repoID
        self.repo = repo
        self.runID = runID
        self.title = title
        self.pipeline = pipeline
        self.branch = branch
        self.event = event
        self.state = state
        self.isFinished = isFinished
        self.detail = detail
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.url = url
    }

    /// How long it ran, or has been running.
    public func duration(now: Date = Date()) -> TimeInterval? {
        guard let startedAt else { return nil }
        return max(0, (isFinished ? (updatedAt ?? now) : now).timeIntervalSince(startedAt))
    }

    enum CodingKeys: String, CodingKey {
        case repoID, repo, runID, title, pipeline, branch, event, state, isFinished, detail, startedAt, updatedAt, url
        case triggeredBy, runNumber, commitSHA, definitionID, awaitingApproval, isPartial
    }

    /// Reads what an older version cached, which lacks the newer fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repoID = try c.decode(String.self, forKey: .repoID)
        repo = try c.decode(String.self, forKey: .repo)
        runID = try c.decode(Int.self, forKey: .runID)
        title = try c.decode(String.self, forKey: .title)
        pipeline = try c.decode(String.self, forKey: .pipeline)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        event = try c.decodeIfPresent(String.self, forKey: .event)
        state = try c.decode(State.self, forKey: .state)
        isFinished = try c.decode(Bool.self, forKey: .isFinished)
        detail = try c.decode(String.self, forKey: .detail)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        url = try c.decode(String.self, forKey: .url)
        triggeredBy = try c.decodeIfPresent(String.self, forKey: .triggeredBy)
        runNumber = try c.decodeIfPresent(String.self, forKey: .runNumber)
        commitSHA = try c.decodeIfPresent(String.self, forKey: .commitSHA)
        definitionID = try c.decodeIfPresent(Int.self, forKey: .definitionID)
        awaitingApproval = try c.decodeIfPresent(Bool.self, forKey: .awaitingApproval) ?? false
        isPartial = try c.decodeIfPresent(Bool.self, forKey: .isPartial) ?? false
    }
}

public struct DevChecks: Codable, Hashable, Sendable {
    public enum Overall: String, Sendable { case none, passing, failing, pending }

    public var passed: Int
    public var failed: Int
    public var pending: Int
    public var skipped: Int

    public init(passed: Int = 0, failed: Int = 0, pending: Int = 0, skipped: Int = 0) {
        self.passed = passed
        self.failed = failed
        self.pending = pending
        self.skipped = skipped
    }

    public var overall: Overall {
        if passed + failed + pending + skipped == 0 { return .none }
        if failed > 0 { return .failing }
        return pending > 0 ? .pending : .passing
    }
}

public enum DevReviewState: String, Codable, Sendable {
    case approved = "Approved"
    case changesRequested = "Changes requested"
    case required = "Review required"
    case none = "No review"
}

/// Where a pull request stands.
public enum DevPullState: String, Codable, CaseIterable, Sendable {
    case open, draft, merged, closed

    public var title: String {
        switch self {
        case .open: "Open"
        case .draft: "Draft"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }

    /// Still open for review and merging. Merged and closed pull requests
    /// take no more verbs.
    public var isOpen: Bool { self == .open || self == .draft }
}

/// A reviewer's standing on a pull request.
public enum DevReviewVote: Int, Codable, Sendable {
    case rejected = -10
    case waitingForAuthor = -5
    case noVote = 0
    case approvedWithSuggestions = 5
    case approved = 10

    /// An Azure DevOps style vote number, tolerating one it does not know.
    public init(vote: Int?) {
        self = vote.flatMap(DevReviewVote.init(rawValue:)) ?? .noVote
    }

    /// A GitHub style review state, such as `APPROVED`.
    public init(reviewState: String?) {
        switch reviewState?.uppercased() {
        case "APPROVED": self = .approved
        case "CHANGES_REQUESTED": self = .rejected
        case "COMMENTED": self = .approvedWithSuggestions
        default: self = .noVote
        }
    }

    public var isApproval: Bool { self == .approved || self == .approvedWithSuggestions }
    public var isChangeRequest: Bool { self == .rejected || self == .waitingForAuthor }
}

/// One person or team asked to review a pull request.
public struct DevReviewer: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var vote: DevReviewVote
    public var isRequired: Bool

    public var id: String { name.lowercased() }

    public init(name: String, vote: DevReviewVote = .noVote, isRequired: Bool = false) {
        self.name = name
        self.vote = vote
        self.isRequired = isRequired
    }

    /// Up to two letters for a reviewer's badge.
    public var initials: String {
        let parts = name.split(whereSeparator: { " .-_".contains($0) }).prefix(2)
        let letters = parts.compactMap(\.first).map(String.init)
        return letters.isEmpty ? "?" : letters.joined().uppercased()
    }
}

/// How the signed-in person relates to a pull request.
public enum DevPullRelation: String, Codable, CaseIterable, Sendable {
    case createdByMe
    case reviewRequested
    case involved

    public var title: String {
        switch self {
        case .createdByMe: "Created by me"
        case .reviewRequested: "Review requested"
        case .involved: "Involving me"
        }
    }
}

/// A recent comment or review on a pull request, for an activity feed.
public struct DevRecentComment: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var author: String
    public var body: String
    public var date: Date?
    public var url: String?

    public init(id: String, author: String, body: String, date: Date?, url: String? = nil) {
        self.id = id
        self.author = author
        self.body = body
        self.date = date
        self.url = url
    }
}

public struct DevPullRequest: Codable, Hashable, Identifiable, Sendable {
    /// The registry id of the repository. Names can repeat across owners.
    public var repoID: String
    /// The repository's name, for display.
    public var repo: String
    public var number: Int
    public var title: String
    public var author: String?
    public var headBranch: String?
    public var baseBranch: String?
    public var isDraft: Bool
    public var checks: DevChecks
    public var review: DevReviewState
    public var updatedAt: Date?
    public var url: String
    /// Who is asked to review it or has, with their votes.
    public var reviewerDetails: [DevReviewer]
    public var createdAt: Date?
    /// Open, draft, merged or closed. Merged and closed take no verbs.
    public var state: DevPullState
    public var hasConflicts: Bool
    /// People's comment threads, not the host's own notes.
    public var commentCount: Int
    /// How the signed-in person relates to it, when the host says. Empty when
    /// the host does not say; Mine then falls back to the names in `author`
    /// and `reviewerDetails`.
    public var relations: Set<DevPullRelation>
    /// The latest comments and reviews, newest first.
    public var recentComments: [DevRecentComment]
    /// What the host prefixes its reference with: `#` or `!`.
    public var referencePrefix: String

    public var id: String { "\(repoID)#\(number)" }

    /// The reference people type and paste, such as `#12` or `!12`.
    public var reference: String { "\(referencePrefix)\(number)" }

    /// Who is asked to review it or has, by the same kind of name as
    /// `author`. Nil when the host did not say. A compatible view of
    /// `reviewerDetails`.
    public var reviewers: [String]? {
        get { reviewerDetails.isEmpty ? nil : reviewerDetails.map(\.name) }
        set { reviewerDetails = (newValue ?? []).map { DevReviewer(name: $0) } }
    }

    /// The later of when it was opened and when it last changed, for sorting.
    public var lastActivity: Date { max(updatedAt ?? .distantPast, createdAt ?? .distantPast) }

    /// It changed after it was opened, so the row says Updated, not Created.
    public var wasUpdatedAfterCreation: Bool {
        guard let createdAt, let updatedAt else { return false }
        return updatedAt.timeIntervalSince(createdAt) > 60
    }

    /// Whether `viewer` opened it or is one of its reviewers. Names are
    /// compared without case, since hosts are inconsistent about it.
    public func involves(_ viewer: DevViewer?) -> Bool {
        guard let viewer, !viewer.names.isEmpty else { return false }
        let people = ([author] + reviewerDetails.map { Optional($0.name) }).compactMap { $0?.lowercased() }
        return people.contains { viewer.names.contains($0) }
    }

    /// Whether `viewer` opened it. Names are compared without case.
    public func isAuthored(by viewer: DevViewer?) -> Bool {
        guard let viewer, let author = author?.lowercased() else { return false }
        return viewer.names.contains(author)
    }

    /// Whether it is the signed-in person's: the host's relations when it
    /// gave any, else the names in `viewer`.
    public func isMine(viewer: DevViewer?) -> Bool {
        relations.isEmpty ? involves(viewer) : true
    }

    /// Whether someone else opened it, by the host's relations when it gave
    /// any, else by `viewer`'s names. False when neither says who is signed in.
    public func isOthers(viewer: DevViewer?) -> Bool {
        if !relations.isEmpty { return !relations.contains(.createdByMe) }
        guard let viewer, !viewer.names.isEmpty else { return false }
        return !isAuthored(by: viewer)
    }

    public init(repoID: String, repo: String, number: Int, title: String, author: String?, headBranch: String?,
                baseBranch: String?, isDraft: Bool, checks: DevChecks, review: DevReviewState, updatedAt: Date?,
                url: String, reviewers: [String]? = nil, reviewerDetails: [DevReviewer]? = nil,
                createdAt: Date? = nil, state: DevPullState? = nil, hasConflicts: Bool = false, commentCount: Int = 0,
                relations: Set<DevPullRelation> = [], recentComments: [DevRecentComment] = [],
                referencePrefix: String = "#") {
        self.reviewerDetails = reviewerDetails ?? (reviewers ?? []).map { DevReviewer(name: $0) }
        self.repoID = repoID
        self.repo = repo
        self.number = number
        self.title = title
        self.author = author
        self.headBranch = headBranch
        self.baseBranch = baseBranch
        self.isDraft = isDraft
        self.checks = checks
        self.review = review
        self.updatedAt = updatedAt
        self.url = url
        self.createdAt = createdAt
        self.state = state ?? (isDraft ? .draft : .open)
        self.hasConflicts = hasConflicts
        self.commentCount = commentCount
        self.relations = relations
        self.recentComments = recentComments
        self.referencePrefix = referencePrefix
    }

    enum CodingKeys: String, CodingKey {
        case repoID, repo, number, title, author, headBranch, baseBranch, isDraft, checks, review, updatedAt, url
        case reviewers, reviewerDetails, createdAt, state, hasConflicts, commentCount, relations, recentComments
        case referencePrefix
    }

    /// Reads what an older version cached, which lacks the newer fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repoID = try c.decode(String.self, forKey: .repoID)
        repo = try c.decode(String.self, forKey: .repo)
        number = try c.decode(Int.self, forKey: .number)
        title = try c.decode(String.self, forKey: .title)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        headBranch = try c.decodeIfPresent(String.self, forKey: .headBranch)
        baseBranch = try c.decodeIfPresent(String.self, forKey: .baseBranch)
        isDraft = try c.decode(Bool.self, forKey: .isDraft)
        checks = try c.decode(DevChecks.self, forKey: .checks)
        review = try c.decode(DevReviewState.self, forKey: .review)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        url = try c.decode(String.self, forKey: .url)
        if let details = try c.decodeIfPresent([DevReviewer].self, forKey: .reviewerDetails) {
            reviewerDetails = details
        } else {
            reviewerDetails = (try c.decodeIfPresent([String].self, forKey: .reviewers) ?? []).map { DevReviewer(name: $0) }
        }
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        state = try c.decodeIfPresent(DevPullState.self, forKey: .state) ?? (isDraft ? .draft : .open)
        hasConflicts = try c.decodeIfPresent(Bool.self, forKey: .hasConflicts) ?? false
        commentCount = try c.decodeIfPresent(Int.self, forKey: .commentCount) ?? 0
        relations = try c.decodeIfPresent(Set<DevPullRelation>.self, forKey: .relations) ?? []
        recentComments = try c.decodeIfPresent([DevRecentComment].self, forKey: .recentComments) ?? []
        referencePrefix = try c.decodeIfPresent(String.self, forKey: .referencePrefix) ?? "#"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(repoID, forKey: .repoID)
        try c.encode(repo, forKey: .repo)
        try c.encode(number, forKey: .number)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(author, forKey: .author)
        try c.encodeIfPresent(headBranch, forKey: .headBranch)
        try c.encodeIfPresent(baseBranch, forKey: .baseBranch)
        try c.encode(isDraft, forKey: .isDraft)
        try c.encode(checks, forKey: .checks)
        try c.encode(review, forKey: .review)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try c.encode(url, forKey: .url)
        try c.encode(reviewerDetails, forKey: .reviewerDetails)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encode(state, forKey: .state)
        try c.encode(hasConflicts, forKey: .hasConflicts)
        try c.encode(commentCount, forKey: .commentCount)
        try c.encode(relations, forKey: .relations)
        try c.encode(recentComments, forKey: .recentComments)
        try c.encode(referencePrefix, forKey: .referencePrefix)
    }
}

public struct DevPullComment: Hashable, Identifiable, Sendable {
    public var id: String
    public var author: String
    public var body: String
    public var date: Date?
    public var url: String?
    /// The host's own note (a push, vote or status change), not something a
    /// person wrote. See `PullActivity`.
    public var isSystem: Bool

    public init(id: String, author: String, body: String, date: Date?, url: String?, isSystem: Bool = false) {
        self.isSystem = isSystem
        self.id = id
        self.author = author
        self.body = body
        self.date = date
        self.url = url
    }
}

/// One check or branch policy on a pull request.
public struct DevPullCheck: Codable, Hashable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case pending, success, failure, neutral, skipped }

    public var name: String
    public var state: State
    public var isRequired: Bool
    public var detailsURL: String?

    public var id: String { name + ":" + (detailsURL ?? "") }

    public init(name: String, state: State, isRequired: Bool = false, detailsURL: String? = nil) {
        self.name = name
        self.state = state
        self.isRequired = isRequired
        self.detailsURL = detailsURL
    }
}

/// What the pull request viewer shows. Never cached: it can hold anything
/// the repository holds.
public struct DevPullDetail: Hashable, Sendable {
    public var body: String
    /// The commit this was read at. Reviews and merges are pinned to it.
    public var headSHA: String
    /// The branch it merges into, when it was read. An action is refused if
    /// the pull request has since been pointed at another one.
    public var baseRef: String
    /// The base commit the diff was read against.
    public var baseSHA: String
    public var commits: [DevCommit]
    public var comments: [DevPullComment]
    /// Unified diff text, of exactly `headSHA`.
    public var diff: String
    /// The diff was too large to read whole.
    public var truncated: Bool
    /// The whole diff is held back, because the app withholds some paths and
    /// one of its headers could not be read.
    public var diffIsWithheld = false
    /// Files taken out of the diff because the app withholds them.
    public var withheldFiles = 0
    /// Each check or branch policy and where it stands. Empty when the host
    /// has none to list.
    public var checks: [DevPullCheck] = []

    public init(body: String, headSHA: String, baseRef: String, baseSHA: String, commits: [DevCommit],
                comments: [DevPullComment], diff: String, truncated: Bool) {
        self.body = body
        self.headSHA = headSHA
        self.baseRef = baseRef
        self.baseSHA = baseSHA
        self.commits = commits
        self.comments = comments
        self.diff = diff
        self.truncated = truncated
    }
}

/// The person signed in to a host, by every name its lists may use for
/// them, lowercased.
public struct DevViewer: Hashable, Sendable {
    public var names: Set<String>

    public init(names: [String?]) {
        self.names = Set(names.compactMap { $0?.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }
}

public enum DevMergeMethod: String, CaseIterable, Hashable, Sendable {
    case squash = "Squash"
    case merge = "Merge Commit"
    case rebase = "Rebase"
    /// Completes with the merge settings already on the pull request. Only a
    /// provider that lists it in `DevelopmentProvider.mergeMethods` takes it.
    case pullRequestSettings = "Pull Request Settings"
}

/// What a person can do to a pull request from the viewer.
public enum DevPullAction: Hashable, Sendable {
    /// Approves `headSHA`. Refused if the head moved, the base branch is no
    /// longer `baseRef`, or that branch was rewritten so it no longer holds
    /// `baseSHA`, the commit compared with. A branch that merely advanced is fine.
    case approve(headSHA: String, baseRef: String, baseSHA: String? = nil)
    /// Requests changes on `headSHA`, under the same conditions as approve.
    case requestChanges(String, headSHA: String, baseRef: String, baseSHA: String? = nil)
    case comment(String)
    case markReady
    case convertToDraft
    /// Merges under the same conditions as approve. Never bypasses checks.
    case merge(DevMergeMethod, headSHA: String, baseRef: String, baseSHA: String? = nil)
    case close
}

/// The Development tab's view of a host. The tab shows only the segments its
/// `capabilities` declare.
public protocol DevelopmentProvider: Sendable {
    var kind: RepoProviderKind { get }
    var capabilities: ProviderCapabilities { get }
    /// Whether Markdown from this host may load an image from `url`.
    func allowsImage(_ url: URL?) -> Bool

    func commits(in repo: DevRepo) throws -> [DevCommit]
    func runs(in repo: DevRepo) throws -> [DevPipelineRun]
    func rerun(_ run: DevPipelineRun, in repo: DevRepo, failedOnly: Bool) throws
    func cancel(_ run: DevPipelineRun, in repo: DevRepo) throws
    func log(of run: DevPipelineRun, in repo: DevRepo) throws -> String
    /// The run's stages, jobs, steps and logs, for the run view. Nil when the
    /// host cannot show them, and the run opens as one log.
    func runDetail(for run: DevPipelineRun, in repo: DevRepo) -> (any RunDetailProvider)?

    func pullRequests(in repo: DevRepo) throws -> [DevPullRequest]
    /// Head commits of the most recent pull requests merged into `base`. A
    /// commit that is not listed may still be merged.
    func mergedHeads(in repo: DevRepo, base: String) throws -> Set<String>
    func detail(of pull: DevPullRequest, in repo: DevRepo) throws -> DevPullDetail
    func perform(_ action: DevPullAction, on pull: DevPullRequest, in repo: DevRepo) throws
    /// Judges the pull request as it stands now.
    func risk(of pull: DevPullRequest, in repo: DevRepo) throws -> PullRequestRisk
    /// Checks out exactly the commit the request was judged at, in a worktree
    /// of `repo`. The lane opened there is always a plain shell.
    func checkOut(_ request: SafeLaneRequest, in repo: DevRepo) throws -> URL
    /// Reads the one item a link names, without listing the repository. The
    /// default throws `SingleItemUnsupported`.
    func item(at address: DevItemAddress, in repo: DevRepo) throws -> DevLinkedItem
    /// Who is signed in, for the Mine filter. Nil when the host cannot say.
    func viewer() throws -> DevViewer?
    /// The unified diff one commit made, for the commit view. Nil when the
    /// host could not produce it, such as a commit too large to diff. The
    /// default throws `CommitDiffUnsupported`.
    func commitDiff(of commit: DevCommit, in repo: DevRepo) throws -> String?

    // MARK: Optional hooks. Each has a default, so a provider adds only what its host can do.

    /// The merge methods a person may pick for this host. A method not listed
    /// is never offered, and the provider refuses it.
    var mergeMethods: [DevMergeMethod] { get }
    /// Commits of `repo` made since `date`, newest first. The default reads
    /// `commits(in:)` and keeps those since.
    func commits(in repo: DevRepo, since date: Date?) throws -> [DevCommit]
    /// The files one commit changed, for a commit whose diff cannot be had,
    /// such as one with no local clone. The default throws
    /// `CommitChangesUnsupported`.
    func commitChanges(of commit: DevCommit, in repo: DevRepo) throws -> [DevCommitChange]
    /// The runs of one pipeline, newest first, so a link to a pipeline opens
    /// its latest run. Nil when it has none. The default throws
    /// `SingleItemUnsupported`.
    func latestRun(definition: String, in repo: DevRepo) throws -> DevPipelineRun?
    /// Open pull requests the host knows of beyond the registry's repositories,
    /// such as every one the signed-in person is part of. Rows name a stand-in
    /// `repoID` for a repository the registry does not list. Nil, the default,
    /// reads only the registry's repositories.
    func discoverPulls() async throws -> [DevPullRequest]?
    /// Recent runs beyond the registry's repositories. Nil by default.
    func discoverRuns() async throws -> [DevPipelineRun]?
    /// Runs beyond the registry's repositories read again between
    /// discoveries, under `usesPipelineRefreshPolicy`: for example the
    /// active ones, or a few sources in turn. The rows update the list in
    /// place. Nil, the default, leaves those runs as discovery last read them.
    func refreshDiscoveredRuns() async throws -> [DevPipelineRun]?
    /// Recent commits beyond the registry's repositories, made since `date`.
    /// Nil by default.
    func discoverCommits(since date: Date?) async throws -> [DevCommit]?
    /// The approvals holding each of `runs`, by run id, for the list's badge
    /// and Approval pill. Only active runs need an answer. The default asks
    /// each one's `runDetail(for:in:)`; a host that lists them in one call
    /// answers faster.
    func pendingApprovals(for runs: [DevPipelineRun], in repo: DevRepo) async throws -> [Int: [RunApproval]]
}

/// One file a commit changed.
public struct DevCommitChange: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case added, modified, removed, renamed, other }

    public var path: String
    public var kind: Kind
    public var id: String { path }

    public init(path: String, kind: Kind) {
        self.path = path
        self.kind = kind
    }
}

/// What a provider that cannot list a commit's changed files throws.
public struct CommitChangesUnsupported: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "This host cannot list a commit's changed files here." }
}

/// What a provider that cannot show one commit's changes throws.
public struct CommitDiffUnsupported: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "This host cannot show a commit's changes here." }
}

/// What a provider without merged pull request lookup throws. An empty set
/// would read as "nothing is merged".
public struct MergedHeadsUnsupported: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "This provider cannot list merged pull requests." }
}

public extension DevelopmentProvider {
    func mergedHeads(in repo: DevRepo, base: String) throws -> Set<String> { throw MergedHeadsUnsupported() }
    func runDetail(for run: DevPipelineRun, in repo: DevRepo) -> (any RunDetailProvider)? { nil }
    func viewer() throws -> DevViewer? { nil }
    func commitDiff(of commit: DevCommit, in repo: DevRepo) throws -> String? { throw CommitDiffUnsupported() }
    var mergeMethods: [DevMergeMethod] { [.squash, .merge, .rebase] }

    func commits(in repo: DevRepo, since date: Date?) throws -> [DevCommit] {
        let rows = try commits(in: repo)
        guard let date else { return rows }
        return rows.filter { ($0.date ?? .distantFuture) >= date }
    }

    func commitChanges(of commit: DevCommit, in repo: DevRepo) throws -> [DevCommitChange] {
        throw CommitChangesUnsupported()
    }

    func latestRun(definition: String, in repo: DevRepo) throws -> DevPipelineRun? { throw SingleItemUnsupported() }
    func discoverPulls() async throws -> [DevPullRequest]? { nil }
    func discoverRuns() async throws -> [DevPipelineRun]? { nil }
    func refreshDiscoveredRuns() async throws -> [DevPipelineRun]? { nil }
    func discoverCommits(since date: Date?) async throws -> [DevCommit]? { nil }

    func pendingApprovals(for runs: [DevPipelineRun], in repo: DevRepo) async throws -> [Int: [RunApproval]] {
        let active = runs.filter { !$0.isFinished }
        return await withTaskGroup(of: (Int, [RunApproval])?.self) { group in
            for run in active {
                guard let detail = runDetail(for: run, in: repo) else { continue }
                group.addTask {
                    guard let approvals = try? await detail.approvals(), !approvals.isEmpty else { return nil }
                    return (run.runID, approvals)
                }
            }
            var found: [Int: [RunApproval]] = [:]
            for await item in group { if let item { found[item.0] = item.1 } }
            return found
        }
    }
}

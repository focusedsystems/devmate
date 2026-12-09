import AppKit
import DevMateCore
import Foundation

/// One match from `DevelopmentModel.search`, for an app's global search.
public struct DevSearchHit: Identifiable, Hashable, Sendable {
    public enum Category: String, CaseIterable, Sendable {
        case pullRequests = "Pull Requests"
        case commits = "Commits"
        case pipelines = "Pipelines"
    }

    public var id: String
    public var category: Category
    public var title: String
    public var subtitle: String
    /// Which field matched and its value, such as `Title: Fix the build`.
    public var matched: String
    /// What opening the hit shows, for `DevelopmentModel.openLightbox`.
    public var item: DevLightboxItem

    public init(id: String, category: Category, title: String, subtitle: String, matched: String, item: DevLightboxItem) {
        self.id = id
        self.category = category
        self.title = title
        self.subtitle = subtitle
        self.matched = matched
        self.item = item
    }
}

/// One comment in the recent activity feed, with the pull request it is on.
public struct DevActivityEntry: Identifiable, Hashable, Sendable {
    public var comment: DevRecentComment
    public var pull: DevPullRequest
    public var id: String { "\(pull.id):\(comment.id)" }
}

public extension DevelopmentModel {
    // MARK: Read-only lists

    /// The open pull requests read so far, before any filter.
    var allPulls: [DevPullRequest] { pulls.value }
    /// The commits read so far, before any filter.
    var allCommits: [DevCommit] { commits.value }
    /// The runs read so far, before any filter.
    var allRuns: [DevPipelineRun] { runs.value }
    /// When each list was last read, and whether a read is going.
    var pullsLoadedAt: Date? { pulls.loadedAt }
    var commitsLoadedAt: Date? { commits.loadedAt }
    var runsLoadedAt: Date? { runs.loadedAt }
    var isLoadingPulls: Bool { pulls.isLoading }
    var isLoadingCommits: Bool { commits.isLoading }
    var isLoadingRuns: Bool { runs.isLoading }

    // MARK: Loading

    /// Reads Pulls, Commits and Pipelines, whether or not they are showing,
    /// and returns when each read has finished. A list read in the last few
    /// minutes is left as it is unless `force` is set.
    func loadAll(force: Bool = false) async {
        repos.reloadRecords()
        let tasks = [
            segments.contains(.pullRequests) ? loadPulls(force: force) : nil,
            segments.contains(.commits) ? loadCommits(force: force) : nil,
            segments.contains(.pipelines) ? loadRuns(force: force) : nil,
        ].compactMap { $0 }
        for task in tasks { await task.value }
    }

    /// Keeps the lists and the inbox fresh while the app runs, whether or not
    /// the Development tab is showing, so a global search and an activity feed
    /// have rows. Reads at most every `interval` seconds and only while the
    /// app is active, unless `whileInactive` is set. Calling it again
    /// replaces the earlier schedule. With `usesPipelineRefreshPolicy` on,
    /// runs follow that policy instead of `interval`.
    func startBackgroundRefresh(every interval: TimeInterval = 120, whileInactive: Bool = false) {
        stopBackgroundRefresh()
        let task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if whileInactive || NSApp.isActive {
                    let age = interval - 1
                    if segments.contains(.pullRequests), pulls.loadedAt.map({ Date().timeIntervalSince($0) > age }) ?? true {
                        loadPulls(force: true)
                    }
                    if segments.contains(.commits), commits.loadedAt.map({ Date().timeIntervalSince($0) > age }) ?? true {
                        loadCommits(force: true)
                    }
                    if segments.contains(.pipelines) {
                        if usesPipelineRefreshPolicy {
                            refreshRunsIfDue(visible: segment == .pipelines)
                        } else if runs.loadedAt.map({ Date().timeIntervalSince($0) > age }) ?? true {
                            loadRuns(force: true)
                        }
                    }
                    if notifications != nil,
                       inboxLoadedAt.map({ Date().timeIntervalSince($0) >= Self.inboxPollInterval - 1 }) ?? true {
                        loadInbox(force: true)
                    }
                }
                try? await Task.sleep(for: .seconds(usesPipelineRefreshPolicy ? min(interval, 15) : interval))
            }
        }
        backgroundTasks.append(task)
    }

    func stopBackgroundRefresh() {
        backgroundTasks.forEach { $0.cancel() }
        backgroundTasks = []
    }

    // MARK: Search

    /// Pull requests, commits and runs that match `query`, from what has been
    /// read, up to `limit` of each kind. A number, bare or after `#` or `!`,
    /// finds only the item with that number. A hash of seven or more hex
    /// digits finds commits by their start. Anything else matches the
    /// title, repository, author and branch.
    func search(_ query: String, limit: Int = 8) -> [DevSearchHit] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, limit > 0 else { return [] }
        return Self.searchHits(query: text, pulls: pulls.value, commits: commits.value, runs: runs.value, limit: limit,
                               host: { [self] in host(ofRepo: $0).chipTitle })
    }

    /// A number as people paste it: `27391`, `#27391` or `!27391`.
    nonisolated static func searchNumber(_ query: String) -> Int? {
        var text = query.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") || text.hasPrefix("!") { text.removeFirst() }
        guard !text.isEmpty, text.count <= 10, text.allSatisfy(\.isNumber) else { return nil }
        return Int(text)
    }

    /// The first field that contains the text, with its label.
    nonisolated static func firstMatch(_ query: String, _ fields: [(String, String?)]) -> (String, String)? {
        for (label, value) in fields {
            if let value, value.localizedCaseInsensitiveContains(query) { return (label, value) }
        }
        return nil
    }

    nonisolated static func searchHits(query: String, pulls: [DevPullRequest], commits: [DevCommit], runs: [DevPipelineRun],
                                       limit: Int, host: (String) -> String) -> [DevSearchHit] {
        let wanted = searchNumber(query)
        var hits: [DevSearchHit] = []

        var count = 0
        for pull in pulls {
            let matched: (String, String)?
            if let wanted {
                matched = pull.number == wanted ? ("Number", pull.reference) : nil
            } else {
                matched = firstMatch(query, [("Title", pull.title), ("Repository", pull.repo), ("Author", pull.author),
                                             ("Branch", pull.headBranch)])
            }
            guard let (label, value) = matched else { continue }
            hits.append(DevSearchHit(id: "pull-\(pull.id)", category: .pullRequests, title: pull.title,
                                     subtitle: [pull.reference, pull.repo, pull.author].compactMap { $0 }.joined(separator: " · "),
                                     matched: "\(label): \(value)", item: .pull(pull)))
            count += 1
            if count >= limit { break }
        }

        let needle = query.lowercased()
        let looksLikeSHA = needle.count >= 7 && needle.allSatisfy(\.isHexDigit)
        count = 0
        for commit in commits {
            let matched: (String, String)?
            if looksLikeSHA {
                matched = commit.sha.lowercased().hasPrefix(needle) ? ("SHA", String(commit.sha.prefix(10))) : nil
            } else {
                matched = firstMatch(query, [("Message", commit.subject), ("Author", commit.author)])
            }
            guard let (label, value) = matched else { continue }
            hits.append(DevSearchHit(id: "commit-\(commit.id)", category: .commits, title: commit.subject,
                                     subtitle: [commit.shortSHA, commit.repo, commit.author].compactMap { $0 }
                                         .filter { !$0.isEmpty }.joined(separator: " · "),
                                     matched: "\(label): \(value)", item: .commit(commit)))
            count += 1
            if count >= limit { break }
        }

        count = 0
        for run in runs {
            let matched: (String, String)?
            if let wanted {
                if run.runID == wanted {
                    matched = ("Run", "\(run.runID)")
                } else if run.runNumber == "\(wanted)" {
                    matched = ("Run number", run.runNumber ?? "")
                } else {
                    matched = nil
                }
            } else {
                matched = firstMatch(query, [("Pipeline", run.pipeline), ("Run", run.runNumber ?? run.title),
                                             ("Branch", run.branch), ("Repository", run.repo)])
            }
            guard let (label, value) = matched else { continue }
            hits.append(DevSearchHit(id: "run-\(run.id)", category: .pipelines,
                                     title: "\(run.pipeline) \(run.runNumber ?? run.title)",
                                     subtitle: [run.state.rawValue, run.repo, run.branch ?? ""].filter { !$0.isEmpty }
                                         .joined(separator: " · "),
                                     matched: "\(label): \(value)", item: .run(run)))
            count += 1
            if count >= limit { break }
        }
        return hits
    }

    // MARK: Recent activity

    /// Recent comments and reviews across the pull requests read, newest
    /// first. `hideMine` leaves out the ones the signed-in person wrote.
    func recentActivity(hideMine: Bool = false, limit: Int = 100) -> [DevActivityEntry] {
        let mine = hideMine ? viewers.values.reduce(into: Set<String>()) { $0.formUnion($1.names) } : []
        let hosts = repoHosts
        let entries = pulls.value
            .filter { matchesHost($0.repoID, in: hosts) }
            .flatMap { pull in pull.recentComments.map { DevActivityEntry(comment: $0, pull: pull) } }
            .filter { !hideMine || !mine.contains($0.comment.author.lowercased()) }
            .sorted { ($0.comment.date ?? .distantPast) > ($1.comment.date ?? .distantPast) }
        return Array(entries.prefix(limit))
    }

    /// Shows a pull request from the activity feed or a search hit in its own
    /// list, with the filters that would hide it cleared.
    func reveal(_ pull: DevPullRequest) { showInList(.pull(pull)) }

    // MARK: Inbox

    /// Seconds between reads of the notification inbox while the app polls.
    static var inboxPollInterval: TimeInterval { 300 }

    /// How many notifications are unread.
    var unreadNotificationCount: Int { inbox.filter(\.unread).count }

    /// Reads the inbox. Without `force`, one read in the last five minutes is
    /// kept.
    func loadInbox(force: Bool = false) {
        guard let notifications else { return }
        if !force {
            if inboxIsLoading { return }
            if let at = inboxLoadedAt, Date().timeIntervalSince(at) < Self.inboxPollInterval { return }
        }
        inboxTask?.cancel()
        let includeRead = inboxShowsRead
        inboxIsLoading = true
        inboxTask = Task {
            defer { inboxIsLoading = false }
            do {
                let rows = try await notifications.notifications(includeRead: includeRead, limit: 200)
                guard !Task.isCancelled else { return }
                inbox = rows
                inboxError = nil
                inboxLoadedAt = Date()
            } catch {
                guard !Task.isCancelled else { return }
                inboxError = error.localizedDescription
            }
        }
    }

    /// Switches between Unread and All, which are different lists on the host.
    func setInboxShowsRead(_ show: Bool) {
        guard inboxShowsRead != show else { return }
        inboxShowsRead = show
        loadInbox(force: true)
    }

    private func withThread(_ id: String, _ work: @escaping () async throws -> Void) {
        inboxBusy.insert(id)
        Task {
            defer { inboxBusy.remove(id) }
            do { try await work() } catch { actionError = error.localizedDescription }
        }
    }

    private func setUnread(_ id: String, _ unread: Bool) {
        guard let index = inbox.firstIndex(where: { $0.id == id }) else { return }
        inbox[index].unread = unread
        if !inboxShowsRead, !unread { inbox.remove(at: index) }
    }

    func markRead(_ notification: DevNotification) {
        guard let notifications else { return }
        withThread(notification.id) { [weak self] in
            try await notifications.markRead(notification)
            self?.setUnread(notification.id, false)
        }
    }

    func markDone(_ notification: DevNotification) {
        guard let notifications else { return }
        withThread(notification.id) { [weak self] in
            try await notifications.markDone(notification)
            self?.inbox.removeAll { $0.id == notification.id }
        }
    }

    func unsubscribe(_ notification: DevNotification) {
        guard let notifications else { return }
        withThread(notification.id) { [weak self] in
            try await notifications.unsubscribe(notification)
            self?.setUnread(notification.id, false)
        }
    }

    func markAllNotificationsRead() {
        guard let notifications else { return }
        Task {
            do {
                try await notifications.markAllRead()
                for index in inbox.indices { inbox[index].unread = false }
                if !inboxShowsRead { inbox.removeAll() }
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    /// Opens what a notification is about: a pull request opens in the
    /// Pulls list, even when it was not read yet; anything else goes to the
    /// browser. The thread is marked read either way.
    func open(_ notification: DevNotification) {
        if notification.unread { markRead(notification) }
        guard notification.subject == .pullRequest, let number = notification.subjectNumber,
              hosts.contains(notifications?.kind ?? .github) else {
            DevWeb.open(notification.webURL)
            return
        }
        let key = notification.repository.lowercased()
        if let known = pulls.value.first(where: {
            $0.number == number && (Self.remoteKey(url: $0.url) == key)
        }) {
            showInList(.pull(known))
            return
        }
        openLink(DevItemAddress(kind: .pull, remote: notification.repository, item: "\(number)",
                                webAddress: notification.webURL), host: notifications?.kind)
    }

    /// The pull request a notification names, when it is already read.
    func pull(for notification: DevNotification) -> DevPullRequest? {
        guard notification.subject == .pullRequest, let number = notification.subjectNumber else { return nil }
        let key = notification.repository.lowercased()
        return pulls.value.first { $0.number == number && Self.remoteKey(url: $0.url) == key }
    }

    /// `owner/repo` of a pull request's web address, in lower case.
    nonisolated static func remoteKey(url: String) -> String {
        let parts = url.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(where: { $0 == "pull" || $0 == "pullrequest" }), index >= 2 else { return "" }
        if parts[index - 1] == "_git" { return "" }
        return (parts[index - 2] + "/" + parts[index - 1]).lowercased()
    }
}

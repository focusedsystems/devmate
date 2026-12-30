import DevMateCore
import SwiftUI

/// Runs across the repositories and hosts as one list, newest first, with
/// host chips, the repository menu and state pills over it, beside the
/// selected run's stages, jobs and log. While a run is going, the list reads
/// itself again every thirty seconds.
struct DevPipelinesView: View {
    @ObservedObject var model: DevelopmentModel
    @AppStorage("devmate.development.pipelinesDetailShare") private var fraction = 0.0

    var body: some View {
        DetailSplitView(fraction: $fraction, showsDetail: true, minLeading: 340, minTrailing: 480) {
            VStack(spacing: 0) {
                filterBar
                Divider()
                if !model.runs.failedEntirely { DevSourceErrorBanner(errors: model.runs.errors) }
                list
            }
        } trailing: {
            if let run = model.run {
                DevRunDetailPane(model: model, run: run).id(run.id)
            } else {
                DevNothingSelected(title: "No Run Selected", systemImage: "play.circle",
                                   detail: "Choose a run to see its stages, jobs and log.")
            }
        }
        .task {
            while !Task.isCancelled {
                if model.usesPipelineRefreshPolicy {
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { break }
                    model.refreshRunsIfDue(visible: true)
                } else {
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled else { break }
                    if model.runs.value.contains(where: { !$0.isFinished }) { model.loadRuns(force: true) }
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.reviewingApprovalRun != nil },
                                    set: { if !$0 { model.reviewingApprovalRun = nil } })) {
            if let run = model.runs.value.first(where: { $0.id == model.reviewingApprovalRun }) {
                DevApprovalReviewSheet(model: model, run: run)
            }
        }
        .confirmationDialog("Cancel this run?", isPresented: cancelPresented, titleVisibility: .visible,
                            presenting: model.pendingCancel) { _ in
            Button("Cancel Run", role: .destructive) { model.confirmCancel() }
            Button("Keep Running", role: .cancel) { model.pendingCancel = nil }
        } message: { run in
            Text("\(run.pipeline) in \(run.repo) stops where it is.")
        }
    }

    private var cancelPresented: Binding<Bool> {
        Binding(get: { model.pendingCancel != nil }, set: { if !$0 { model.pendingCancel = nil } })
    }

    /// Hosts, repository and when the list was read on the first row; the
    /// state pills, each with its count, on the second.
    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                DevHostChips(model: model) { model.runCount(host: $0) }
                DevRepoFilterMenu(selection: $model.repoFilter, entries: model.repoEntries(model.runs.value.map(\.repoID)),
                                  hosts: model.hosts)
                Spacer(minLength: 0)
                DevCheckedLabel(loadedAt: model.runs.loadedAt, isLoading: model.runs.isLoading)
            }
            HStack(spacing: 4) {
                ForEach(DevRunFilter.allCases, id: \.self) { filter in
                    let count = model.runCount(filter)
                    if filter != .approval || count > 0 || model.runFilter == filter {
                        DevFilterChip(title: filter.rawValue, count: count, tint: filter.tint,
                                      isOn: model.runFilter == filter) { model.toggleRunFilter(filter) }
                            .help(filter == .approval ? "Runs waiting for an approval or a manual validation" : "Only \(filter.rawValue.lowercased()) runs")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .splitSidebarFit()
    }

    private var list: some View {
        let rows = model.visibleRuns
        return List(selection: $model.selectedRun) {
            ForEach(rows) { run in
                DevRunRow(run: run, host: model.host(ofRepo: run.repoID), isBusy: model.isBusy(run),
                          isAwaitingApproval: model.isAwaitingApproval(run))
                    .tag(run.id)
                    .onDrag { NSItemProvider(object: model.agentContext(run).text as NSString) }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: DevPipelineRun.ID.self) { ids in
            if let run = rows.first(where: { ids.contains($0.id) }) { DevRunMenuItems(model: model, run: run) }
        } primaryAction: { ids in
            if let run = rows.first(where: { ids.contains($0.id) }) { model.openLightbox(.run(run)) }
        }
        .onCopyCommand {
            guard let run = model.run else { return [] }
            return [NSItemProvider(object: run.url as NSString)]
        }
        .overlay { if rows.isEmpty { emptyState } }
        .overlay(alignment: .bottomTrailing) {
            DevLoadFooter(isLoading: model.runs.isLoading, loadedAt: model.runs.loadedAt,
                          errors: model.runs.errors, count: "\(rows.count) runs")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.runs.isLoading {
            ProgressView("Reading runs…")
        } else if model.runs.failedEntirely {
            DevReadFailure(what: "Runs", errors: model.runs.errors) { model.load(.pipelines, force: true) }
        } else {
            ContentUnavailableView("No Runs", systemImage: "play.circle",
                                   description: Text(model.runs.value.isEmpty ? "Nothing read yet." : "Nothing matches the filters."))
        }
    }
}

/// One run in the list: its host's colour, its state, the pipeline and run,
/// then the repository, branch and event, with when it started and how long
/// it took.
struct DevRunRow: View {
    let run: DevPipelineRun
    let host: RepoProviderKind
    let isBusy: Bool
    var isAwaitingApproval = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(host.chipTint)
                .frame(width: 3)
                .accessibilityHidden(true)
            DevRunStateLabel(run: run).labelStyle(.iconOnly).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(run.pipeline).appFont(.body, weight: .semibold).lineLimit(1)
                    if let number = run.runNumber { Text(verbatim: "#\(number)").appFont(.caption).monospacedDigit().foregroundStyle(.secondary) }
                    Text(run.title).appFont(.caption).foregroundStyle(.secondary).lineLimit(1).help(run.title)
                    if isAwaitingApproval { DevPullTag(text: "Approval", color: .orange) }
                }
                HStack(spacing: 6) {
                    Text(run.repo).appFont(.caption, design: .monospaced).lineLimit(1)
                    if let branch = run.branch {
                        Image(systemName: "arrow.triangle.branch").imageScale(.small)
                        Text(branch).appFont(.caption, design: .monospaced).lineLimit(1).truncationMode(.middle)
                    }
                    if let event = run.event {
                        Text("·")
                        Text(event).appFont(.caption).lineLimit(1)
                    }
                    if let who = run.triggeredBy {
                        Text("·")
                        Text(who).appFont(.caption).lineLimit(1)
                    }
                }
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isBusy { ProgressView().controlSize(.small) }
            VStack(alignment: .trailing, spacing: 2) {
                Text(DevWeb.relative(run.startedAt))
                Text(DevWeb.duration(run.duration())).monospacedDigit()
            }
            .appFont(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(run.pipeline), \(run.title), \(run.state.rawValue), \(run.repo)")
    }
}

/// The commands for one run, shared by the list's context menu and the
/// run's More menu.
struct DevRunMenuItems: View {
    @ObservedObject var model: DevelopmentModel
    let run: DevPipelineRun

    var body: some View {
        Button("Open in Lightbox") { model.openLightbox(.run(run)) }
        Button("Open in Browser") { DevWeb.open(run.url) }
        Divider()
        Button("Re-run") { model.rerun(run, failedOnly: false) }
            .disabled(!run.isFinished || model.isBusy(run))
        Button("Re-run Failed Jobs") { model.rerun(run, failedOnly: true) }
            .disabled(run.state != .failed || model.isBusy(run))
        Button("Cancel Run…") { model.requestCancel(run) }
            .disabled(run.isFinished || model.isBusy(run))
        Divider()
        Button("Copy Log") { model.copyLog(of: run) }
        Button("Copy Failed Stages") { model.copyStages(of: run, failedOnly: true) }
            .disabled(!run.isFinished)
        Button("Copy All Stages") { model.copyStages(of: run, failedOnly: false) }
        if model.isAwaitingApproval(run) {
            Button("Review Approval…") { model.reviewingApprovalRun = run.id }
        }
        if model.slots.sendRunToAgent != nil {
            Button("Send Report to Agent") { model.sendToAgent(run) }
            Button("Send Failed Stages to Agent") { model.sendStagesToAgent(run) }
                .disabled(!run.isFinished)
        }
        Button("Copy Link") { DevWeb.copy(run.url) }
        DevAgentMenuItems(model.agentContext(run), send: model.slots.sendToAgent)
    }
}

/// A run's page: a header with its state, where it ran and the day-to-day
/// actions, over its stages, jobs and steps with the selected one's log when
/// the host can show them, else the run's one log. The list's detail pane
/// and the lightbox both show it.
struct DevRunDetailPane: View {
    @ObservedObject var model: DevelopmentModel
    let run: DevPipelineRun
    private let usesOutline: Bool
    @StateObject private var detail: RunDetailModel

    init(model: DevelopmentModel, run: DevPipelineRun) {
        self.model = model
        self.run = run
        let provider = model.runDetailProvider(for: run)
        usesOutline = provider != nil
        _detail = StateObject(wrappedValue: RunDetailModel(provider: provider ?? NoRunDetail(),
                                                           runName: "\(run.pipeline) \(run.title)"))
    }

    var body: some View {
        if usesOutline {
            RunDetailView(model: detail) { header }
        } else {
            DevRunLogPane(model: model, run: run) { header }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            DevRunStateLabel(run: run).labelStyle(.iconOnly).appFont(.title3)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(run.pipeline).appFont(.title3, weight: .semibold).lineLimit(1)
                    Text(run.title).appFont(.callout).foregroundStyle(.secondary).lineLimit(1).help(run.title)
                    DevPullTag(text: run.state.rawValue, color: DevRunStateLabel.color(run.state))
                }
                HStack(spacing: 6) {
                    Text(run.repo).appFont(.caption, design: .monospaced)
                    if let branch = run.branch {
                        Image(systemName: "arrow.triangle.branch").imageScale(.small)
                        Text(branch).appFont(.caption, design: .monospaced).lineLimit(1).truncationMode(.middle)
                    }
                    if let event = run.event {
                        Text("·")
                        Text(event)
                    }
                    if let started = run.startedAt {
                        Text("·")
                        Text(started.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let duration = run.duration() { Text(DevWeb.duration(duration)).monospacedDigit() }
                }
                .appFont(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if model.isBusy(run) { ProgressView().controlSize(.small) }
            if model.isAwaitingApproval(run) {
                DevVerbButton(title: "Review Approval", systemImage: "hand.raised", tint: .orange) {
                    model.reviewingApprovalRun = run.id
                }
                .help("Approve or reject the approval holding this run")
            }
            if run.isFinished {
                DevVerbButton(title: "Rerun", systemImage: "arrow.clockwise", tint: .green) {
                    model.rerun(run, failedOnly: false)
                }
                .disabled(model.isBusy(run))
                .help("Run every job of this run again")
            } else {
                DevVerbButton(title: "Cancel", systemImage: "xmark", tint: .orange) { model.requestCancel(run) }
                    .disabled(model.isBusy(run))
                    .help("Stop this run")
            }
            DevAgentButton(context: model.agentContext(run), send: model.slots.sendToAgent)
            Button { model.copyLog(of: run) } label: { Label("Copy Log", systemImage: "doc.on.doc") }
                .help("Copy the log with the run's details")
            Button { DevWeb.open(run.url) } label: { Label("Open in Browser", systemImage: "globe") }
                .help("Open in browser")
            Button { DevWeb.copy(run.url) } label: { Label("Copy Link", systemImage: "link") }
                .help("Copy link")
            Menu {
                DevRunMenuItems(model: model, run: run)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Re-run, send or copy")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(14)
    }
}

/// A tinted capsule button with a symbol, for a pull request's or run's
/// day-to-day actions.
struct DevVerbButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    var isRunning = false
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if isRunning {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: systemImage).appFont(fixed: 9, weight: .bold)
                }
                Text(title).appFont(fixed: 11, weight: .medium)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(title)
    }
}

struct DevRunStateLabel: View {
    let run: DevPipelineRun

    var body: some View {
        Label {
            Text(run.state.rawValue).appFont(.body)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .help(run.detail)
    }

    private var symbol: String {
        switch run.state {
        case .running: return "circle.dotted.circle"
        case .queued: return "clock"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .cancelled: return "slash.circle"
        case .needsAction: return "exclamationmark.circle.fill"
        case .skipped: return "minus.circle"
        }
    }

    private var color: Color { Self.color(run.state) }

    static func color(_ state: DevPipelineRun.State) -> Color {
        switch state {
        case .running, .queued: return .blue
        case .succeeded: return .green
        case .failed: return .red
        case .needsAction: return .orange
        case .cancelled, .skipped: return .secondary
        }
    }
}


/// A run whose host cannot show its stages: the header over its one log.
private struct DevRunLogPane<Header: View>: View {
    @ObservedObject var model: DevelopmentModel
    let run: DevPipelineRun
    @ViewBuilder let header: () -> Header
    @State private var text = ""
    @State private var problem: String?
    @State private var isLoading = true

    var body: some View {
        VStack(spacing: 0) {
            header()
            Divider()
            if let problem {
                ContentUnavailableView("No Log", systemImage: "doc.text", description: Text(problem))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isLoading && text.isEmpty {
                ProgressView("Reading the log…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DevLogTextView(text: text)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The header stays at the top and the log takes the rest, whatever
        // the log's own size.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: run.id) {
            do {
                text = try await model.log(of: run)
            } catch {
                problem = error.localizedDescription
            }
            isLoading = false
        }
    }
}

private struct NoRunDetail: RunDetailProvider {
    func timeline() async throws -> RunTimeline { RunTimeline() }
    func log(job: RunJob, step: RunStep?) async throws -> String { "" }
}

/// The approvals holding one run, answered one at a time with the same card
/// the run view shows, and how many other runs wait after this one.
struct DevApprovalReviewSheet: View {
    @ObservedObject var model: DevelopmentModel
    let run: DevPipelineRun

    private var approvals: [RunApproval] { model.approvals(for: run) }
    private var others: Int { model.approvalRunCount - (model.isAwaitingApproval(run) ? 1 : 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(run.pipeline) \(run.title)").appFont(.headline).lineLimit(2)
                Spacer()
                Button("Done") { model.reviewingApprovalRun = nil }.keyboardShortcut(.cancelAction)
            }
            if let approval = approvals.first {
                RunApprovalCard(approval: approval, runName: "\(run.pipeline) \(run.title)") { approve, comment in
                    try await model.respond(to: approval, for: run, approve: approve, comment: comment)
                }
                .id(approval.id)
                if approvals.count > 1 {
                    Text("\(approvals.count - 1) more approval\(approvals.count == 2 ? "" : "s") on this run after this one")
                        .appFont(.caption).foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView("Nothing Is Waiting", systemImage: "checkmark.circle",
                                       description: Text("This run has no approval waiting."))
            }
            if others > 0 {
                Text("\(others) more run\(others == 1 ? "" : "s") waiting after this one")
                    .appFont(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 520)
        .frame(minHeight: 240)
    }
}

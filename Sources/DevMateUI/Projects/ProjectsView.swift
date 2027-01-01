import AppKit
import DevMateCore
import SwiftUI

/// The Projects view: the filter row, a sortable table or a board, and the
/// selected item's detail beside it. It shows what its provider declares and
/// uses the provider's words.
public struct ProjectsView: View {
    @ObservedObject var model: ProjectsModel
    private let controls: DevMateControlsPlacement
    private let mineHeader: AnyView?
    @State private var newContainer: String?
    @Environment(\.devMateLightboxInWindow) private var lightboxInWindow

    /// The items read themselves again every minute and when the window
    /// becomes key, so the view has no refresh button. `controls: .pane`
    /// moves the view switch, Sort, Filters, New and the search field out of
    /// the window's toolbar into a header in the view.
    public init(model: ProjectsModel, controls: DevMateControlsPlacement = .windowToolbar) {
        self.model = model
        self.controls = controls
        self.mineHeader = nil
    }

    /// As above, with a view of the app's own above Mine's tiles, such as a
    /// reminder card.
    public init<Header: View>(model: ProjectsModel, controls: DevMateControlsPlacement = .windowToolbar,
                              @ViewBuilder mineHeader: () -> Header) {
        self.model = model
        self.controls = controls
        self.mineHeader = AnyView(mineHeader())
    }

    public var body: some View {
        placed
            .focusedSceneValue(\.projectsModel, model)
            .onAppear {
                model.load()
                if model.mode == .queries { model.loadQueriesIfStale() }
            }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled, NSApp.isActive else { continue }
                    model.refreshIfOlder(than: 45)
                }
            }
            .task(id: model.query.search) { await model.resolveDirectHit() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                guard (note.object as? NSWindow)?.isVisible == true else { return }
                model.refreshIfOlder(than: 20)
            }
            .sheet(isPresented: $model.showingNewItem, onDismiss: { newContainer = nil }) {
                WorkItemEditorSheet(model: model, mode: .create(container: newContainer ?? model.newItemContainer))
            }
            .sheet(item: $model.alikeDraft) { draft in
                WorkItemEditorSheet(model: model, mode: .draft(draft.value))
            }
            .sheet(item: $model.branchTarget) { item in
                CreateBranchSheet(model: model, item: item)
            }
            .confirmationDialog("Close this \(model.vocabulary.itemNoun.lowercased())?",
                                isPresented: Binding(get: { model.pendingClose != nil },
                                                     set: { if !$0 { model.pendingClose = nil } }),
                                presenting: model.pendingClose) { pending in
                Button(pending.reason.map { "Close as \($0.title)" } ?? "Close") {
                    model.close(pending.item, reason: pending.reason)
                }
            } message: { pending in
                Text(pending.item.title)
            }
            .confirmationDialog("Delete this \(model.vocabulary.itemNoun.lowercased())?",
                                isPresented: Binding(get: { model.deleteTarget != nil },
                                                     set: { if !$0 { model.deleteTarget = nil } }),
                                presenting: model.deleteTarget) { item in
                Button("Delete", role: .destructive) { Task { await model.delete(item) } }
            } message: { item in
                Text("\(item.title) will be removed.")
            }
    }

    /// The view switch and its controls sit in the window's toolbar at every
    /// placement, so the tab adds no row of its own; the placements differ
    /// only in whose search field filters the items.
    @ViewBuilder
    private var placed: some View {
        if controls.showsOwnSearch {
            pane
                .toolbar { controlsToolbar }
                .searchable(text: $model.query.search, placement: .toolbar, prompt: searchPrompt)
        } else {
            pane.toolbar { controlsToolbar }
        }
    }

    @ToolbarContentBuilder
    private var controlsToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            ProjectsControls(model: model, newContainer: $newContainer)
        }
    }

    private var searchPrompt: String { "Search \(model.vocabulary.itemNoun.lowercased())s or #id" }

    private var pane: some View {
        VStack(spacing: 0) {
            if model.showsHostChips {
                ProjectsHostBar(model: model)
                Divider()
            }
            ProjectsLoadErrorBar(model: model)
            ProjectsErrorBanner(message: $model.actionError)
            MoveFailureBanner(model: model)
            ProjectsMineStrip(model: model, header: mineHeader)
            DirectHitBanner(model: model)
            DetailSplitView(fraction: model.mode == .map ? $model.mapDetailFraction : $model.detailFraction, showsDetail: model.selectedItem != nil || model.revealing != nil,
                            minLeading: 360, minTrailing: 400, leadingIsSidebar: false) {
                Group {
                    switch model.mode {
                    case .board: WorkBoardView(model: model)
                    case .map: WorkMapView(model: model)
                    case .queries: WorkQueriesView(model: model)
                    case .mine, .recent, .all: WorkItemTable(model: model)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    ProjectsLoadFooter(isLoading: model.isLoading || model.isRunningQuery || model.loadProgress != nil, loadedAt: model.loadedAt,
                                       errors: model.readErrors,
                                       count: "\(model.visible.count.formatted()) \(model.vocabulary.itemNoun.lowercased())s",
                                       truncation: model.mode == .board ? model.boardTruncation : model.listTruncationNote,
                                       progress: model.loadProgress)
                }
            } trailing: {
                WorkItemDetailView(model: model)
            }
        }
        .modifier(WorkLightboxHost(model: model, isEnabled: !lightboxInWindow))
    }
}

// MARK: - Controls

/// The host chips, when the view reads more than one host: each with its
/// logo and how many items the open view has there, the same chips Pulls,
/// Commits and Pipelines lead with.
struct ProjectsHostBar: View {
    @ObservedObject var model: ProjectsModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(model.hosts, id: \.name) { host in
                DevFilterChip(title: host.kind?.chipTitle ?? host.name, count: model.itemCount(host: host.name),
                              tint: host.kind?.chipTint ?? .accentColor, host: host.kind,
                              isOn: model.hostFilter == host.name) { model.toggleHost(host.name) }
                    .help("Only \(host.name) items")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// The view switch, then what the open view needs, then Filters and New, as
/// one leading group: Mine, Queries, Recent and Board; the board's source on
/// Board; Sort Queries on Queries.
struct ProjectsControls: View {
    @ObservedObject var model: ProjectsModel
    @Binding var newContainer: String?
    @State private var showingFilters = false

    private var words: ProjectsVocabulary { model.vocabulary }

    var body: some View {
        WorkSegmentBar(selection: $model.mode, options: model.availableModes, title: \.rawValue,
                       accessibilityLabel: "View")
        if model.mode == .board { boardSource }
        if model.mode == .board, model.offersBoardGrouping { groupByMenu }
        if model.mode == .queries { sortMenu }
        filtersButton
        if model.query.isFiltered {
            Button {
                model.clearFilters()
            } label: {
                Label("Clear Filters", systemImage: "xmark.circle.fill")
                    .foregroundStyle(.yellow)
            }
            .help("Clear filters")
        }
        newMenu
    }

    /// A provider board's columns when there is one, or the items grouped.
    private var boardSource: some View {
        Menu {
            Picker("Board", selection: boardBinding) {
                ForEach(IssueGrouping.available(features: model.features), id: \.self) { grouping in
                    Text("By \(grouping.title(vocabulary: words))").tag(BoardSource.group(grouping))
                }
                if !model.visibleBoards.isEmpty {
                    Divider()
                    ForEach(model.visibleBoards) { board in
                        Text(board.title).tag(BoardSource.board(board.id))
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(boardTitle, systemImage: "rectangle.split.3x1")
        }
        .help(model.visibleBoards.isEmpty ? "No boards were found, so this groups the \(words.itemNoun.lowercased())s"
            : "Group the \(words.itemNoun.lowercased())s, or show a board's columns")
    }

    /// How a provider board lays out its cards: its columns, or a field.
    private var groupByMenu: some View {
        Menu {
            Picker("Group By", selection: groupBinding) {
                ForEach(model.boardGroupings) { grouping in
                    Text(grouping.title).tag(grouping.id)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Group By: \(model.boardGrouping.title)", systemImage: "square.3.layers.3d.down.right")
        }
        .help("Group the board's cards by column or by a field")
    }

    private var groupBinding: Binding<String> {
        Binding {
            model.boardGrouping.id
        } set: { id in
            if let grouping = model.boardGroupings.first(where: { $0.id == id }) { model.setBoardGrouping(grouping) }
        }
    }

    private var boardTitle: String {
        if let id = model.boardID, let board = model.boards.first(where: { $0.id == id }) { return board.title }
        return "By \(model.grouping.title(vocabulary: words))"
    }

    private var boardBinding: Binding<BoardSource> {
        Binding {
            model.boardID.map(BoardSource.board) ?? .group(model.grouping)
        } set: { source in
            switch source {
            case .group(let grouping):
                model.boardID = nil
                model.grouping = grouping
            case .board(let id):
                model.boardID = id
            }
        }
    }

    /// Orders the queries themselves, so sorting works while every query is
    /// collapsed.
    private var sortMenu: some View {
        Menu {
            QuerySortMenuItems(model: model)
        } label: {
            Label("Sort Queries", systemImage: "arrow.up.arrow.down")
        }
        .disabled(model.queries.isEmpty)
        .help("Sort queries")
    }

    private var filtersButton: some View {
        Button {
            showingFilters.toggle()
        } label: {
            Label("Filters", systemImage: model.query.isFiltered || model.query.state != .open
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help("Filters")
        .transientPopover(isPresented: $showingFilters, arrowEdge: .bottom) {
            ProjectsFilterPopover(model: model)
        }
    }

    @ViewBuilder
    private var newMenu: some View {
        if model.features.contains(.create) {
            Menu {
                let containers = model.configuration.containers
                if containers.count > 1 {
                    ForEach(containers, id: \.self) { container in
                        Button("\(words.itemNoun) in \(container)") { new(in: container) }
                    }
                } else {
                    Button(words.itemNoun) { new(in: nil) }
                }
            } label: {
                Label("New", systemImage: "plus")
            }
            .help("New \(words.itemNoun.lowercased()) (⌘N)")
        }
    }

    private func new(in container: String?) {
        newContainer = container
        model.showingNewItem = true
    }
}

/// The filters: which states show, then container, tag, person and plan, in
/// the provider's words, then the multi-value ones a provider with fields has.
struct ProjectsFilterPopover: View {
    @ObservedObject var model: ProjectsModel

    private var words: ProjectsVocabulary { model.vocabulary }

    var body: some View {
        Form {
            Picker("Show", selection: $model.query.state) {
                ForEach(IssueQuery.StateFilter.allCases, id: \.self) { Text(words.title(for: $0)).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker(words.container, selection: $model.chosenProject) {
                Text("All \(words.containerPlural)").tag(String?.none)
                Divider()
                ForEach(model.pickerProjects, id: \.self) { Text($0).tag(Optional($0)) }
            }
            if model.offersRollupPicker, let type = model.configuration.rollupType {
                Picker(type, selection: $model.query.rollup) {
                    Text("All \(type)s").tag(String?.none)
                    Divider()
                    ForEach(model.pickerRollups + [ProjectsModel.noRollup], id: \.self) { Text($0).tag(Optional($0)) }
                    if model.query.rollup == ProjectsModel.unknownRollup {
                        Text(ProjectsModel.unknownRollup).tag(Optional(ProjectsModel.unknownRollup))
                    }
                }
            }
            if model.features.contains(.tags) {
                Picker(words.tag, selection: $model.query.tag) {
                    Text("Any \(words.tag)").tag(String?.none)
                    Divider()
                    ForEach(model.knownTags, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            if model.features.contains(.fields) {
                multi("Type", options: model.knownKinds, selection: $model.query.kinds)
                multi("Priority", options: model.knownPriorities.map(String.init),
                      selection: priorityBinding)
                multi("Area", options: model.knownAreas, selection: $model.query.areas)
                multi(words.plan, options: model.knownPlans, selection: $model.query.iterations)
                multi(words.person, options: [IssueQuery.unassigned] + model.knownPeople, selection: $model.query.people,
                      title: { $0 == IssueQuery.unassigned ? "Unassigned" : $0 })
            } else {
                if model.features.contains(.people) {
                    Picker(words.person, selection: $model.query.person) {
                        Text("Anyone").tag(String?.none)
                        Text("Unassigned").tag(Optional(IssueQuery.unassigned))
                        Divider()
                        ForEach(model.knownPeople, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
                if model.features.contains(.plans) {
                    Picker(words.plan, selection: $model.query.plan) {
                        Text("Any \(words.plan)").tag(String?.none)
                        Text("No \(words.plan)").tag(Optional(IssueQuery.noPlan))
                        Divider()
                        ForEach(model.knownPlans, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
            }
            if model.mode == .mine {
                Picker("Tile", selection: $model.tile) {
                    Text("Everything").tag(WorkItemTile?.none)
                    Divider()
                    ForEach(WorkItemTile.allCases) { Text($0.title).tag(Optional($0)) }
                }
            }
            HStack {
                Spacer()
                Button("Clear Filters") { model.clearFilters() }
                    .disabled(!model.query.isFiltered)
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .frame(width: 320)
    }

    private var priorityBinding: Binding<Set<String>> {
        Binding(get: { Set(model.query.priorities.map(String.init)) },
                set: { model.query.priorities = Set($0.compactMap(Int.init)) })
    }

    private func multi(_ title: String, options: [String], selection: Binding<Set<String>>,
                       title name: @escaping (String) -> String = { $0 }) -> some View {
        LabeledContent(title) {
            Menu(selection.wrappedValue.isEmpty ? "Any" : "\(selection.wrappedValue.count) chosen") {
                ForEach(options, id: \.self) { option in
                    Toggle(name(option), isOn: Binding(get: { selection.wrappedValue.contains(option) }, set: { on in
                        if on { selection.wrappedValue.insert(option) } else { selection.wrappedValue.remove(option) }
                    }))
                }
                if !selection.wrappedValue.isEmpty {
                    Divider()
                    Button("Clear") { selection.wrappedValue = [] }
                }
            }
            .fixedSize()
        }
    }
}

/// Said when the list could not be read: the reason, and Retry, which signs in
/// through the app first when it has a way to.
struct ProjectsLoadErrorBar: View {
    @ObservedObject var model: ProjectsModel

    var body: some View {
        if model.isAwaitingSignIn {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for sign-in…").devFont(.callout)
                Spacer()
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.08))
            .overlay(alignment: .bottom) { Divider() }
        } else if model.items.isEmpty, !model.isLoading, let error = model.loadErrors.first {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).devFont(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                Button("Retry") { Task { await model.retry() } }
            }
            .padding(10)
            .background(Color.orange.opacity(0.12))
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}

/// The Sort Queries By choices and their direction.
struct QuerySortMenuItems: View {
    @ObservedObject var model: ProjectsModel

    var body: some View {
        Picker("Sort Queries By", selection: Binding(get: { model.queryOrder }, set: { model.setQueryOrder($0) })) {
            ForEach(WorkQueryOrder.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Picker("Direction", selection: $model.queryOrderAscending) {
            let order = model.queryOrder
            Text(order.directionTitle(ascending: order.defaultAscending)).tag(order.defaultAscending)
            Text(order.directionTitle(ascending: !order.defaultAscending)).tag(!order.defaultAscending)
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Button("Expand All Queries") { model.expandAllQueries() }
        Button("Collapse All Queries") { model.collapseAllQueries() }
    }
}

/// The view switch as capsule segments, the same control as the
/// Development tab's.
struct WorkSegmentBar<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Value]
    let title: KeyPath<Value, String>
    let accessibilityLabel: String

    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let isOn = selection == option
                let name = option[keyPath: title]
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { selection = option }
                } label: {
                    Text(name)
                        .appFont(fixed: 12, weight: isOn ? .semibold : .regular)
                        .foregroundStyle(isOn ? .primary : .secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 11)
                        .frame(height: 24)
                        .background {
                            if isOn {
                                Capsule().fill(.primary.opacity(0.15))
                                    .matchedGeometryEffect(id: "segment", in: space)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(name)
                .accessibilityLabel(name)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

enum BoardSource: Hashable {
    case group(IssueGrouping)
    case board(String)
}

/// Offers an item the search names by number that no list holds.
struct DirectHitBanner: View {
    @ObservedObject var model: ProjectsModel

    var body: some View {
        if let hit = model.directHit {
            Button {
                model.openDirectHit()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.right.circle.fill").foregroundStyle(.tint)
                    Text(model.provider.reference(for: hit)).devFont(.callout, weight: .semibold).monospacedDigit()
                    Text(hit.title).devFont(.callout).lineLimit(1)
                    Spacer()
                    Text(hit.stateName).devFont(.caption).foregroundStyle(.secondary)
                    Text("Not in the loaded list").devFont(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color.accentColor.opacity(0.08))
            .overlay(alignment: .bottom) { Divider() }
            .help("Open this \(model.vocabulary.itemNoun.lowercased())")
        }
    }
}

// MARK: - Table

/// An item's due date, in red once it has passed on an open item.
struct DueDateCell: View {
    let item: WorkItem

    var body: some View {
        if let due = item.dueDate {
            Text(due.formatted(date: .abbreviated, time: .omitted))
                .devFont(.body).monospacedDigit()
                .foregroundStyle(WorkDue.isOverdue(item) ? Color.red : Color.secondary)
                .help(WorkDue.isOverdue(item) ? "Overdue since \(due.formatted(date: .complete, time: .omitted))"
                                              : due.formatted(date: .complete, time: .omitted))
        }
    }
}

/// When an item counts as overdue: it is open and its due day has passed.
enum WorkDue {
    static func isOverdue(_ item: WorkItem, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard item.isOpen, let due = item.dueDate else { return false }
        return calendar.startOfDay(for: due) < calendar.startOfDay(for: now)
    }
}

struct WorkItemTable: View {
    @ObservedObject var model: ProjectsModel
    var emptyTitle: String?

    private var sortBinding: Binding<[KeyPathComparator<WorkItem>]> {
        Binding {
            [model.sort.comparator]
        } set: { order in
            if let first = order.first { model.sort = WorkItemSort(comparator: first) }
        }
    }

    var body: some View {
        GeometryReader { geo in
            if WorkListLayout.isCompact(geo.size.width) {
                WorkItemList(model: model) { emptyState }
            } else {
                VStack(spacing: 0) {
                    if model.offersProjectPicker || model.offersRollupPicker || model.offersHierarchy {
                        HStack(spacing: 14) {
                            ListFilterPickers(model: model)
                            Spacer(minLength: 0)
                            ListStyleToggle(model: model)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        Divider()
                    }
                    table
                }
            }
        }
    }

    @ViewBuilder
    private var table: some View {
        let outline = model.listRows
        let rows = outline.map(\.item)
        let places = model.showsHierarchy ? Dictionary(uniqueKeysWithValues: outline.map { ($0.id, $0) }) : [:]
        Table(of: WorkItem.self, selection: Binding(get: { model.selectedItemID }, set: model.selectRow), sortOrder: sortBinding,
              columnCustomization: $model.columnCustomization) {
            // A column builder takes ten columns at most, so they come in two
            // groups. Right-clicking the header shows or hides any of them.
            leadingColumns(places)
            trailingColumns
        } rows: {
            ForEach(rows) { item in
                TableRow(item)
                    .draggable(WorkCardDrag(boardKey: "table", cardID: item.id, columnKey: nil, title: item.title,
                                            url: item.url, agentText: model.agentContext(item).text))
            }
        }
        .outlineKeys(model)
        .contextMenu(forSelectionType: WorkItem.ID.self) { ids in
            if let item = rows.first(where: { ids.contains($0.id) }) {
                WorkItemMenuItems(model: model, item: item)
            }
        } primaryAction: { ids in
            if let item = rows.first(where: { ids.contains($0.id) }) { model.presentLightbox(item.id) }
        }
        .onCopyCommand {
            guard let item = model.selectedItem else { return [] }
            return [NSItemProvider(object: "\(model.provider.reference(for: item)) \(item.title)\n\(item.url)" as NSString)]
        }
        .overlay {
            if rows.isEmpty { emptyState }
        }
    }

    private var words: ProjectsVocabulary { model.vocabulary }

    @TableColumnBuilder<WorkItem, KeyPathComparator<WorkItem>>
    private func leadingColumns(_ places: [WorkItem.ID: WorkOutline.Row]) -> some TableColumnContent<WorkItem, KeyPathComparator<WorkItem>> {
            TableColumn("Title", value: \.title) { item in
                CopyTitleCell(model: model, item: item, place: places[item.id])
            }
            .width(min: 220, ideal: 420)
            .customizationID("title")
            TableColumn("ID", value: \.number) { item in
                Text(verbatim: "\(item.number)").devFont(.body).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 40, ideal: 56)
            .defaultVisibility(.hidden)
            .customizationID("number")
            TableColumn(words.state, value: \.stateName) { item in
                WorkStateLabel(item: item).devFont(.body).foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 100)
            .customizationID("state")
            TableColumn(words.tag + "s", value: \.sortTags) { item in
                HStack(spacing: 4) { ForEach(item.tags.prefix(2)) { TagChip(tag: $0) } }
                    .help(item.tags.map(\.name).joined(separator: ", "))
            }
            .width(min: 60, ideal: 150)
            .customizationID("tags")
            TableColumn(words.person, value: \.sortPeople) { item in
                Text(item.people.map(\.display).joined(separator: ", ")).devFont(.body).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 80, ideal: 140)
            .customizationID("people")
            TableColumn("Changed", value: \.sortUpdated) { item in
                Text(WorkTime.relative(item.updatedAt)).devFont(.body).foregroundStyle(.secondary)
                    .help(item.updatedAt?.formatted(date: .complete, time: .shortened) ?? "")
            }
            .width(min: 60, ideal: 90)
            .customizationID("updated")
    }

    @TableColumnBuilder<WorkItem, KeyPathComparator<WorkItem>>
    private var trailingColumns: some TableColumnContent<WorkItem, KeyPathComparator<WorkItem>> {
            TableColumn("Priority", value: \.sortPriority) { item in
                Text(item.priority.map(String.init) ?? "").devFont(.body).monospacedDigit().foregroundStyle(.secondary)
            }
            .width(min: 40, ideal: 56)
            .defaultVisibility(model.features.contains(.fields) ? .automatic : .hidden)
            .customizationID("priority")
            TableColumn("Area", value: \.sortArea) { item in
                Text(item.area.map { $0.split(separator: "\\").last.map(String.init) ?? $0 } ?? "")
                    .devFont(.body).foregroundStyle(.secondary).lineLimit(1).help(item.area ?? "")
            }
            .width(min: 70, ideal: 110)
            .defaultVisibility(model.features.contains(.fields) ? .automatic : .hidden)
            .customizationID("area")
            TableColumn(words.container, value: \.container) { item in
                Text(item.container).devFont(.body).foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 120)
            .defaultVisibility(.hidden)
            .customizationID("container")
            TableColumn(words.plan, value: \.sortPlan) { item in
                Text(item.plan?.title ?? "").devFont(.body).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 80, ideal: 120)
            .defaultVisibility(.hidden)
            .customizationID("plan")
            TableColumn("Due", value: \.sortDue) { item in
                DueDateCell(item: item)
            }
            .width(min: 70, ideal: 100)
            .defaultVisibility(model.features.contains(.fields) ? .automatic : .hidden)
            .customizationID("due")
    }

    /// Every column's customization id, in the table's order. Hidden and
    /// shown columns are saved under these.
    static let columnIDs = ["title", "number", "state", "tags", "people", "updated",
                            "priority", "area", "container", "plan", "due"]

    @ViewBuilder
    private var emptyState: some View {
        let noun = model.vocabulary.itemNoun
        if model.isLoading {
            ProgressView("Reading \(noun.lowercased())s…")
        } else if model.mode == .mine && model.currentPeople.isEmpty {
            ContentUnavailableView("Not Signed In", systemImage: "person.crop.circle.badge.questionmark",
                                   description: Text("Mine needs to know who you are on \(model.vocabulary.siteName)."))
        } else {
            ContentUnavailableView(emptyTitle ?? "No \(noun)s", systemImage: "list.bullet.rectangle",
                                   description: Text(model.query.isFiltered ? "Nothing matches the filters."
                                       : "Nothing here in this state."))
        }
    }
}

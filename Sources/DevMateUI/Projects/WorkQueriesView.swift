import AppKit
import DevMateCore
import SwiftUI

/// The Queries view: every saved query with its results, like a query
/// results grid. Queries are grouped by container under a header with their
/// count; each opens in place to rows indented by their tree, and the search
/// and filters narrow the rows where they are.
struct WorkQueriesView: View {
    @ObservedObject var model: ProjectsModel
    @State private var dragBase: Double?
    @FocusState private var focused: Bool

    private var words: ProjectsVocabulary { model.vocabulary }

    var body: some View {
        let sections = model.querySections
        Group {
            if model.queries.isEmpty && model.isLoadingQueries && model.queriesLoadedAt == nil {
                ProgressView("Reading saved queries…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sections.isEmpty {
                emptyState
            } else {
                GeometryReader { geo in
                    let compact = WorkListLayout.isCompact(geo.size.width)
                    VStack(spacing: 0) {
                        if compact {
                            compactHeader
                        } else {
                            if model.offersContainerPicker || model.offersRollupPicker {
                                HStack(spacing: 14) {
                                    ListFilterPickers(model: model)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 16).padding(.vertical, 5)
                                Divider()
                            }
                            columnHeader
                        }
                        Divider()
                        list(sections, compact: compact)
                    }
                }
            }
        }
        .onAppear { if model.queriesLoadedAt == nil && !model.isLoadingQueries { model.loadQueries() } }
    }

    @ViewBuilder
    private var emptyState: some View {
        if let error = model.queriesLoadError {
            ContentUnavailableView {
                Label("Couldn't Read Saved Queries", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { model.loadQueries() }.buttonStyle(.borderedProminent)
            }
        } else if !model.queries.isEmpty {
            ContentUnavailableView("No Matches", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("No query has a \(words.itemNoun.lowercased()) that matches the search and filters."))
        } else {
            ContentUnavailableView {
                Label("No Saved Queries", systemImage: "rectangle.stack.badge.questionmark")
            } description: {
                Text("No saved queries were found on \(words.siteName).")
            } actions: {
                Button("Reload") { model.loadQueries() }
            }
        }
    }

    // MARK: List

    private func list(_ sections: [WorkQuerySection], compact: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.entries) { entry in
                                querySection(entry, compact: compact)
                            }
                        } header: {
                            sectionHeader(section)
                        }
                    }
                }
                .padding(.bottom, 12)
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { moveSelection(by: -1, proxy: proxy); return .handled }
            .onKeyPress(.downArrow) { moveSelection(by: 1, proxy: proxy); return .handled }
            .onKeyPress(.return) {
                guard let id = model.selectedItemID else { return .ignored }
                model.presentLightbox(id)
                return .handled
            }
            .onCopyCommand {
                guard let item = model.selectedItem else { return [] }
                return [NSItemProvider(object: "\(model.provider.reference(for: item)) \(item.title)\n\(item.url)" as NSString)]
            }
        }
    }

    private func moveSelection(by offset: Int, proxy: ScrollViewProxy) {
        let list = model.visibleQueryItems
        guard !list.isEmpty else { return }
        guard let current = model.selectedItemID, let index = list.firstIndex(where: { $0.id == current }) else {
            model.selectedItemID = list.first?.id
            return
        }
        let next = list[min(max(index + offset, 0), list.count - 1)].id
        model.selectedItemID = next
        proxy.scrollTo(next)
    }

    private func sectionHeader(_ section: WorkQuerySection) -> some View {
        HStack(spacing: 8) {
            Text(section.title).devFont(.headline)
            Text("\(section.entries.count) \(section.entries.count == 1 ? "query" : "queries")")
                .devFont(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func querySection(_ entry: WorkQueryEntry, compact: Bool) -> some View {
        let open = model.expandedQueryIDs.contains(entry.id)
        VStack(alignment: .leading, spacing: 0) {
            queryHeader(entry, open: open)
            if open {
                if let error = model.queryErrors[entry.id] {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .devFont(.caption).foregroundStyle(.orange)
                        .padding(.leading, 44).padding(.vertical, 6)
                } else if !entry.isLoaded {
                    ProgressView().controlSize(.small).padding(.leading, 44).padding(.vertical, 6)
                } else if entry.rows.isEmpty {
                    Text("No \(words.itemNoun.lowercased())s").devFont(.caption).foregroundStyle(.secondary)
                        .padding(.leading, 44).padding(.vertical, 6)
                } else {
                    ForEach(model.displayRows(entry.rows)) { row in
                        WorkQueryRowView(model: model, row: row, isSelected: model.selectedItemID == row.id,
                                         flattened: model.queryRowSort != nil, compact: compact)
                            .id(row.id)
                    }
                    if entry.truncated {
                        Text("Showing the first \(entry.totalCount). Open the query on \(words.siteName) for the rest.")
                            .devFont(.caption).foregroundStyle(.secondary)
                            .padding(.leading, 44).padding(.vertical, 6)
                    }
                }
            }
            Divider()
        }
    }

    private func queryHeader(_ entry: WorkQueryEntry, open: Bool) -> some View {
        let query = entry.query
        return HStack(spacing: 8) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .appFont(fixed: 11, weight: .semibold)
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            Image(systemName: Self.symbol(for: query.kind))
                .foregroundStyle(Color.accentColor)
                .help(Self.kindTitle(query.kind))
                .accessibilityLabel(Self.kindTitle(query.kind))
            Text(query.title).devFont(.body, weight: .semibold).lineLimit(1)
            if let folder = query.folder, !folder.isEmpty {
                Label(folder, systemImage: "folder")
                    .devFont(.caption)
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(entry.isLoaded ? "\(entry.rows.count)" : "…")
                .devFont(.caption)
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(entry.rows.count) \(words.itemNoun.lowercased())s")
            if model.queryErrors[entry.id] != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help(model.queryErrors[entry.id] ?? "")
            }
            Spacer()
            if let url = query.url {
                Button {
                    WorkLinks.open(url)
                } label: {
                    Label("Open Query in Browser", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .help("Open the query on \(words.siteName)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.03))
        .contentShape(Rectangle())
        .onTapGesture {
            model.toggleQuery(entry.id)
            model.selectedQueryID = entry.id
        }
        .contextMenu {
            Button(open ? "Collapse" : "Expand") { model.toggleQuery(entry.id) }
            Button("Expand All Queries") { model.expandAllQueries() }
            Button("Collapse All Queries") { model.collapseAllQueries() }
            if let url = query.url {
                Divider()
                Button("Open in Browser") { WorkLinks.open(url) }
                Button("Copy Link") { WorkLinks.copy(url, url: url) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(open ? "expanded" : "collapsed")
        .accessibilityAction { model.toggleQuery(entry.id) }
    }

    static func symbol(for kind: WorkQueryKind) -> String {
        switch kind {
        case .flat: return "tablecells"
        case .tree: return "list.bullet.indent"
        case .oneHop: return "arrow.triangle.branch"
        }
    }

    static func kindTitle(_ kind: WorkQueryKind) -> String {
        switch kind {
        case .flat: return "Flat list"
        case .tree: return "Tree"
        case .oneHop: return "Direct links"
        }
    }

    // MARK: Column header

    private var columnHeader: some View {
        HStack(spacing: 8) {
            headerCell(.id).frame(width: model.queryWidth(.id), alignment: .trailing)
            resizeHandle(.id)
            headerCell(.title).frame(maxWidth: .infinity, alignment: .leading)
            headerCell(.state).frame(width: model.queryWidth(.state), alignment: .leading)
            resizeHandle(.state)
            headerCell(.tags).frame(width: model.queryWidth(.tags), alignment: .leading)
            resizeHandle(.tags)
            headerCell(.people).frame(width: model.queryWidth(.people), alignment: .leading)
            resizeHandle(.people)
            headerCell(.changed).frame(width: model.queryWidth(.changed), alignment: .trailing)
            resizeHandle(.changed)
            Color.clear.frame(width: WorkQueryRowView.actionsWidth, height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
        .background(.bar)
    }

    /// The column titles as a menu, where the rows have no columns.
    private var compactHeader: some View {
        HStack(spacing: 14) {
            Menu {
                Picker("Sort Rows By", selection: Binding(get: { model.queryRowSort?.column }, set: { column in
                    model.queryRowSort = column.map { WorkQueryRowSort(column: $0, ascending: model.queryRowSort?.ascending ?? true) }
                })) {
                    Text("Query Order").tag(WorkQueryColumn?.none)
                    ForEach([WorkQueryColumn.id, .title, .state, .tags, .people, .changed], id: \.self) {
                        Text(headerTitle($0)).tag(Optional($0))
                    }
                }
                .pickerStyle(.inline)
                Picker("Order", selection: Binding(get: { model.queryRowSort?.ascending ?? true }, set: { ascending in
                    if let sort = model.queryRowSort { model.queryRowSort = WorkQueryRowSort(column: sort.column, ascending: ascending) }
                })) {
                    Text("Ascending").tag(true)
                    Text("Descending").tag(false)
                }
                .pickerStyle(.inline)
                .disabled(model.queryRowSort == nil)
            } label: {
                Label(model.queryRowSort.map { headerTitle($0.column) } ?? "Query Order",
                      systemImage: model.queryRowSort.map { $0.ascending ? "arrow.up" : "arrow.down" } ?? "arrow.up.arrow.down")
                    .labelStyle(.titleAndIcon)
            }
            .menuStyle(.borderlessButton).fixedSize().devFont(.caption)
            .help("Sort the rows in each query")
            ListFilterPickers(model: model)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 5)
        .background(.bar)
    }

    private func headerTitle(_ column: WorkQueryColumn) -> String {
        switch column {
        case .id: return "ID"
        case .title: return "Title"
        case .state: return words.state
        case .tags: return words.tag + "s"
        case .people: return words.person
        case .changed: return "Changed"
        }
    }

    private func headerCell(_ column: WorkQueryColumn) -> some View {
        let sort = model.queryRowSort
        let title = headerTitle(column)
        return Button {
            model.cycleQuerySort(column)
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .devFont(.caption, weight: .semibold)
                    .foregroundStyle(sort?.column == column ? .primary : .secondary)
                if let sort, sort.column == column {
                    Image(systemName: sort.ascending ? "chevron.up" : "chevron.down")
                        .appFont(fixed: 8, weight: .bold)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help("Sort by \(title). A third click returns to the query's own order")
        .accessibilityValue(sort?.column == column ? (sort?.ascending == true ? "ascending" : "descending") : "")
    }

    /// A slim divider to the right of a fixed-width column that drags to
    /// resize it.
    private func resizeHandle(_ column: WorkQueryColumn) -> some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.25))
            .frame(width: 1, height: 14)
            .padding(.horizontal, 2)
            .contentShape(Rectangle().inset(by: -3))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let base = dragBase ?? model.queryWidth(column)
                        dragBase = base
                        model.setQueryWidth(column, to: base + value.translation.width)
                    }
                    .onEnded { _ in dragBase = nil }
            )
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .accessibilityHidden(true)
    }
}

/// One result row: ID, the type icon and title indented by tree depth, state,
/// tags, the person it is assigned to and when it changed, then Open and Open
/// in Browser.
struct WorkQueryRowView: View {
    @ObservedObject var model: ProjectsModel
    let row: WorkQueryRow
    let isSelected: Bool
    var flattened = false
    /// Two lines in place of columns.
    var compact = false

    static let actionsWidth: CGFloat = 46

    private var item: WorkItem { row.item }

    var body: some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, compact ? 1 : 5)
            .background(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.presentLightbox(item.id) }
            .simultaneousGesture(TapGesture().onEnded { model.selectedItemID = item.id })
            .contextMenu { WorkItemMenuItems(model: model, item: item) }
            .draggable(WorkCardDrag(boardKey: "table", cardID: item.id, columnKey: nil, title: item.title, url: item.url))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction(named: "Open") { model.presentLightbox(item.id) }
    }

    @ViewBuilder
    private var content: some View {
        if compact {
            WorkItemRow(model: model, item: item, depth: flattened ? 0 : row.depth, showsParent: flattened || row.depth == 0)
        } else {
            columns
        }
    }

    private var columns: some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(item.number)")
                .devFont(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: model.queryWidth(.id), alignment: .trailing)
            gap
            HStack(spacing: 6) {
                Color.clear.frame(width: flattened ? 0 : CGFloat(row.depth) * 18, height: 1)
                WorkItemIcon(item: item).appFont(fixed: 12)
                Text(item.title).devFont(.body).lineLimit(1).foregroundStyle(.primary).help(item.title)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            WorkStateLabel(item: item)
                .devFont(.caption)
                .foregroundStyle(.secondary)
                .frame(width: model.queryWidth(.state), alignment: .leading)
            gap
            HStack(spacing: 4) {
                ForEach(item.tags.prefix(2)) { TagChip(tag: $0) }
            }
            .frame(width: model.queryWidth(.tags), alignment: .leading)
            .clipped()
            .help(item.tags.map(\.name).joined(separator: ", "))
            gap
            Text(item.people.first?.display ?? "")
                .devFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: model.queryWidth(.people), alignment: .leading)
            gap
            Text(WorkTime.relative(item.updatedAt))
                .devFont(.caption)
                .foregroundStyle(.secondary)
                .frame(width: model.queryWidth(.changed), alignment: .trailing)
                .help(item.updatedAt?.formatted(date: .complete, time: .shortened) ?? "")
            gap
            HStack(spacing: 10) {
                Button {
                    model.presentLightbox(item.id)
                } label: {
                    Label("Open", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .help("Open this \(model.vocabulary.itemNoun.lowercased()) over the list")
                Button {
                    WorkLinks.open(item.url)
                } label: {
                    Label("Open in Browser", systemImage: "safari")
                }
                .help("Open on \(model.vocabulary.siteName)")
            }
            .buttonStyle(.plain)
            .labelStyle(.iconOnly)
            .foregroundStyle(.secondary)
            .frame(width: Self.actionsWidth)
        }
    }

    /// Matches the header's resize handle, so rows line up with the header.
    private var gap: some View { Color.clear.frame(width: 5, height: 1) }
}

import DevMateCore
import SwiftUI

/// One item in full: its body as Markdown, comments, tags, people, plan and
/// linked pull requests, with every change its provider declares. This is
/// the narrow pane beside the list; `WorkItemLightboxDetail` is the wide one.
struct WorkItemDetailView: View {
    @ObservedObject var model: ProjectsModel

    private var words: ProjectsVocabulary { model.vocabulary }

    var body: some View {
        if let item = model.selectedFullItem {
            let parts = WorkItemParts(model: model, item: item, links: model.links,
                                      isFull: model.detail?.id == item.id, isLoading: model.isLoadingDetail,
                                      error: model.detailError)
            VStack(alignment: .leading, spacing: 0) {
                header(item, parts: parts)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        parts.metadataGrid
                        parts.errorLine
                        Divider()
                        if !parts.isFull && parts.isLoading {
                            ProgressView("Reading the \(words.itemNoun.lowercased())…").frame(maxWidth: .infinity)
                        } else {
                            WorkMarkdown(content: item.body ?? "", provider: model.provider)
                            parts.comments
                            if model.features.contains(.comment) { CommentComposer(model: model, item: item) }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            ContentUnavailableView("No \(words.itemNoun) Selected", systemImage: "list.bullet.rectangle",
                                   description: Text("Choose one in the list."))
        }
    }

    private func header(_ item: WorkItem, parts: WorkItemParts) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                WorkStateIcon(item: item)
                Text(item.title).devFont(.title3, weight: .semibold).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if model.isWorking || model.isLoadingDetail { ProgressView().controlSize(.small) }
            }
            Text(parts.subtitle).devFont(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                parts.laneButton
                parts.editButton
                parts.closeControl
                Spacer(minLength: 0)
                DevAgentButton(context: model.agentContext(item), send: model.onSendToAgent)
                Button {
                    model.openLightbox(item.id)
                } label: {
                    Label("Open in Lightbox", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .labelStyle(.iconOnly)
                .help("Open this \(words.itemNoun.lowercased()) over the list (Return)")
                Button {
                    WorkLinks.open(item.url)
                } label: {
                    Label("Open in Browser", systemImage: "safari")
                }
                .labelStyle(.iconOnly)
                .help("Open on \(words.siteName) (⇧⌘O)")
                Button {
                    model.selectedItemID = nil
                } label: {
                    Label("Close Detail", systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .help("Hide the detail")
            }
            .controlSize(.small)
            .disabled(model.isWorking)
        }
        .padding(12)
    }
}

/// The pieces of an item's detail, shared by the pane beside the list and
/// the lightbox, so both offer the same changes.
@MainActor
struct WorkItemParts {
    let model: ProjectsModel
    let item: WorkItem
    let links: [WorkLink]
    /// True once the item's body and comments have been read.
    let isFull: Bool
    let isLoading: Bool
    let error: String?

    private var words: ProjectsVocabulary { model.vocabulary }
    private var features: ProjectFeatures { model.features }

    var subtitle: String {
        var parts = ["\(item.container) #\(item.number)"]
        if let kind = item.kind { parts.append(kind) }
        if let author = item.author { parts.append("opened by \(author.display)") }
        if let created = item.createdAt { parts.append(created.formatted(date: .abbreviated, time: .omitted)) }
        if !item.isOpen, let closed = item.closedAt { parts.append("closed \(WorkTime.relative(closed))") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    var errorLine: some View {
        if let error {
            Label(error, systemImage: "exclamationmark.triangle").devFont(.callout).foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    var laneButton: some View {
        if model.canOpenLane(on: item) {
            Button {
                model.openLane(on: item)
            } label: {
                Label("Open Lane on This \(words.itemNoun)", systemImage: "terminal")
            }
            .help("Start a lane in \(item.container) with this \(words.itemNoun.lowercased()) pasted as its prompt. Read it, then press Return (⌘L)")
        }
    }

    @ViewBuilder
    var editButton: some View {
        if features.contains(.edit) {
            Button("Edit…") { model.editingItem = true }
                .disabled(!isFull)
                .help("Edit the title and description (⌘E)")
        }
    }

    @ViewBuilder
    var closeControl: some View {
        if features.contains(.closeReopen) {
            if !item.isOpen {
                Button("Reopen") { model.reopen(item) }
            } else if model.provider.closeReasons(for: item).isEmpty {
                Button("Close") { model.close(item, reason: nil) }
            } else {
                Menu("Close") {
                    ForEach(model.provider.closeReasons(for: item)) { reason in
                        Button("Close as \(reason.title)") { model.close(item, reason: reason) }
                    }
                }
                .fixedSize()
            }
        }
    }

    // MARK: Metadata

    private var known: WorkMetadata { model.metadata[item.container] ?? WorkMetadata() }

    /// Labels beside values, for the narrow pane.
    var metadataGrid: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                rowTitle(words.state)
                HStack(spacing: 6) {
                    WorkStateIcon(item: item)
                    Text(item.stateName).devFont(.body)
                }
            }
            if features.contains(.tags) { GridRow { rowTitle(words.tag + "s"); tagsValue } }
            if features.contains(.people) { GridRow { rowTitle(words.person); peopleValue } }
            if features.contains(.plans) { GridRow { rowTitle(words.plan); planValue } }
            if features.contains(.linkedPullRequests) { GridRow { rowTitle("Pull Requests"); linksValue } }
        }
        .disabled(model.isWorking)
    }

    /// Labels above values, for the lightbox's narrow fields column.
    var metadataStacked: some View {
        VStack(alignment: .leading, spacing: 14) {
            field(words.state) {
                HStack(spacing: 6) {
                    WorkStateIcon(item: item)
                    Text(item.stateName).devFont(.body)
                }
            }
            if let kind = item.kind { field("Type") { Text(kind).devFont(.body) } }
            if features.contains(.tags) { field(words.tag + "s") { tagsValue } }
            if features.contains(.people) { field(words.person) { peopleValue } }
            if features.contains(.plans) { field(words.plan) { planValue } }
            if features.contains(.linkedPullRequests) { field("Pull Requests") { linksValue } }
            Divider()
            field("Dates") {
                VStack(alignment: .leading, spacing: 4) {
                    if let created = item.createdAt {
                        dateLine("Created", created, by: item.author?.display)
                    }
                    if let updated = item.updatedAt { dateLine("Updated", updated, by: nil) }
                    if let closed = item.closedAt, !item.isOpen { dateLine("Closed", closed, by: nil) }
                }
            }
        }
        .disabled(model.isWorking)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).devFont(.caption, weight: .semibold).foregroundStyle(.secondary)
            content()
        }
    }

    private func dateLine(_ label: String, _ date: Date, by person: String?) -> some View {
        Text("\(label) \(WorkTime.relative(date))\(person.map { " by \($0)" } ?? "")")
            .devFont(.callout)
            .foregroundStyle(.secondary)
            .help(date.formatted(date: .complete, time: .shortened))
    }

    private func rowTitle(_ text: String) -> some View {
        Text(text).devFont(.callout).foregroundStyle(.secondary)
    }

    private var tagsValue: some View {
        HStack(spacing: 6) {
            TagFlow(tags: item.tags)
            Menu {
                ForEach(known.tags) { tag in
                    Toggle(tag.name, isOn: Binding(get: { item.tags.contains { $0.name == tag.name } },
                                                   set: { _ in model.toggleTag(tag.name, on: item) }))
                }
                if known.tags.isEmpty { Text("No \(words.tag.lowercased())s in \(item.container)") }
            } label: {
                Label("Edit \(words.tag)s", systemImage: "tag")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Add or remove \(words.tag.lowercased())s")
        }
    }

    private var peopleValue: some View {
        HStack(spacing: 6) {
            Text(item.people.isEmpty ? "No one" : item.people.map(\.display).joined(separator: ", "))
                .devFont(.body).foregroundStyle(item.people.isEmpty ? .secondary : .primary)
            Menu {
                ForEach(known.people) { person in
                    Toggle(person.display, isOn: Binding(get: { item.people.contains { $0.id == person.id } },
                                                         set: { _ in model.togglePerson(person.id, on: item) }))
                }
                if known.people.isEmpty { Text("No one can be assigned") }
            } label: {
                Label("Assign", systemImage: "person.badge.plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Assign or unassign people")
        }
    }

    private var planValue: some View {
        Picker(words.plan, selection: Binding(get: { item.plan?.id }, set: { model.setPlan($0, on: item) })) {
            Text("None").tag(String?.none)
            if let current = item.plan, !known.plans.contains(where: { $0.id == current.id }) {
                Text(current.title).tag(Optional(current.id))
            }
            ForEach(known.plans) { Text($0.title).tag(Optional($0.id)) }
        }
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder
    private var linksValue: some View {
        if links.isEmpty {
            Text("None linked").devFont(.body).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(links) { link in
                    Button {
                        WorkLinks.open(link.url)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.pull")
                                .foregroundStyle(link.state == "MERGED" ? .purple : link.state == "OPEN" ? .green : .secondary)
                            Text("\(link.container) #\(link.number) \(link.title)").devFont(.body).lineLimit(1)
                            Text(link.state.capitalized + (link.closesItem ? ", closes" : ""))
                                .devFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.link)
                    .help(link.url)
                }
            }
        }
    }

    // MARK: Comments

    @ViewBuilder
    var comments: some View {
        let list = item.comments ?? []
        if !list.isEmpty {
            Text("\(list.count) Comment\(list.count == 1 ? "" : "s")").devFont(.headline)
            ForEach(list) { comment in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(comment.author?.display ?? "unknown").devFont(.callout, weight: .semibold)
                        Text(WorkTime.relative(comment.createdAt)).devFont(.caption).foregroundStyle(.secondary)
                            .help(comment.createdAt?.formatted() ?? "")
                        Spacer()
                        if let url = comment.url {
                            Button("Copy Link") { WorkLinks.copy(url, url: url) }
                                .buttonStyle(.link).devFont(.caption)
                        }
                    }
                    WorkMarkdown(content: comment.body, provider: model.provider)
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            }
        }
    }
}

/// The comment box. Each item keeps its own draft, and a draft is cleared only
/// once it has posted.
struct CommentComposer: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem

    private var draft: Binding<String> {
        Binding(get: { model.commentDraft(for: item.id) }, set: { model.setCommentDraft($0, for: item.id) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Add a Comment").devFont(.headline)
            TextEditor(text: draft)
                .devFont(.body)
                .frame(minHeight: 80)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                .accessibilityLabel("Comment")
            HStack {
                Text("Markdown. ⌘Return comments.").devFont(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Comment") {
                    Task { await model.postComment(on: item) }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isWorking)
            }
        }
    }
}

/// Tags that wrap onto more lines when there are many.
struct TagFlow: View {
    let tags: [WorkTag]

    var body: some View {
        if tags.isEmpty {
            Text("None").devFont(.body).foregroundStyle(.secondary)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { ForEach(tags) { TagChip(tag: $0) } }
                VStack(alignment: .leading, spacing: 4) { ForEach(tags) { TagChip(tag: $0) } }
            }
        }
    }
}

// MARK: - New and edit

/// A sheet for a new item or for editing an item's title and body. It stays
/// open with the text intact when the provider refuses.
struct WorkItemEditorSheet: View {
    enum Mode {
        case create(container: String)
        /// A new item filled in from a draft, such as a copy of another.
        case draft(WorkItemDraft)
        case edit(WorkItem)
    }

    @ObservedObject var model: ProjectsModel
    let mode: Mode
    @Environment(\.dismiss) private var dismiss

    @State private var container = ""
    @State private var title = ""
    @State private var bodyText = ""
    @State private var tags: Set<String> = []
    @State private var people: Set<String> = []
    @State private var plan: String?
    @State private var kind: String?
    @State private var priority: Int?
    @State private var area: String?
    @State private var boardID: String?
    @State private var status: String?
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var titleFocused: Bool

    private var isCreate: Bool { if case .edit = mode { return false } else { return true } }
    private var words: ProjectsVocabulary { model.vocabulary }

    var body: some View {
        let known = model.metadata[container] ?? WorkMetadata()
        VStack(alignment: .leading, spacing: 12) {
            Text(isCreate ? "New \(words.itemNoun)" : "Edit \(words.itemNoun)").devFont(.title3, weight: .semibold)
            Form {
                if isCreate {
                    Picker(words.container, selection: $container) {
                        ForEach(model.configuration.containers, id: \.self) { Text($0).tag($0) }
                    }
                }
                TextField("Title", text: $title)
                    .focused($titleFocused)
                LabeledContent("Description") {
                    TextEditor(text: $bodyText)
                        .devFont(.body)
                        .frame(minHeight: 180)
                        .accessibilityLabel("Description")
                }
                if isCreate { createFields(known) }
            }
            .formStyle(.grouped)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").devFont(.callout).foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isCreate ? "Create \(words.itemNoun)" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || saving)
            }
        }
        .padding(18)
        .frame(width: 560)
        .onAppear {
            switch mode {
            case .create(let initial):
                container = initial
            case .draft(let draft):
                container = draft.container
                title = draft.title
                bodyText = draft.body
                tags = Set(draft.tags)
                people = Set(draft.people)
                plan = draft.plan
                kind = draft.kind
                priority = draft.priority
                area = draft.area
            case .edit(let item):
                container = item.container
                title = item.title
                bodyText = item.body ?? ""
            }
            model.loadMetadata(container)
            titleFocused = true
        }
        .onChange(of: container) { old, new in
            guard !old.isEmpty else { return }
            tags = []
            people = []
            plan = nil
            kind = nil
            area = nil
            model.loadMetadata(new)
        }
    }

    @ViewBuilder
    private func createFields(_ known: WorkMetadata) -> some View {
        if model.features.contains(.tags) {
            LabeledContent(words.tag + "s") {
                Menu(tags.isEmpty ? "None" : tags.sorted().joined(separator: ", ")) {
                    ForEach(known.tags) { tag in
                        Toggle(tag.name, isOn: Binding(get: { tags.contains(tag.name) }, set: { on in
                            if on { tags.insert(tag.name) } else { tags.remove(tag.name) }
                        }))
                    }
                }
                .fixedSize()
            }
        }
        if model.features.contains(.people) {
            LabeledContent(words.person + "s") {
                Menu(people.isEmpty ? "No one" : people.sorted().joined(separator: ", ")) {
                    ForEach(known.people) { person in
                        Toggle(person.id, isOn: Binding(get: { people.contains(person.id) }, set: { on in
                            if on { people.insert(person.id) } else { people.remove(person.id) }
                        }))
                    }
                }
                .fixedSize()
            }
        }
        if model.features.contains(.plans) {
            Picker(words.plan, selection: $plan) {
                Text("None").tag(String?.none)
                ForEach(known.plans) { Text($0.title).tag(Optional($0.id)) }
            }
        }
        if model.features.contains(.boards), !model.boards.isEmpty {
            Picker("Board", selection: $boardID) {
                Text("None").tag(String?.none)
                ForEach(model.visibleBoards) { Text($0.title).tag(Optional($0.id)) }
            }
            .onChange(of: boardID) { _, new in
                status = nil
                if let new { model.loadBoard(new) }
            }
            let columns = model.boardColumnNames(boardID)
            if !columns.isEmpty {
                Picker("Status", selection: $status) {
                    Text("Default").tag(String?.none)
                    ForEach(columns, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
        }
        if model.features.contains(.fields) {
            let limited = model.boardKinds(boardID)
            let kinds = limited.isEmpty ? known.kinds : known.kinds.filter(limited.contains)
            if !kinds.isEmpty {
                Picker("Type", selection: $kind) {
                    Text("Default").tag(String?.none)
                    ForEach(kinds, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            Picker("Priority", selection: $priority) {
                Text("None").tag(Int?.none)
                ForEach(known.priorities, id: \.self) { Text("\($0)").tag(Optional($0)) }
            }
            if !known.areas.isEmpty {
                Picker("Area", selection: $area) {
                    Text("Default").tag(String?.none)
                    ForEach(known.areas, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
        }
    }

    private func save() {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true
        failure = nil
        // The model's error line sits behind this sheet, so the sheet shows it.
        let earlier = model.actionError
        model.actionError = nil
        Task {
            let done: Bool
            switch mode {
            case .create, .draft:
                done = await model.create(WorkItemDraft(container: container, title: cleanTitle, body: bodyText,
                                                        tags: tags.sorted(), people: people.sorted(), plan: plan,
                                                        kind: kind, priority: priority, area: area, board: boardID,
                                                        status: status))
            case .edit(let item):
                done = await model.saveEdit(item, title: cleanTitle, body: bodyText)
            }
            saving = false
            if done {
                model.actionError = earlier
                dismiss()
            } else {
                failure = model.actionError ?? "That did not save."
                model.actionError = earlier
            }
        }
    }
}

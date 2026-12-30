import DevMateCore
import SwiftUI

/// One item in full: its body as Markdown, comments, tags, people, plan and
/// linked pull requests, with every change its provider declares. This is
/// the pane beside the list. Once it is wide enough it lays the item out as
/// the lightbox does: the body, then the comments when there is room for
/// them, then the fields, so the Projects view reads as list | item | details.
struct WorkItemDetailView: View {
    @ObservedObject var model: ProjectsModel

    private var words: ProjectsVocabulary { model.vocabulary }

    var body: some View {
        content
            // A link to another of the provider's items selects it in place;
            // one the app knows goes there; anything else to the browser.
            .environment(\.openURL, OpenURLAction { url in
                if model.openFromDetail(url) { return .handled }
                return ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction(url) : .discarded
            })
    }

    @ViewBuilder
    private var content: some View {
        if let item = model.selectedFullItem, model.revealing == nil {
            let parts = WorkItemParts(model: model, item: item, links: model.links,
                                      isFull: model.detail?.id == item.id, isLoading: model.isLoadingDetail,
                                      error: model.detailError, relations: model.relations,
                                      attachments: model.attachments)
            VStack(alignment: .leading, spacing: 0) {
                header(item, parts: parts)
                Divider()
                GeometryReader { geo in
                    if geo.size.width >= LightboxColumns.sideBySideWidth {
                        columns(item, parts: parts)
                    } else {
                        stacked(item, parts: parts)
                    }
                }
            }
        } else if let id = model.revealing {
            if let error = model.revealError {
                ContentUnavailableView {
                    Label("Couldn't Open \(model.lightboxTitle(id))", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { model.retryReveal() }
                }
            } else {
                ProgressView("Reading \(model.lightboxTitle(id))…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ContentUnavailableView("No \(words.itemNoun) Selected", systemImage: "list.bullet.rectangle",
                                   description: Text("Choose one in the list."))
        }
    }

    /// Body, comments and fields side by side, as `LightboxColumns` plans them.
    private func columns(_ item: WorkItem, parts: WorkItemParts) -> some View {
        LightboxColumnsView(hasDiscussion: !(item.comments ?? []).isEmpty) {
            VStack(alignment: .leading, spacing: 16) {
                parts.errorLine
                parts.breadcrumb
                reading(item, parts: parts)
            }
        } discussion: {
            VStack(alignment: .leading, spacing: 12) { parts.comments }
        } composer: {
            if model.features.contains(.comment) && parts.isFull && !model.editingAllFields {
                CommentComposer(model: model, item: item)
            }
        } side: {
            parts.metadataStacked
        }
    }

    /// One scrolling column, for a pane too narrow to put the fields beside the body.
    private func stacked(_ item: WorkItem, parts: WorkItemParts) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                parts.metadataGrid
                parts.errorLine
                Divider()
                parts.breadcrumb
                reading(item, parts: parts)
                if !model.editingAllFields && (parts.isFull || !parts.isLoading) {
                    if model.features.contains(.comment) { CommentComposer(model: model, item: item) }
                    parts.comments
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func reading(_ item: WorkItem, parts: WorkItemParts) -> some View {
        if !parts.isFull && parts.isLoading {
            ProgressView("Reading the \(words.itemNoun.lowercased())…").frame(maxWidth: .infinity)
        } else if model.editingAllFields {
            EditAllFieldsView(model: model, item: item)
        } else {
            WorkMarkdown(content: item.body ?? "", provider: model.provider)
            parts.descriptionImages
            parts.mapSection
            parts.relationsSection
            parts.developmentSection
            parts.attachmentsSection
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
                if model.selectionTrail != nil {
                    ControlGroup {
                        Button { model.detailBack() } label: { Label("Back", systemImage: "chevron.left") }
                            .disabled(!model.canGoBackInDetail)
                            .help("The \(words.itemNoun.lowercased()) shown before this one")
                        Button { model.detailForward() } label: { Label("Forward", systemImage: "chevron.right") }
                            .disabled(!model.canGoForwardInDetail)
                            .help("The \(words.itemNoun.lowercased()) shown after this one")
                    }
                    .labelStyle(.iconOnly)
                    .fixedSize()
                }
                parts.laneButton
                parts.editButton
                parts.closeControl
                Spacer(minLength: 0)
                DevAgentButton(context: model.agentContext(item), send: model.onSendToAgent)
                Button {
                    model.presentLightbox(item.id)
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
    var relations: [WorkRelation] = []
    var attachments: [WorkAttachment] = []
    /// True for the lightbox's copy, where a related item joins its trail.
    var inLightbox = false

    private var words: ProjectsVocabulary { model.vocabulary }
    var features: ProjectFeatures { model.features }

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
            if features.contains(.fields) {
                Menu("Edit") {
                    Button("Edit Title and Description…") { model.editingItem = true }
                    Button("Edit All Fields") { model.editingAllFields = true }
                }
                .fixedSize()
                .disabled(!isFull)
                .help("Edit the item (⌘E)")
            } else {
                Button("Edit…") { model.editingItem = true }
                    .disabled(!isFull)
                    .help("Edit the title and description (⌘E)")
            }
        }
    }

    @ViewBuilder
    var closeControl: some View {
        if features.contains(.closeReopen) {
            if !item.isOpen {
                if model.metadata[item.container]?.reactivationState(for: item.kind) != nil {
                    Button("Reactivate") { model.reactivate(item) }
                } else {
                    Button("Reopen") { model.reopen(item) }
                }
            } else if model.metadata[item.container]?.completionState(for: item.kind) != nil {
                Button("Complete") { model.complete(item) }
            } else if model.provider.closeReasons(for: item).isEmpty {
                Button("Close") { model.requestClose(item, reason: nil) }
            } else {
                Menu("Close") {
                    ForEach(model.provider.closeReasons(for: item)) { reason in
                        Button("Close as \(reason.title)") { model.requestClose(item, reason: reason) }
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
            if let priority = item.priority { GridRow { rowTitle("Priority"); Text("\(priority)").devFont(.body) } }
            if let area = item.area { GridRow { rowTitle("Area"); Text(area).devFont(.body).textSelection(.enabled) } }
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
            if let priority = item.priority { field("Priority") { Text("\(priority)").devFont(.body) } }
            if let area = item.area { field("Area") { Text(area).devFont(.body).textSelection(.enabled) } }
            if features.contains(.tags) { field(words.tag + "s") { tagsValue } }
            if features.contains(.people) { field(words.person) { peopleValue } }
            if features.contains(.plans) { field(words.plan) { planValue } }
            if features.contains(.linkedPullRequests) { field("Pull Requests") { linksValue } }
            Divider()
            field("Dates") { datesSection }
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
        HStack(spacing: 8) {
            planPicker
            if let due = item.plan?.dueOn {
                Text("Due \(due.formatted(date: .abbreviated, time: .omitted))")
                    .devFont(.caption).foregroundStyle(due < Date() ? Color.red : Color.secondary)
            }
        }
    }

    private var planPicker: some View {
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

    private var linksValue: some View { linksList }

    // MARK: Comments

    @ViewBuilder
    var comments: some View {
        let list = item.comments ?? []
        if !list.isEmpty {
            Text("\(list.count) Comment\(list.count == 1 ? "" : "s")").devFont(.headline)
            ForEach(list) { comment in
                WorkCommentView(model: model, item: item, comment: comment)
            }
        }
    }
}

/// The comment box: one line until it is wanted, then the editor. Each item
/// keeps its own draft, cleared only once it has posted; Cancel puts the
/// editor away and keeps the draft.
struct CommentComposer: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    @State private var isOpen: Bool?
    @State private var focusOnOpen = false
    @StateObject private var commit = ComposerCommit()
    @StateObject private var handle = RichEditorHandle()

    private var draft: Binding<String> {
        let id = item.id
        return Binding(get: { model.commentDraft(for: id) }, set: { model.setCommentDraft($0, for: id) })
    }

    private var hasText: Bool { !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        if isOpen ?? hasText { editor.id(item.id) } else { opener }
    }

    private var opener: some View {
        Button {
            focusOnOpen = true
            isOpen = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble")
                Text(hasText ? "Continue your comment…" : "Add a comment…")
                Spacer(minLength: 0)
            }
            .devFont(.body)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hasText ? "Continue your comment" : "Add a comment")
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            RichTextComposer(draft: draft, accessibilityLabel: "Comment", autoFocus: focusOnOpen, commit: commit, handle: handle)
            HStack(spacing: 8) {
                post
                Button("Cancel") {
                    commit.flush()
                    isOpen = false
                }
                .help("Close the editor and keep the draft")
                mentionMenu
                Spacer(minLength: 0)
                Text("Seen by everyone who can open this \(model.vocabulary.itemNoun.lowercased()).")
                    .devFont(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private var post: some View {
        let button = Button("Post Comment") {
            commit.flush()
            Task { if await model.postComment(on: item) { isOpen = false } }
        }
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!hasText || model.isWorking)
        .help("Post the comment (⌘Return)")
        if hasText { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
    }

    @ViewBuilder
    private var mentionMenu: some View {
        let people = model.mentionable(on: item)
        if !people.isEmpty {
            Menu {
                ForEach(people) { person in
                    Button(person.display) {
                        handle.insertWord(model.mention(person, on: item))
                        var named = model.commentMentions[item.id] ?? []
                        if !named.contains(where: { $0.id == person.id }) { named.append(person) }
                        model.commentMentions[item.id] = named
                    }
                }
            } label: {
                Label("Mention", systemImage: "at")
            }
            .fixedSize()
            .help("Mention someone")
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

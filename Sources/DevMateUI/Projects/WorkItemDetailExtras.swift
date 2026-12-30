import AppKit
import DevMateCore
import SwiftUI

// What a provider with fields, relations, attachments and code links adds to
// an item's detail. Every part shows only when the provider offers it.

extension WorkItemParts {
    /// A parent or related item: in the lightbox it joins the trail; beside
    /// the list it is selected in place, and the detail's Back returns.
    func openRelated(container: String, number: Int) {
        let id = WorkItemReference(container: container, number: number).id
        if inLightbox { model.presentLightbox(id) } else { model.navigate(to: id) }
    }

    // MARK: Breadcrumb

    /// Every parent above the item, from the top down.
    @ViewBuilder
    var breadcrumb: some View {
        let chain = model.graph.ancestors(of: item.id).reversed().compactMap { model.graph.items[$0] }
        if !chain.isEmpty {
            WidgetFlowLayout(spacing: 5) {
                ForEach(Array(chain.enumerated()), id: \.element.id) { index, parent in
                    HStack(spacing: 5) {
                        if index > 0 { Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true) }
                        Button { openRelated(container: parent.container, number: parent.number) } label: {
                            HStack(spacing: 4) {
                                WorkItemIcon(item: parent)
                                Text(verbatim: "#\(parent.number) \(parent.title)").lineLimit(1)
                            }
                            .frame(maxWidth: 260, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.link)
                        .help(Text(verbatim: "\(parent.kind ?? "Parent") #\(parent.number) \(parent.title)"))
                    }
                }
            }
            .devFont(.callout)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Parents")
        }
    }

    // MARK: Map

    /// How the item connects, small, with a way to open it larger.
    @ViewBuilder
    var mapSection: some View {
        let graph = model.graph
        if model.offersMap, model.mode != .map || inLightbox,
           graph.parent(of: item.id) != nil || graph.hasChildren(item.id) || !graph.links(of: item.id).isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Map").devFont(.headline)
                    if let children = graph.childSummary(of: item.id) {
                        Text(children).devFont(.caption).foregroundStyle(.secondary)
                    }
                }
                WorkMapView(model: model, fixedFocus: item.id) {
                    model.presentMap(of: item.id)
                }
                .id(item.id)
                .frame(height: 280)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: Relations

    @ViewBuilder
    var relationsSection: some View {
        let shown = relations.filter { $0.kind != .parent }
        if features.contains(.relations), !shown.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Related Work").devFont(.headline)
                ForEach(WorkRelation.Kind.allCases.filter { $0 != .parent }, id: \.self) { kind in
                    let group = shown.filter { $0.kind == kind }
                    if !group.isEmpty {
                        Text(Self.heading(kind)).devFont(.caption, weight: .semibold).foregroundStyle(.secondary)
                        ForEach(group) { relation in
                            Button {
                                openRelated(container: relation.container, number: relation.number)
                            } label: {
                                HStack(spacing: 6) {
                                    if let itemKind = relation.itemKind { WorkKindBadge(kind: itemKind) }
                                    Text(verbatim: "#\(relation.number) \(relation.title)").lineLimit(1)
                                    if let state = relation.stateName {
                                        // The link style would wash a plain secondary out.
                                        Text(state).foregroundStyle(Color(nsColor: .secondaryLabelColor))
                                    }
                                }
                                .devFont(.body)
                            }
                            .buttonStyle(.link)
                            .contextMenu {
                                if let url = relation.url {
                                    Button("Open in Browser") { WorkLinks.open(url) }
                                    Button("Copy Link") { WorkLinks.copy(url, url: url) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// What the kind means for this item, rather than the link's own name.
    private static func heading(_ kind: WorkRelation.Kind) -> String {
        switch kind {
        case .predecessor: "Blocked By"
        case .successor: "Blocks"
        default: kind.title
        }
    }

    // MARK: Attachments

    @ViewBuilder
    var attachmentsSection: some View {
        if features.contains(.attachments), !attachments.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Attachments").devFont(.headline)
                ForEach(attachments) { attachment in
                    HStack(spacing: 6) {
                        Image(systemName: "paperclip").foregroundStyle(.secondary)
                        Button(attachment.name) { WorkLinks.open(attachment.url) }
                            .buttonStyle(.link)
                        if let size = attachment.size {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                .devFont(.caption).foregroundStyle(.secondary)
                        }
                        if model.downloadingAttachments.contains(attachment.id) {
                            ProgressView().controlSize(.mini).accessibilityLabel("Downloading \(attachment.name)")
                        } else {
                            Button {
                                model.download(attachment)
                            } label: {
                                Label("Download", systemImage: "arrow.down.circle")
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Download \(attachment.name) to the Downloads folder")
                        }
                    }
                    .contextMenu {
                        Button("Download") { model.download(attachment) }
                        Button("Save As…") { model.saveAttachmentAs(attachment) }
                        Divider()
                        Button("Open in Browser") { WorkLinks.open(attachment.url) }
                        Button("Copy Link") { WorkLinks.copy(attachment.url, url: attachment.url) }
                    }
                }
            }
        }
    }

    // MARK: Images in the description

    /// The images a description holds, loaded through the app's sign-in when
    /// the provider allows their address.
    @ViewBuilder
    var descriptionImages: some View {
        let urls = WorkHTML.imageURLs(in: item.bodyHTML ?? "").filter { model.provider.allowsImage($0) }
        if !urls.isEmpty, let loader = model.configuration.imageLoader {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(urls, id: \.self) { url in
                        AuthenticatedImage(url: url, loader: loader)
                    }
                }
            }
            .scrollIndicators(.automatic)
        }
    }

    // MARK: Development

    /// Pull requests, commits and branches linked to the item, with a way to
    /// link more.
    @ViewBuilder
    var developmentSection: some View {
        if features.contains(.linkedPullRequests) || features.contains(.codeLinks) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Development").devFont(.headline)
                    Spacer()
                    if features.contains(.codeLinks), features.contains(.edit) {
                        LinkToCodeButton(model: model, item: item)
                    }
                }
                linksList
            }
        }
    }

    @ViewBuilder
    var linksList: some View {
        if links.isEmpty {
            Text("Nothing linked").devFont(.body).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(links) { link in
                    Button { WorkLinks.open(link.url) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: Self.icon(for: link))
                                .foregroundStyle(link.state == "MERGED" ? .purple : link.state == "OPEN" ? .green : .secondary)
                            Text(Self.title(for: link)).devFont(.body).lineLimit(1)
                            if link.kind == .pullRequest {
                                Text(link.state.capitalized + (link.closesItem ? ", closes" : ""))
                                    .devFont(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.link)
                    .help(link.url)
                    .contextMenu {
                        Button("Open in Browser") { WorkLinks.open(link.url) }
                        Button("Copy Link") { WorkLinks.copy(link.url, url: link.url) }
                    }
                }
            }
        }
    }

    static func icon(for link: WorkLink) -> String {
        switch link.kind {
        case .pullRequest: "arrow.triangle.pull"
        case .commit: "smallcircle.filled.circle"
        case .branch: "arrow.triangle.branch"
        case .other: "link"
        }
    }

    static func title(for link: WorkLink) -> String {
        switch link.kind {
        case .pullRequest: "\(link.container) #\(link.number) \(link.title)"
        case .commit: "\(link.container) \(String((link.name ?? link.title).prefix(8)))"
        case .branch: "\(link.container) \(link.name ?? link.title)"
        case .other: link.title
        }
    }

    // MARK: Dates

    @ViewBuilder
    var datesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let created = item.createdAt { dateRow("Created", created, by: item.author?.display) }
            if let updated = item.updatedAt { dateRow("Updated", updated, by: item.changedBy?.display) }
            if let due = item.dueDate { dateRow("Due", due, by: nil) }
            if let changed = item.stateChangedAt { dateRow("State changed", changed, by: nil) }
            if let resolved = item.resolvedAt { dateRow("Resolved", resolved, by: nil) }
            if let closed = item.closedAt, !item.isOpen { dateRow("Closed", closed, by: item.closedBy?.display) }
        }
    }

    private func dateRow(_ label: String, _ date: Date, by person: String?) -> some View {
        Text("\(label) \(WorkTime.relative(date))\(person.map { " by \($0)" } ?? "")")
            .devFont(.callout).foregroundStyle(.secondary)
            .help(date.formatted(date: .complete, time: .shortened))
    }
}

/// The addresses of images in a description's HTML.
enum WorkHTML {
    static func imageURLs(in html: String) -> [URL] {
        guard !html.isEmpty,
              let expression = try? NSRegularExpression(pattern: #"<img[^>]*?\ssrc\s*=\s*["']([^"']+)["']"#,
                                                        options: [.caseInsensitive]) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        var seen = Set<URL>()
        var urls: [URL] = []
        for match in expression.matches(in: html, range: range) {
            guard let part = Range(match.range(at: 1), in: html) else { continue }
            let text = String(html[part]).replacingOccurrences(of: "&amp;", with: "&")
            if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), seen.insert(url).inserted {
                urls.append(url)
            }
        }
        return urls
    }
}

/// An image the provider keeps behind a sign-in, read by the app's loader.
struct AuthenticatedImage: View {
    let url: URL
    let loader: @Sendable (URL) async -> Data?
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 240)
                    .contextMenu {
                        Button("Copy Image") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([image])
                        }
                    }
            } else if failed {
                Label("Image not loaded", systemImage: "photo").devFont(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small).frame(width: 60, height: 60)
            }
        }
        .task(id: url) {
            if let data = await loader(url), let loaded = NSImage(data: data) { image = loaded } else { failed = true }
        }
        .accessibilityLabel("Image in the description")
    }
}

/// A popover that searches code and links what is chosen to the item.
struct LinkToCodeButton: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    @State private var showing = false
    @State private var text = ""
    @State private var found: [WorkLink] = []
    @State private var searching = false

    var body: some View {
        Button("Link to Code…") { showing = true }
            .buttonStyle(.link).devFont(.caption)
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Pull request, commit or branch", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { search() }
                    if searching { ProgressView().controlSize(.small) }
                    List(found) { link in
                        Button {
                            Task {
                                if await model.addLink(link, to: item) { showing = false }
                            }
                        } label: {
                            Label(WorkItemParts.title(for: link), systemImage: WorkItemParts.icon(for: link)).lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(height: 180)
                    .overlay { if found.isEmpty && !searching { Text("Press Return to search").foregroundStyle(.secondary) } }
                }
                .padding(12)
                .frame(width: 340)
                .task { search() }
            }
    }

    private func search() {
        searching = true
        Task {
            found = await model.linkCandidates(for: item, matching: text)
            searching = false
        }
    }
}

// MARK: - Edit All

/// Every editable field of the item as a form, with Save All and Cancel.
struct EditAllFieldsView: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    @State private var title = ""
    @State private var bodyText = ""
    @State private var values: [String: String] = [:]
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        let schema = model.schema(for: item).filter { !$0.isReadOnly }
        VStack(alignment: .leading, spacing: 10) {
            Text("Edit All").devFont(.headline)
            Form {
                TextField("Title", text: $title)
                ForEach(schema) { descriptor in field(descriptor) }
                LabeledContent("Description") {
                    TextEditor(text: $bodyText).devFont(.body).frame(minHeight: 140)
                        .accessibilityLabel("Description")
                }
            }
            .formStyle(.grouped)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").devFont(.callout).foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { model.editingAllFields = false }.keyboardShortcut(.cancelAction)
                Button("Save All") { save(schema) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || saving)
            }
        }
        .onAppear {
            title = item.title
            bodyText = item.body ?? ""
            values = Dictionary(uniqueKeysWithValues: model.schema(for: item).map { ($0.key, model.currentValue(of: $0.key, in: item)) })
        }
    }

    @ViewBuilder
    private func field(_ descriptor: WorkFieldDescriptor) -> some View {
        let binding = Binding(get: { values[descriptor.key] ?? "" }, set: { values[descriptor.key] = $0 })
        switch descriptor.kind {
        case .picker:
            let options = model.options(for: descriptor, item: item)
            Picker(descriptor.label, selection: binding) {
                Text("None").tag("")
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        case .date:
            DatePicker(descriptor.label, selection: Binding(
                get: { WorkFieldKey.parseDate(binding.wrappedValue) ?? Date() },
                set: { binding.wrappedValue = WorkFieldKey.format($0) }), displayedComponents: .date)
        case .markdown:
            LabeledContent(descriptor.label) {
                TextEditor(text: binding).devFont(.body).frame(minHeight: 80)
            }
        case .number, .text:
            TextField(descriptor.label, text: binding)
        }
    }

    private func save(_ schema: [WorkFieldDescriptor]) {
        saving = true
        failure = nil
        let changed = model.changedFields(values, from: item)
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let earlier = model.actionError
        model.actionError = nil
        Task {
            let done = await model.saveFields(changed, title: newTitle == item.title ? nil : newTitle,
                                              body: bodyText == (item.body ?? "") ? nil : bodyText, on: item)
            saving = false
            if done {
                model.actionError = earlier
                model.editingAllFields = false
            } else {
                failure = model.actionError ?? "That did not save."
                model.actionError = earlier
            }
        }
    }
}

// MARK: - Comments

/// One comment, with edit, delete and reactions where the provider has them.
struct WorkCommentView: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    let comment: WorkComment
    @State private var editing = false
    @State private var draft = ""
    @State private var confirmingDelete = false
    @StateObject private var commit = ComposerCommit()
    @StateObject private var handle = RichEditorHandle()

    private static let reactionChoices: [(id: String, symbol: String)] = [
        ("like", "hand.thumbsup"), ("heart", "heart"), ("celebrate", "party.popper"), ("laugh", "face.smiling"),
    ]

    var body: some View {
        let own = model.isOwn(comment)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(comment.author?.display ?? "unknown").devFont(.callout, weight: .semibold)
                Text(WorkTime.relative(comment.createdAt)).devFont(.caption).foregroundStyle(.secondary)
                    .help(comment.createdAt?.formatted() ?? "")
                Spacer()
                if own, model.features.contains(.commentEditing) {
                    Button("Edit") { draft = comment.body; editing = true }.buttonStyle(.link).devFont(.caption)
                    Button("Delete") { confirmingDelete = true }.buttonStyle(.link).devFont(.caption)
                }
                if let url = comment.url {
                    Button("Copy Link") { WorkLinks.copy(url, url: url) }.buttonStyle(.link).devFont(.caption)
                }
            }
            if editing {
                RichTextComposer(draft: $draft, accessibilityLabel: "Edit comment", autoFocus: true, commit: commit, handle: handle)
                HStack {
                    Spacer()
                    Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("Save") {
                        commit.flush()
                        Task { if await model.editComment(comment, body: draft, on: item) { editing = false } }
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                WorkMarkdown(content: comment.body, provider: model.provider)
            }
            if model.features.contains(.reactions) { reactions }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
        .confirmationDialog("Delete this comment?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { Task { await model.deleteComment(comment, on: item) } }
        }
    }

    private var reactions: some View {
        HStack(spacing: 6) {
            ForEach(comment.reactions ?? []) { reaction in
                Button {
                    Task { await model.react(reaction.id, to: comment, on: item) }
                } label: {
                    Text("\(reaction.id) \(reaction.count)").devFont(.caption).monospacedDigit()
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .tint(reaction.isMine ? .accentColor : nil)
                .accessibilityLabel("\(reaction.id), \(reaction.count)\(reaction.isMine ? ", yours" : "")")
            }
            Menu {
                ForEach(Self.reactionChoices, id: \.id) { choice in
                    Button { Task { await model.react(choice.id, to: comment, on: item) } } label: {
                        Label(choice.id.capitalized, systemImage: choice.symbol)
                    }
                }
            } label: {
                Image(systemName: "face.smiling")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Add a reaction")
        }
    }
}

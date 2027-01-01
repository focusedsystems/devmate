import DevMateCore
import SwiftUI

/// A value with a pencil that shows while the pointer is over it or the
/// keyboard is on it. The pencil keeps its space, so nothing moves.
struct EditableValue<Value: View, Pencil: View>: View {
    var isEditable = true
    /// Set when the pointer is over something larger that the value heads.
    var isPointedAt = false
    @ViewBuilder let value: Value
    @ViewBuilder let pencil: Pencil

    @State private var isHovering = false
    @FocusState private var isFocused: Bool
    @Environment(\.devMateShowsPencils) private var alwaysShows

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            value
            if isEditable {
                // Never fully clear: a clear view is out of reach of VoiceOver.
                pencil
                    .focused($isFocused)
                    .opacity(isHovering || isPointedAt || isFocused || alwaysShows ? 1 : 0.011)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

private struct ShowsPencilsKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Shows every pencil without the pointer, for drawing offscreen.
    package var devMateShowsPencils: Bool {
        get { self[ShowsPencilsKey.self] }
        set { self[ShowsPencilsKey.self] = newValue }
    }
}

/// The pencil that opens an editor.
struct PencilButton: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "pencil") }
            .buttonStyle(.borderless)
            .help("Edit \(name)")
            .accessibilityLabel("Edit \(name)")
    }
}

/// The pencil that opens a menu of values.
struct PencilMenu<Content: View>: View {
    let name: String
    @ViewBuilder let content: Content

    var body: some View {
        Menu { content } label: { Image(systemName: "pencil") }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Edit \(name)")
            .accessibilityLabel("Edit \(name)")
    }
}

/// One line of text being edited: Return saves it, Escape puts it back.
struct InPlaceTextEditor: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    let field: WorkEditField
    let name: String
    var style: DevTextStyle = .body

    /// Typed text stays here until it is saved or the editor goes away: a
    /// change the model sees lays out the whole item again.
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var edit: WorkFieldEdit? { model.edit(field, of: item) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TextField(name, text: $text, axis: field == .title ? .vertical : .horizontal)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .devFont(style)
                    .focused($isFocused)
                    .onSubmit(save)
                    .onExitCommand(perform: cancel)
                    .accessibilityLabel(name)
                EditorButtons(isSaving: edit?.isSaving == true, save: save, cancel: cancel)
            }
            EditError(text: edit?.error)
        }
        .disabled(edit?.isSaving == true)
        .onAppear {
            text = edit?.draft ?? ""
            isFocused = true
        }
        .onDisappear { model.setDraft(text, for: field, of: item.id) }
    }

    private func save() {
        model.setDraft(text, for: field, of: item.id)
        Task { await model.saveEdit(field, of: item) }
    }

    private func cancel() { model.endEdit(field, of: item.id) }
}

private struct EditorButtons: View {
    let isSaving: Bool
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        if isSaving {
            ProgressView().controlSize(.small)
        } else {
            Button(action: save) { Image(systemName: "checkmark") }
                .buttonStyle(.borderless).help("Save (Return)").accessibilityLabel("Save")
            Button(action: cancel) { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Cancel (Esc)").accessibilityLabel("Cancel")
        }
    }
}

private struct EditError: View {
    let text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.triangle").devFont(.callout)
                .foregroundStyle(.primary).symbolRenderingMode(.multicolor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A day, chosen in a calendar that opens from the pencil.
struct InPlaceDateField: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    let descriptor: WorkFieldDescriptor

    @State private var isOpen = false
    @State private var date = Date()

    private var stored: Date? { WorkFieldKey.parseDate(model.currentValue(of: descriptor.key, in: item)) }

    var body: some View {
        EditableValue(isEditable: !descriptor.isReadOnly) {
            Text(stored?.formatted(date: .abbreviated, time: .omitted) ?? "None").devFont(.body)
                .foregroundStyle(stored == nil ? .secondary : .primary)
        } pencil: {
            PencilButton(name: descriptor.label) {
                date = stored ?? Date()
                isOpen = true
            }
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                VStack(spacing: 10) {
                    DatePicker(descriptor.label, selection: $date, displayedComponents: .date)
                        .datePickerStyle(.graphical).labelsHidden()
                    HStack {
                        Button("Clear") { set("") }.disabled(stored == nil)
                        Spacer()
                        Button("Cancel") { isOpen = false }.keyboardShortcut(.cancelAction)
                        Button("Save") { set(WorkFieldKey.format(date)) }.keyboardShortcut(.defaultAction)
                    }
                }
                .padding(12)
            }
        }
    }

    private func set(_ value: String) {
        isOpen = false
        model.setField(descriptor.key, to: value, on: item)
    }
}

/// A long text of the item: shown as Markdown, edited as Markdown or as
/// formatted text.
struct InPlaceTextSection: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    let field: WorkEditField
    let name: String
    var isEditable = true
    @State private var isHovering = false

    var body: some View {
        if let edit = model.edit(field, of: item) {
            InPlaceMarkdownEditor(model: model, item: item, field: field, name: name, edit: edit)
                .id("\(item.id)|\(name)")
        } else {
            let text = model.text(of: field, in: item)
            VStack(alignment: .leading, spacing: 6) {
                EditableValue(isEditable: isEditable, isPointedAt: isHovering) {
                    Text(name).devFont(.headline)
                } pencil: {
                    PencilButton(name: name) { model.beginEdit(field, of: item) }
                }
                WorkMarkdown(content: text, provider: model.provider, emptyText: "No \(name.lowercased()).",
                             imageLoader: model.configuration.imageLoader)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
        }
    }
}

private struct InPlaceMarkdownEditor: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    let field: WorkEditField
    let name: String
    let edit: WorkFieldEdit

    @StateObject private var commit = ComposerCommit()
    @StateObject private var handle = RichEditorHandle()

    private var draft: Binding<String> {
        let id = item.id, field = field
        return Binding(get: { model.fieldEdits[id]?[field]?.draft ?? "" }, set: { model.setDraft($0, for: field, of: id) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).devFont(.headline)
            if let notice = edit.notice {
                Label(notice, systemImage: "info.circle").devFont(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            RichTextComposer(draft: draft, accessibilityLabel: name, autoFocus: true, commit: commit, handle: handle,
                             purpose: .description)
            EditError(text: edit.error)
            HStack(spacing: 8) {
                Button("Save") {
                    commit.flush()
                    Task { await model.saveEdit(field, of: item) }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .help("Save the \(name.lowercased()) (⌘Return)")
                Button("Cancel") { model.endEdit(field, of: item.id) }
                    .help("Put the \(name.lowercased()) back as it was")
                if edit.isSaving { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
            }
            .controlSize(.small)
        }
        .disabled(edit.isSaving)
    }
}

// MARK: - The item's fields

extension WorkItemParts {
    private var canEdit: Bool { features.contains(.edit) && isFull }

    private var schema: [WorkFieldDescriptor] { features.contains(.fields) ? model.schema(for: item) : [] }

    private func descriptor(_ key: String) -> WorkFieldDescriptor? { schema.first { $0.key == key } }

    /// The title, edited where it stands.
    @ViewBuilder
    var titleView: some View {
        if model.edit(.title, of: item) != nil {
            InPlaceTextEditor(model: model, item: item, field: .title, name: "Title", style: .title3).id(item.id)
        } else {
            EditableValue(isEditable: canEdit) {
                Text(item.title).devFont(.title3, weight: .semibold).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } pencil: {
                PencilButton(name: "Title") { model.beginEdit(.title, of: item) }
            }
        }
    }

    /// The description, and any other long text the item has.
    @ViewBuilder
    var longTexts: some View {
        InPlaceTextSection(model: model, item: item, field: .body, name: "Description", isEditable: canEdit)
        ForEach(schema.filter { $0.kind == .markdown }) { descriptor in
            InPlaceTextSection(model: model, item: item, field: .field(descriptor.key), name: descriptor.label,
                               isEditable: canEdit && !descriptor.isReadOnly)
        }
    }

    /// One field shown above or beside its label.
    struct Row: Identifiable {
        let title: String
        let view: AnyView
        var id: String { title }
    }

    /// Every short field, in the order both layouts show them.
    var rows: [Row] {
        let words = model.vocabulary
        var rows = [Row(title: words.state, view: AnyView(stateValue))]
        func add(_ title: String, _ key: String, _ value: String?) {
            if let found = descriptor(key) {
                rows.append(Row(title: title, view: AnyView(fieldValue(found))))
            } else if let value, !value.isEmpty {
                rows.append(Row(title: title, view: AnyView(Text(value).devFont(.body).textSelection(.enabled))))
            }
        }
        add("Type", WorkFieldKey.kind, item.kind)
        add("Priority", WorkFieldKey.priority, item.priority.map(String.init))
        add("Area", WorkFieldKey.area, item.area)
        if features.contains(.tags) { rows.append(Row(title: words.tag + "s", view: AnyView(tagsValue))) }
        if features.contains(.people) { rows.append(Row(title: words.person, view: AnyView(peopleValue))) }
        if features.contains(.plans) { rows.append(Row(title: words.plan, view: AnyView(planValue))) }
        var shown: Set<String> = [WorkFieldKey.state, WorkFieldKey.kind, WorkFieldKey.priority, WorkFieldKey.area]
        if features.contains(.plans) { shown.insert(WorkFieldKey.iteration) }
        for other in schema where !shown.contains(other.key) && other.kind != .markdown {
            if other.isReadOnly, model.currentValue(of: other.key, in: item).isEmpty { continue }
            rows.append(Row(title: other.label, view: AnyView(fieldValue(other))))
        }
        if features.contains(.linkedPullRequests) { rows.append(Row(title: "Pull Requests", view: AnyView(linksList))) }
        return rows
    }

    /// A schema field with the editor its kind takes.
    @ViewBuilder
    private func fieldValue(_ descriptor: WorkFieldDescriptor) -> some View {
        let value = model.currentValue(of: descriptor.key, in: item)
        let editable = canEdit && !descriptor.isReadOnly
        switch descriptor.kind {
        case .picker:
            EditableValue(isEditable: editable) {
                Text(value.isEmpty ? "None" : value).devFont(.body).textSelection(.enabled)
                    .foregroundStyle(value.isEmpty ? .secondary : .primary)
            } pencil: {
                PencilMenu(name: descriptor.label) { choices(descriptor, value: value) }
            }
        case .date:
            InPlaceDateField(model: model, item: item, descriptor: editable ? descriptor : readOnly(descriptor))
        case .number, .text, .markdown:
            let field = WorkEditField.field(descriptor.key)
            if model.edit(field, of: item) != nil {
                InPlaceTextEditor(model: model, item: item, field: field, name: descriptor.label).id("\(item.id)|\(descriptor.key)")
            } else {
                EditableValue(isEditable: editable) {
                    Text(value.isEmpty ? "None" : value).devFont(.body).textSelection(.enabled)
                        .foregroundStyle(value.isEmpty ? .secondary : .primary)
                } pencil: {
                    PencilButton(name: descriptor.label) { model.beginEdit(field, of: item) }
                }
            }
        }
    }

    private func readOnly(_ descriptor: WorkFieldDescriptor) -> WorkFieldDescriptor {
        var copy = descriptor
        copy.isReadOnly = true
        return copy
    }

    private func choices(_ descriptor: WorkFieldDescriptor, value: String) -> some View {
        let options = model.options(for: descriptor, item: item)
        let required = [WorkFieldKey.state, WorkFieldKey.kind, WorkFieldKey.area].contains(descriptor.key)
        return Picker(descriptor.label, selection: Binding(get: { value }, set: { model.setField(descriptor.key, to: $0, on: item) })) {
            if !required { Text("None").tag("") }
            if !value.isEmpty, !options.contains(value) { Text(value).tag(value) }
            ForEach(options, id: \.self) { Text($0).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private var stateValue: some View {
        let found = descriptor(WorkFieldKey.state)
        return EditableValue(isEditable: canEdit && found?.isReadOnly == false) {
            HStack(spacing: 6) {
                WorkStateIcon(item: item)
                Text(item.stateName).devFont(.body)
            }
        } pencil: {
            if let found { PencilMenu(name: found.label) { choices(found, value: item.stateName) } }
        }
    }

    private var known: WorkMetadata { model.metadata[item.container] ?? WorkMetadata() }

    private var tagsValue: some View {
        let word = model.vocabulary.tag
        return EditableValue(isEditable: canEdit) {
            TagFlow(tags: item.tags)
        } pencil: {
            PencilMenu(name: word + "s") {
                ForEach(known.tags) { tag in
                    Toggle(tag.name, isOn: Binding(get: { item.tags.contains { $0.name == tag.name } },
                                                   set: { _ in model.toggleTag(tag.name, on: item) }))
                }
                if known.tags.isEmpty { Text("No \(word.lowercased())s in \(item.container)") }
            }
        }
    }

    private var peopleValue: some View {
        EditableValue(isEditable: canEdit) {
            Text(item.people.isEmpty ? "No one" : item.people.map(\.display).joined(separator: ", "))
                .devFont(.body).foregroundStyle(item.people.isEmpty ? .secondary : .primary)
        } pencil: {
            PencilMenu(name: model.vocabulary.person) {
                ForEach(known.people) { person in
                    Toggle(person.display, isOn: Binding(get: { item.people.contains { $0.id == person.id } },
                                                         set: { _ in model.togglePerson(person.id, on: item) }))
                }
                if known.people.isEmpty { Text("No one can be assigned") }
            }
        }
    }

    private var planValue: some View {
        EditableValue(isEditable: canEdit) {
            HStack(spacing: 8) {
                Text(item.plan?.title ?? "None").devFont(.body).foregroundStyle(item.plan == nil ? .secondary : .primary)
                if let due = item.plan?.dueOn {
                    Text("Due \(due.formatted(date: .abbreviated, time: .omitted))")
                        .devFont(.caption).foregroundStyle(due < Date() ? Color.red : Color.secondary)
                }
            }
        } pencil: {
            PencilMenu(name: model.vocabulary.plan) {
                Picker(model.vocabulary.plan, selection: Binding(get: { item.plan?.id }, set: { model.setPlan($0, on: item) })) {
                    Text("None").tag(String?.none)
                    if let current = item.plan, !known.plans.contains(where: { $0.id == current.id }) {
                        Text(current.title).tag(Optional(current.id))
                    }
                    ForEach(known.plans) { Text($0.title).tag(Optional($0.id)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }
}

import DevMateCore
import SwiftUI

/// The Title cell: the icon and title, with a button on hover that copies the
/// title and its link together.
struct CopyTitleCell: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    /// Where the item is in a hierarchy, when the table shows one.
    var place: WorkOutline.Row?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            // Taller than the cell, so the lines of two rows meet.
            if let place { OutlineGutter(model: model, row: place).padding(.vertical, -6) }
            WorkItemIcon(item: item).frame(width: place == nil ? nil : 20)
            Text(item.title).devFont(.body, weight: place.map(OutlineWeight.title)).lineLimit(1).help(Text(verbatim: "#\(item.number) \(item.title)"))
                .foregroundStyle(place?.isContext == true ? .secondary : .primary)
            if let open = place.flatMap({ $0.hasChildren ? model.openBelow[$0.id] : nil }) {
                Text("\(open) open").devFont(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if item.isLocked {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).help("Locked")
                    .accessibilityLabel("Locked")
            }
            Spacer(minLength: 0)
            if hovering {
                Button {
                    WorkLinks.copy("\(item.title)\n\(item.url)", url: item.url)
                } label: {
                    Image(systemName: "link")
                }
                .buttonStyle(.borderless)
                .help("Copy title and link")
                .accessibilityLabel("Copy title and link")
            }
        }
        .onHover { hovering = $0 }
    }
}

/// What an item's context menu and board card offer.
struct WorkItemMenuItems: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem

    private var editable: Bool { model.features.contains(.edit) }
    private var hasFields: Bool { model.features.contains(.fields) && editable }

    var body: some View {
        Button("Open") { model.openLightbox(item.id) }
        Button("Open in Browser") { WorkLinks.open(item.url) }
        if model.offersMap { Button("Show on Map") { model.showMap(of: item.id) } }
        if model.canOpenLane(on: item) {
            Button("Open Lane on This \(model.vocabulary.itemNoun)") { model.openLane(on: item) }
        }
        if hasFields { fieldMenus }
        if model.features.contains(.closeReopen) {
            Divider()
            if item.isOpen {
                if model.metadata[item.container]?.completionState(for: item.kind) != nil {
                    Button("Complete") { model.complete(item) }
                } else if model.provider.closeReasons(for: item).isEmpty {
                    Button("Close") { model.requestClose(item, reason: nil) }
                }
                ForEach(model.provider.closeReasons(for: item)) { reason in
                    Button("Close as \(reason.title)") { model.requestClose(item, reason: reason) }
                }
            } else if model.metadata[item.container]?.reactivationState(for: item.kind) != nil {
                Button("Reactivate") { model.reactivate(item) }
            } else {
                Button("Reopen") { model.reopen(item) }
            }
        }
        if model.features.contains(.create) {
            Divider()
            Button("Create New Alike…") { model.createNewAlike(item) }
        }
        if model.features.contains(.branches), editable {
            Button("Create Branch…") { model.branchTarget = item }
        }
        if model.features.contains(.lock), editable {
            Button(item.isLocked ? "Unlock Conversation" : "Lock Conversation") { model.setLocked(!item.isLocked, on: item) }
        }
        Divider()
        Button("Copy Title and Link") { WorkLinks.copy("\(item.title)\n\(item.url)", url: item.url) }
        Button("Copy Link") { WorkLinks.copy(item.url, url: item.url) }
        Button("Copy ID") { WorkLinks.copy("\(item.number)") }
        Button("Copy Reference") { WorkLinks.copy(model.provider.reference(for: item)) }
        DevAgentMenuItems(model.agentContext(item), send: model.onSendToAgent)
        if model.features.contains(.delete), editable {
            Divider()
            Button("Delete…", role: .destructive) { model.deleteTarget = item }
        }
    }

    @ViewBuilder
    private var fieldMenus: some View {
        let schema = model.schema(for: item)
        Divider()
        pickerMenu("Set State", key: WorkFieldKey.state, schema: schema, current: item.stateName)
        pickerMenu("Set Priority", key: WorkFieldKey.priority, schema: schema, current: item.priority.map(String.init) ?? "",
                   fallback: model.metadata[item.container]?.priorities.map(String.init) ?? ["1", "2", "3", "4"])
        pickerMenu("Set Type", key: WorkFieldKey.kind, schema: schema, current: item.kind ?? "")
        pickerMenu("Set Area", key: WorkFieldKey.area, schema: schema, current: item.area ?? "")
        Menu("Set \(model.vocabulary.plan)") {
            ForEach(model.metadata[item.container]?.plans ?? []) { plan in
                Toggle(plan.title, isOn: Binding(get: { item.plan?.id == plan.id }, set: { _ in model.setPlan(plan.id, on: item) }))
            }
        }
        Menu("Assign To") {
            Button("Unassigned") { model.togglePerson(item.people.first?.id ?? "", on: item) }
                .disabled(item.people.isEmpty)
            Divider()
            ForEach(model.metadata[item.container]?.people ?? []) { person in
                Toggle(person.display, isOn: Binding(get: { item.people.contains { $0.id == person.id } },
                                                     set: { _ in model.assign(person.id, to: item) }))
            }
        }
        Menu("Reschedule") {
            ForEach(WorkReschedule.allCases) { option in
                Button(option.title) { model.reschedule(item, option) }
            }
            Divider()
            Button("Clear Due Date") { model.setField(WorkFieldKey.dueDate, to: "", on: item) }
                .disabled(item.dueDate == nil)
        }
    }

    @ViewBuilder
    private func pickerMenu(_ title: String, key: String, schema: [WorkFieldDescriptor], current: String,
                            fallback: [String] = []) -> some View {
        let options = schema.first { $0.key == key }.map { model.options(for: $0, item: item) } ?? fallback
        if !options.isEmpty {
            Menu(title) {
                ForEach(options, id: \.self) { value in
                    Toggle(value, isOn: Binding(get: { value == current }, set: { _ in
                        if value != current { model.setField(key, to: value, on: item) }
                    }))
                }
            }
        }
    }
}

/// Names a branch for an item and creates it in one of its repositories.
struct CreateBranchSheet: View {
    @ObservedObject var model: ProjectsModel
    let item: WorkItem
    @Environment(\.dismiss) private var dismiss
    @State private var repository = ""
    @State private var name = ""
    @State private var base = ""
    @State private var working = false

    var body: some View {
        let repositories = model.metadata[item.container]?.repositories ?? []
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Branch").devFont(.title3, weight: .semibold)
            Form {
                if repositories.isEmpty {
                    TextField("Repository", text: $repository)
                } else {
                    Picker("Repository", selection: $repository) {
                        ForEach(repositories, id: \.self) { Text($0).tag($0) }
                    }
                }
                TextField("Branch name", text: $name)
                TextField("From branch", text: $base, prompt: Text("Default branch"))
            }
            .formStyle(.grouped)
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    working = true
                    Task {
                        let done = await model.createBranch(for: item, repository: repository, name: name,
                                                            base: base.isEmpty ? nil : base)
                        working = false
                        if done { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(repository.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear {
            name = model.suggestedBranchName(for: item)
            model.loadMetadata(item.container)
            if repository.isEmpty { repository = repositories.first ?? "" }
        }
        .onChange(of: model.metadata[item.container]?.repositories ?? []) { _, new in
            if repository.isEmpty { repository = new.first ?? "" }
        }
    }
}

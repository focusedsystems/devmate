import DevMateCore
import SwiftUI

private struct ProjectsModelKey: FocusedValueKey {
    typealias Value = ProjectsModel
}

public extension FocusedValues {
    /// The Projects model in the focused window, so an app's menu bar can act
    /// on it. `ProjectsView` sets it.
    var projectsModel: ProjectsModel? {
        get { self[ProjectsModelKey.self] }
        set { self[ProjectsModelKey.self] = newValue }
    }
}

/// The Projects menu. An app adds this to its scene's `.commands`; the items
/// work while a Projects view is the focused one.
public struct ProjectsCommands: Commands {
    @FocusedValue(\.projectsModel) private var model

    public init() {}

    public var body: some Commands {
        // In the View menu, beside the system's own choices of what shows.
        CommandGroup(after: .toolbar) {
            Divider()
            ForEach(ProjectsModel.ListStyle.allCases, id: \.self) { style in
                Toggle(style.rawValue, isOn: Binding(get: { model?.offersHierarchy == true && model?.listStyle == style },
                                                     set: { _ in model?.listStyle = style }))
            }
            .disabled(model?.offersHierarchy != true)
            Button("Expand All") { model?.expandHierarchy(true) }.disabled(model?.showsHierarchy != true)
            Button("Collapse All") { model?.expandHierarchy(false) }.disabled(model?.showsHierarchy != true)
            Divider()
        }
        CommandMenu("Projects") {
            Button("New Item…") { model?.showingNewItem = true }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model?.features.contains(.create) != true)
            Button("Edit Title") { model?.editTitle() }
                .disabled(model?.canEditOpenItem != true)
            Button("Edit Description") { model?.editDescription() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(model?.canEditOpenItem != true)
            Button("Open Lane on This Item") {
                if let model, let item = model.selectedItem { model.openLane(on: item) }
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(model?.selectedItem.map { model?.canOpenLane(on: $0) } != true)
            Button("Open in Browser") {
                if let item = model?.selectedItem { WorkLinks.open(item.url) }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(model?.selectedItem == nil)
            Divider()
            Button("Refresh") { model?.refresh() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model == nil)
            Button("Clear Filters") { model?.clearFilters() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(model?.query.isFiltered != true && model?.tile == nil)
            Button("Toggle Board") { model?.toggleBoard() }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(model == nil)
            Button("Show on Map") { if let model, let id = model.selectedItemID { model.showMap(of: id) } }
                .keyboardShortcut("m", modifiers: [.command, .option])
                .disabled(model?.offersMap != true || model?.selectedItemID == nil)
            Divider()
            Menu("Sort Queries By") {
                ForEach(WorkQueryOrder.allCases, id: \.self) { order in
                    Toggle(order.title, isOn: Binding(get: { model?.queryOrder == order },
                                                      set: { _ in model?.setQueryOrder(order) }))
                }
            }
            .disabled(model?.mode != .queries)
            Button("Expand All Queries") { model?.expandAllQueries() }
                .disabled(model?.mode != .queries)
            Button("Collapse All Queries") { model?.collapseAllQueries() }
                .disabled(model?.mode != .queries)
        }
    }
}

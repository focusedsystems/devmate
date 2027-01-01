import DevMateCore
import SwiftUI

/// The project and top-item pickers that sit over every list, next to its
/// sort menu, so the two filters used most are always in sight.
struct ListFilterPickers: View {
    @ObservedObject var model: ProjectsModel
    /// The most letters a picker's label shows.
    var limit = 34

    private var words: ProjectsVocabulary { model.vocabulary }

    var body: some View {
        if model.offersProjectPicker {
            picker(words.container, all: "All \(words.containerPlural)", options: model.pickerProjects,
                   selection: $model.chosenProject)
        }
        if model.offersRollupPicker, let type = model.configuration.rollupType {
            picker(type, all: "All \(type)s", options: model.pickerRollups, selection: $model.query.rollup,
                   extra: model.query.rollup == ProjectsModel.unknownRollup ? [ProjectsModel.noRollup, ProjectsModel.unknownRollup]
                       : [ProjectsModel.noRollup])
        }
    }

    private func picker(_ name: String, all: String, options: [String], selection: Binding<String?>,
                        extra: [String] = []) -> some View {
        Menu {
            Picker(name, selection: selection) {
                Text(all).tag(String?.none)
                Divider()
                ForEach(options, id: \.self) { Text($0).tag(Optional($0)) }
                if !extra.isEmpty {
                    Divider()
                    ForEach(extra, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(Self.short(selection.wrappedValue ?? all, limit: limit))
                .fontWeight(selection.wrappedValue == nil ? .regular : .semibold)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .devFont(.caption)
        .help(selection.wrappedValue.map { "\(name): \($0)" } ?? "Show one \(name.lowercased())")
        .accessibilityLabel(name)
        .accessibilityValue(selection.wrappedValue ?? all)
    }

    /// A menu's label takes its full width, so a long title is cut here.
    static func short(_ title: String, limit: Int = 34) -> String { title.count > limit ? title.prefix(limit - 1) + "…" : title }
}

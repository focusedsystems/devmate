import SwiftUI

private struct DevelopmentModelKey: FocusedValueKey {
    typealias Value = DevelopmentModel
}

public extension FocusedValues {
    /// The Development model of the focused window, so an app's menu commands
    /// reach the view that has the keyboard.
    var developmentModel: DevelopmentModel? {
        get { self[DevelopmentModelKey.self] }
        set { self[DevelopmentModelKey.self] = newValue }
    }
}

/// Development's menu commands. An app adds this to its scene's `.commands`;
/// the items work while a Development view is the focused one.
public struct DevelopmentCommands: Commands {
    @FocusedValue(\.developmentModel) private var model

    public init() {}

    public var body: some Commands {
        CommandMenu("Development") {
            // The views in the toolbar's order. They carry no shortcuts: an
            // app gives the number keys to its own tabs.
            ForEach(model?.segments ?? DevelopmentModel.Segment.allCases, id: \.self) { segment in
                Toggle(segment.title, isOn: Binding(get: { model?.segment == segment },
                                                    set: { _ in model?.segment = segment }))
            }
            .disabled(model == nil)
            Divider()
            Button("Refresh") { Task { await model?.loadAll(force: true) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model == nil)
            Divider()
            Button("Expand All Groups") { model?.setAllPullGroups(collapsed: false) }
                .disabled(model?.segment != .pullRequests)
            Button("Collapse All Groups") { model?.setAllPullGroups(collapsed: true) }
                .disabled(model?.segment != .pullRequests)
            Divider()
            Button("Copy Title and Link") {
                if let pull = model?.pull { DevWeb.copy("\(pull.title)\n\(pull.url)") }
            }
            .disabled(model?.pull == nil || model?.segment != .pullRequests)
            Button("Open in Browser") {
                switch model?.segment {
                case .pullRequests: DevWeb.open(model?.pull?.url)
                case .pipelines: DevWeb.open(model?.run?.url)
                default: break
                }
            }
            .disabled(model == nil)
        }
    }
}

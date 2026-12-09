import DevMateCore
import SwiftUI

/// A short list of the signed-in person's open items, for a dashboard or a
/// narrow pane: the newest changes first, each opening in the lightbox.
public struct ProjectsCompactView: View {
    @ObservedObject var model: ProjectsModel
    private let limit: Int

    public init(model: ProjectsModel, limit: Int = 8) {
        self.model = model
        self.limit = limit
    }

    public var body: some View {
        let items = model.compactItems(limit: limit)
        VStack(alignment: .leading, spacing: 4) {
            if items.isEmpty {
                Text(model.isLoading ? "Reading…" : "Nothing assigned to you.")
                    .devFont(.callout).foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                Button { model.openLightbox(item.id) } label: {
                    HStack(spacing: 6) {
                        WorkStateIcon(item: item)
                        Text(item.title).devFont(.body).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(WorkTime.relative(item.updatedAt)).devFont(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { WorkItemMenuItems(model: model, item: item) }
                .accessibilityLabel("\(item.title), \(item.stateName)")
            }
        }
        .onAppear { model.load() }
        .modifier(WorkLightboxHost(model: model))
    }
}

extension ProjectsModel {
    /// The open items assigned to the signed-in person, newest change first.
    public func compactItems(limit: Int) -> [WorkItem] {
        Array(mineItems.filter(\.isOpen)
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            .prefix(limit))
    }
}

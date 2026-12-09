import DevMateCore
import SwiftUI

/// The notification inbox as a toolbar button with an unread badge and a
/// popover list. Shown only when the model was given a `NotificationsProvider`.
/// An app places it with `DevelopmentSlots.toolbar` or lets `DevelopmentView`
/// add it beside the other toolbar items.
public struct DevInboxButton: View {
    @ObservedObject var model: DevelopmentModel
    @State private var isShown = false

    public init(model: DevelopmentModel) { self.model = model }

    public var body: some View {
        if model.notifications != nil {
            Button { isShown.toggle() } label: {
                Label("Notifications", systemImage: model.unreadNotificationCount > 0 ? "bell.badge" : "bell")
            }
            .help(model.unreadNotificationCount > 0
                  ? "\(model.unreadNotificationCount) unread notifications" : "Notifications")
            .accessibilityValue("\(model.unreadNotificationCount) unread")
            .popover(isPresented: $isShown, arrowEdge: .bottom) { DevInboxPopover(model: model, close: { isShown = false }) }
            .task {
                model.loadInbox()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(DevelopmentModel.inboxPollInterval))
                    model.loadInbox(force: true)
                }
            }
        }
    }
}

struct DevInboxPopover: View {
    @ObservedObject var model: DevelopmentModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                DevFilterChip(title: "Unread", count: nil, tint: .accentColor, isOn: !model.inboxShowsRead) {
                    model.setInboxShowsRead(false)
                }
                DevFilterChip(title: "All", count: nil, tint: .accentColor, isOn: model.inboxShowsRead) {
                    model.setInboxShowsRead(true)
                }
                Spacer(minLength: 4)
                DevCheckedLabel(loadedAt: model.inboxLoadedAt, isLoading: model.inboxIsLoading)
                Button { model.loadInbox(force: true) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Check for new notifications")
                Button("Mark All Read") { model.markAllNotificationsRead() }
                    .disabled(model.unreadNotificationCount == 0)
            }
            .padding(10)
            Divider()
            if let error = model.inboxError {
                ContentUnavailableView("Could Not Read Notifications", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if model.inbox.isEmpty {
                ContentUnavailableView(model.inboxIsLoading ? "Reading…" : "No Notifications", systemImage: "bell.slash")
            } else {
                List(model.inbox) { note in
                    DevInboxRow(note: note, isBusy: model.inboxBusy.contains(note.id))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            model.markRead(note)
                            model.open(note)
                            close()
                        }
                        .contextMenu {
                            Button("Open") { model.open(note); close() }
                            Button("Open in Browser") { DevWeb.open(note.webURL) }
                            Button("Copy Link") { DevWeb.copy(note.webURL) }
                            Divider()
                            Button("Mark as Read") { model.markRead(note) }.disabled(!note.unread)
                            Button("Mark as Done") { model.markDone(note) }
                            Button("Unsubscribe") { model.unsubscribe(note) }
                        }
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 420, height: 480)
    }
}

private struct DevInboxRow: View {
    let note: DevNotification
    let isBusy: Bool
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(note.unread ? Color.accentColor : Color.clear).frame(width: 7, height: 7).padding(.top, 6)
                .accessibilityHidden(true)
            Image(systemName: Self.symbol(note.subject)).frame(width: 16).foregroundStyle(.secondary).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(note.title).appFont(.body, weight: note.unread ? .semibold : .regular).lineLimit(2)
                HStack(spacing: 6) {
                    Text(note.repository).lineLimit(1)
                    Text(DevWeb.relative(note.updatedAt))
                    if note.reason.isActionable { DevPullTag(text: note.reason.title, color: .orange) }
                }
                .appFont(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if isBusy { ProgressView().controlSize(.small) }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(note.unread ? "Unread. " : "")\(note.title), \(note.repository), \(note.reason.title)")
        .onHover { hovering = $0 }
    }

    static func symbol(_ subject: DevNotificationSubject) -> String {
        switch subject {
        case .pullRequest: "arrow.triangle.pull"
        case .issue: "exclamationmark.circle"
        case .commit: "smallcircle.filled.circle"
        case .release: "tag"
        case .checkSuite: "checkmark.seal"
        case .discussion: "bubble.left.and.bubble.right"
        case .securityAlert: "exclamationmark.shield"
        case .other: "bell"
        }
    }
}

import AppKit
import DevMateCore
import SwiftUI

/// Puts the work-item lightbox over the Projects view: a panel up to 90% of
/// its width and height, as wide as the item's columns need, centred over a
/// dimmed backdrop, with Back, Forward, a
/// trail of every item it has shown and "Open in Projects". Return or a
/// double-click on a row opens it.
struct WorkLightboxHost: ViewModifier {
    @ObservedObject var model: ProjectsModel
    /// False where the app hosts the lightbox over its whole window instead.
    var isEnabled = true

    func body(content: Content) -> some View {
        let isOpen = isEnabled && (model.lightbox != nil || model.mapLightbox != nil)
        content
            // VoiceOver stays inside the lightbox while it is up.
            .accessibilityHidden(isOpen)
            .overlay {
                if isEnabled, let history = model.lightbox {
                    WorkLightboxOverlay(model: model, history: history)
                        .transition(.opacity)
                } else if isEnabled, let id = model.mapLightbox {
                    WorkMapLightbox(model: model, id: id).transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: isOpen)
    }
}

private struct WorkLightboxOverlay: View {
    @ObservedObject var model: ProjectsModel
    let history: LightboxHistory<WorkItem.ID>

    @FocusState private var panelFocused: Bool
    @AccessibilityFocusState private var voiceOverCrumb: Int?

    private var current: WorkItem.ID { history.current }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // The backdrop takes clicks, not focus, and VoiceOver skips it.
                Color.black.opacity(0.35)
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeLightbox() }
                    .accessibilityHidden(true)
                panel
                    .frame(width: panelWidth(in: geo.size.width), height: geo.size.height * 0.9)
            }
        }
    }

    /// As wide as the item's columns are worth, up to 90% of the window, so
    /// a large display leaves the view behind showing rather than gutters
    /// inside the panel.
    private func panelWidth(in width: CGFloat) -> CGFloat {
        let hasDiscussion = !(model.lightboxItem(current)?.comments ?? []).isEmpty
        return min(width * 0.9, LightboxColumns.naturalWidth(hasDiscussion: hasDiscussion))
    }

    private var panel: some View {
        VStack(spacing: 0) {
            chrome
            Divider()
            WorkItemLightboxDetail(model: model, id: current)
                .id(current)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
        .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
        // A link to another of the provider's items opens inside, joining
        // the trail; any other web address goes to the browser.
        .environment(\.openURL, OpenURLAction { url in
            if model.lightboxOpen(url) { return .handled }
            return ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction(url) : .discarded
        })
        .focusable()
        .focusEffectDisabled()
        .focused($panelFocused)
        .onAppear {
            // After the overlay is in the window, or the focus request is lost.
            DispatchQueue.main.async {
                panelFocused = true
                voiceOverCrumb = history.index
            }
        }
        .onExitCommand { model.closeLightbox() }
        // Escape closes it from anywhere inside, a text field included, and
        // Command-[ and Command-] move through the trail.
        .background {
            Group {
                Button("Close") { model.closeLightbox() }.keyboardShortcut(.cancelAction)
                Button("Back") { model.lightboxBack() }.keyboardShortcut("[", modifiers: .command)
                Button("Forward") { model.lightboxForward() }.keyboardShortcut("]", modifiers: .command)
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("Lightbox, \(model.lightboxTitle(current))")
    }

    private var chrome: some View {
        HStack(spacing: 8) {
            ControlGroup {
                Button { model.lightboxBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(!history.canGoBack)
                    .help("Back (⌘[)")
                Button { model.lightboxForward() } label: { Label("Forward", systemImage: "chevron.right") }
                    .disabled(!history.canGoForward)
                    .help("Forward (⌘])")
            }
            .labelStyle(.iconOnly)
            .fixedSize()

            breadcrumbs.frame(maxWidth: .infinity, alignment: .leading)

            Button { model.showInList(current) } label: {
                Label("Open in Projects", systemImage: "checklist")
            }
            .help("Close the lightbox and select this \(model.vocabulary.itemNoun.lowercased()) in the list")

            Button { model.closeLightbox() } label: { Label("Close", systemImage: "xmark") }
                .labelStyle(.iconOnly)
                .help("Close (Esc)")
                .accessibilityLabel("Close lightbox")
        }
        .controlSize(.regular)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// Every item in the trail. The current one is bold; items ahead of it,
    /// which Forward returns to, are dimmed.
    private var breadcrumbs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(history.entries.enumerated()), id: \.offset) { position, id in
                        if position > 0 {
                            Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                        crumb(id, at: position).id(position)
                    }
                }
                .padding(.vertical, 2)
            }
            .onChange(of: history.index) { _, index in
                withAnimation { proxy.scrollTo(index, anchor: .trailing) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Breadcrumbs")
    }

    private func crumb(_ id: WorkItem.ID, at position: Int) -> some View {
        let isCurrent = position == history.index
        let title = model.lightboxTitle(id)
        return Button { model.showLightboxCrumb(at: position) } label: {
            HStack(spacing: 4) {
                Image(systemName: "checklist")
                Text(title).lineLimit(1).truncationMode(.tail)
            }
            .devFont(.callout, weight: isCurrent ? .semibold : .regular)
            .foregroundStyle(isCurrent ? AnyShapeStyle(.primary)
                             : position > history.index ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
            .frame(maxWidth: 280, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .disabled(isCurrent)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isCurrent ? [.isSelected, .isHeader] : [])
        .accessibilityFocused($voiceOverCrumb, equals: position)
    }
}

/// One item laid out for the lightbox: a header with its actions, a strip of
/// the fields read most, then the description, the comments and every field
/// spread across the width by `LightboxColumnsView`.
struct WorkItemLightboxDetail: View {
    @ObservedObject var model: ProjectsModel
    let id: WorkItem.ID

    private var words: ProjectsVocabulary { model.vocabulary }

    var body: some View {
        if let item = model.lightboxItem(id) {
            let parts = WorkItemParts(model: model, item: item, links: model.lightboxLinks[id] ?? [],
                                      isFull: model.isLightboxFull(id), isLoading: model.lightboxLoading.contains(id),
                                      error: model.lightboxErrors[id], relations: model.lightboxRelations[id] ?? [],
                                      attachments: model.lightboxAttachments[id] ?? [], inLightbox: true)
            VStack(spacing: 0) {
                header(item, parts: parts)
                Divider()
                summary(item)
                Divider()
                LightboxColumnsView(hasDiscussion: !(item.comments ?? []).isEmpty) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            WorkStateIcon(item: item)
                            Text(item.title).devFont(.title3, weight: .semibold).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(parts.subtitle).devFont(.caption).foregroundStyle(.secondary)
                        parts.errorLine
                        parts.breadcrumb
                        Divider()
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
                } discussion: {
                    VStack(alignment: .leading, spacing: 12) { parts.comments }
                } composer: {
                    if model.features.contains(.comment) && parts.isFull { CommentComposer(model: model, item: item) }
                } side: {
                    parts.metadataStacked
                }
            }
        } else if let error = model.lightboxErrors[id] {
            ContentUnavailableView {
                Label("Couldn't Open \(model.lightboxTitle(id))", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { model.loadLightboxItem(id) }
            }
        } else {
            ProgressView("Reading \(model.lightboxTitle(id))…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ item: WorkItem, parts: WorkItemParts) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: "#\(item.number)")
                .devFont(.title3, weight: .bold)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let kind = item.kind {
                WorkKindBadge(kind: kind)
            }
            Text(item.container).devFont(.callout).foregroundStyle(.secondary)
            Spacer()
            if model.isWorking || model.lightboxLoading.contains(id) { ProgressView().controlSize(.small) }
            parts.laneButton
            DevAgentButton(context: model.agentContext(item), send: model.onSendToAgent)
            Button {
                WorkLinks.copy(item.url, url: item.url)
            } label: {
                Label("Copy Link", systemImage: "link")
            }
            .labelStyle(.iconOnly)
            .help("Copy link")
            Button {
                WorkLinks.open(item.url)
            } label: {
                Label("Open in Browser", systemImage: "globe")
            }
            .labelStyle(.iconOnly)
            .help("Open on \(words.siteName)")
            parts.editButton
            parts.closeControl
        }
        .buttonStyle(.bordered)
        .disabled(model.isWorking)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// State, people, plan, tags and dates on one line, so the lightbox says
    /// where the item is at before any scrolling.
    private func summary(_ item: WorkItem) -> some View {
        WidgetFlowLayout(spacing: 8) {
            WorkStateBadge(item: item)
            Label(item.people.isEmpty ? "Unassigned" : item.people.map(\.display).joined(separator: ", "),
                  systemImage: "person.crop.circle")
                .foregroundStyle(item.people.isEmpty ? .secondary : .primary)
                .accessibilityLabel("\(words.person) \(item.people.isEmpty ? "nobody" : item.people.map(\.display).joined(separator: ", "))")
            if let priority = item.priority {
                Label("Priority \(priority)", systemImage: "flag").foregroundStyle(.secondary)
            }
            if let area = item.area {
                Label(area.split(separator: "\\").last.map(String.init) ?? area, systemImage: "square.stack.3d.up")
                    .foregroundStyle(.secondary).help(area)
            }
            if let plan = item.plan {
                Label(plan.title, systemImage: "calendar.badge.clock").foregroundStyle(.secondary)
            }
            if let due = item.dueDate {
                Label("Due \(due.formatted(date: .abbreviated, time: .omitted))", systemImage: "calendar")
                    .foregroundStyle(WorkDue.isOverdue(item) ? Color.red : Color.secondary)
            }
            ForEach(item.tags) { TagChip(tag: $0) }
            if let created = item.createdAt {
                Text("Created \(WorkTime.relative(created))\(item.author.map { " by \($0.display)" } ?? "")")
                    .foregroundStyle(.secondary)
                    .help(created.formatted(date: .complete, time: .shortened))
            }
            if let updated = item.updatedAt {
                Text("Updated \(WorkTime.relative(updated))")
                    .foregroundStyle(.secondary)
                    .help(updated.formatted(date: .complete, time: .shortened))
            }
        }
        .devFont(.callout)
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

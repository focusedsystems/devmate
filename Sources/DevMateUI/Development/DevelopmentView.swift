import AppKit
import DevMateCore
import DevMateGit
@preconcurrency import MarkdownUI
import SwiftUI

/// The Development tab: a segment switch in the toolbar over Repos, Pulls,
/// Commits, Pipelines and Skills, showing what the provider declares.
public struct DevelopmentView: View {
    @ObservedObject private var model: DevelopmentModel
    private let onRefresh: (() -> Void)?
    private let showsNavigation: Bool
    private let controls: DevMateControlsPlacement
    private let pullFilters: AnyView?
    @Environment(\.devMateLightboxInWindow) private var lightboxInWindow
    @Environment(\.devMateGraphsButtonHidden) private var graphsButtonHidden

    /// The lists read themselves again every two minutes and when the window
    /// becomes key, and the view has no refresh button. `onRefresh` replaces
    /// that read, for an app that refreshes more than this tab.
    /// `showsNavigation: false` leaves out the segment bar, for an app that
    /// supplies its own control and sets `model.segment` itself.
    /// `controls` says whose search field filters the lists: this view's, in
    /// the toolbar, or with `.paneWithoutSearch` the app's own, which drives
    /// `model.search`. The views switch and the actions are in the window's
    /// toolbar either way.
    /// `pullFilters` leads the Pulls filter bar, for an app's own filters such
    /// as a host switch; build them from `DevFilterChip` so they match.
    public init(model: DevelopmentModel, onRefresh: (() -> Void)? = nil, showsNavigation: Bool = true,
                controls: DevMateControlsPlacement = .windowToolbar, pullFilters: AnyView? = nil) {
        self.pullFilters = pullFilters
        self.model = model
        self.onRefresh = onRefresh
        self.showsNavigation = showsNavigation
        self.controls = controls
    }

    public var body: some View {
        placed
            .focusedSceneValue(\.developmentModel, model)
            .onAppear { model.load() }
            .onChange(of: model.segment) { _, segment in model.load(segment) }
            .task { await keepFresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                // Another window of the app becoming key is not this view's concern.
                guard (note.object as? NSWindow)?.isVisible == true else { return }
                refresh(olderThan: 30)
            }
    }

    /// The views switch sits in the window's toolbar beside Back and
    /// Forward, and the actions at its right, at every placement, as
    /// FleetMate had them: the tab adds no row of its own above its lists.
    /// The placements differ only in whose search field filters the lists.
    @ViewBuilder
    private var placed: some View {
        if controls.showsOwnSearch {
            pane
                .toolbar { toolbar }
                .searchable(text: $model.search, placement: .toolbar, prompt: searchPrompt)
                .onSubmit(of: .search) { submitSearch() }
        } else {
            pane.toolbar { toolbar }
        }
    }

    private var pane: some View {
        VStack(spacing: 0) {
            DevelopmentWidgetsStrip(model: model)
            DevChartFilterBar(model: model)
            content
        }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) { LinkedItemBanner(model: model) }
            .actionErrorBanner($model.actionError)
            .environment(\.devOpenItem, DevOpenItemAction { [weak model] url in model?.openInLightbox(url) ?? false })
            .modifier(DevLightboxHost(model: model, isEnabled: !lightboxInWindow))
    }

    private func submitSearch() {
        if model.segment == .repos { RepoWorkspaceView.submitSearch(model.search, model: model.repos) }
    }

    private func refresh(olderThan age: TimeInterval) {
        if let onRefresh { onRefresh() } else { model.refreshIfOlder(than: age) }
    }

    private func keepFresh() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, NSApp.isActive else { continue }
            refresh(olderThan: 90)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.segment {
        case .repos: RepoWorkspaceView(model: model.repos, searchText: model.search)
        case .pullRequests: DevPullsView(model: model, leadingFilters: pullFilters)
        case .commits: DevCommitsView(model: model)
        case .pipelines: DevPipelinesView(model: model)
        case .skills: DevSkillsView(model: model)
        }
    }

    private var searchPrompt: String {
        switch model.segment {
        case .repos: return "Filter files, Return searches contents"
        case .pullRequests: return "Filter pull requests"
        case .commits: return "Filter commits"
        case .pipelines: return "Filter runs"
        case .skills: return "Filter skills"
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // The views, always shown rather than in a menu.
        if showsNavigation {
            ToolbarItemGroup(placement: .navigation) {
                DevSegmentBar(selection: $model.segment, segments: model.segments)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if !graphsButtonHidden { DevelopmentGraphsButton() }
            DevInboxButton(model: model)
            model.slots.toolbar()
        }
    }
}

// MARK: - Shared

enum DevWeb {
    /// Opens only http(s), since addresses come from the host.
    static func open(_ address: String?) {
        guard let address, let url = URL(string: address),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Told what was just copied, for an app that previews it. Set by the
    /// development model's `onCopied`.
    @MainActor static var copied: (@MainActor (String) -> Void)?

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if let copied = MainActor.assumeIsolated({ Self.copied }) { MainActor.assumeIsolated { copied(text) } }
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "" }
        let total = Int(seconds)
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        return "\(total / 3600)h \((total % 3600) / 60)m"
    }
}

/// The detail column while nothing in the list is selected, so the list
/// keeps its width instead of filling the window, as Mail's "No Message
/// Selected" does.
struct DevNothingSelected: View {
    let title: String
    let systemImage: String
    let detail: String

    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(detail))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// How much was read, when, and what failed, in the corner of a list.
struct DevLoadFooter: View {
    let isLoading: Bool
    let loadedAt: Date?
    let errors: [String]
    let count: String

    var body: some View {
        HStack(spacing: 6) {
            if isLoading { ProgressView().controlSize(.mini) }
            if !errors.isEmpty {
                Label("\(errors.count) failed", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .help(errors.joined(separator: "\n"))
            }
            Text(count)
            if let loadedAt { Text("· \(DevWeb.relative(loadedAt))") }
        }
        .appFont(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .padding(8)
    }
}

/// Markdown from a host. A link opens only when it is http(s), and an image
/// loads only when the provider allows its address.
struct DevMarkdown: View {
    let content: String
    let provider: any DevelopmentProvider
    var emptyText = "No description."
    @Environment(\.devOpenItem) private var openItem

    var body: some View {
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(emptyText).appFont(.body).foregroundStyle(.secondary)
        } else {
            let allows: @Sendable (URL?) -> Bool = { [provider] in provider.allowsImage($0) }
            Markdown(content)
                .markdownTheme(.basic)
                .markdownImageProvider(AllowlistedImageProvider(allows: allows, note: "Images load only from the host's own upload addresses."))
                .markdownInlineImageProvider(AllowlistedInlineImageProvider(allows: allows))
                .textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .discarded }
                    return openItem(url) ? .handled : .systemAction(url)
                })
        }
    }
}

/// Opens a link to a pull request or run in the lightbox, or says it cannot.
private struct DevLightboxInWindowKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set by an app that puts the Development and Projects lightboxes over
    /// its whole window with `devMateLightboxes(development:projects:)`, so
    /// the views do not also put them over themselves.
    public var devMateLightboxInWindow: Bool {
        get { self[DevLightboxInWindowKey.self] }
        set { self[DevLightboxInWindowKey.self] = newValue }
    }
}

public extension View {
    /// Puts the Development and Projects lightboxes over this view, the
    /// window's root, so they cover the whole window the way FleetMate's
    /// does, any agent dock included. Views inside stop hosting their own.
    func devMateLightboxes(development: DevelopmentModel?, projects: ProjectsModel?) -> some View {
        modifier(DevMateWindowLightboxes(development: development, projects: projects))
    }
}

private struct DevMateWindowLightboxes: ViewModifier {
    let development: DevelopmentModel?
    let projects: ProjectsModel?

    func body(content: Content) -> some View {
        content
            .environment(\.devMateLightboxInWindow, true)
            .modifier(OptionalDevLightbox(model: development))
            .modifier(OptionalWorkLightbox(model: projects))
    }
}

private struct OptionalDevLightbox: ViewModifier {
    let model: DevelopmentModel?
    func body(content: Content) -> some View {
        if let model { content.modifier(DevLightboxHost(model: model)) } else { content }
    }
}

private struct OptionalWorkLightbox: ViewModifier {
    let model: ProjectsModel?
    func body(content: Content) -> some View {
        if let model { content.modifier(WorkLightboxHost(model: model)) } else { content }
    }
}

struct DevOpenItemAction {
    let handler: @MainActor @Sendable (URL) -> Bool
    @MainActor func callAsFunction(_ url: URL) -> Bool { handler(url) }
}

private struct DevOpenItemKey: EnvironmentKey {
    static let defaultValue = DevOpenItemAction { _ in false }
}

extension EnvironmentValues {
    var devOpenItem: DevOpenItemAction {
        get { self[DevOpenItemKey.self] }
        set { self[DevOpenItemKey.self] = newValue }
    }
}

/// Long read-only text, such as a run's log, in a native text view.
struct DevLogTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            view.textContainerInset = NSSize(width: 8, height: 8)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
        view.scrollToEndOfDocument(nil)
    }
}

// MARK: - Skills

/// The agent skills in each repository and in the person's own folder,
/// grouped by where they come from, beside the selected one's SKILL.md.
struct DevSkillsView: View {
    @ObservedObject var model: DevelopmentModel
    @AppStorage("devmate.development.skillsDetailShare") private var fraction = 0.0
    @State private var kind: SkillCatalog.Kind?

    /// The skills, hooks and standards shown, narrowed by the kind chips.
    private var shown: [SkillCatalog.Skill] { model.visibleSkills.filter { kind == nil || $0.kind == kind } }

    var body: some View {
        DetailSplitView(fraction: $fraction, showsDetail: true, minLeading: 320, minTrailing: 320) {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    DevFilterChip(title: "All", count: model.visibleSkills.count, isOn: kind == nil) { kind = nil }
                    ForEach(SkillCatalog.Kind.allCases, id: \.self) { each in
                        let count = model.visibleSkills.filter { $0.kind == each }.count
                        if count > 0 || kind == each {
                            DevFilterChip(title: each.rawValue, count: count, isOn: kind == each) { kind = kind == each ? nil : each }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .splitSidebarFit()
                HStack(spacing: 6) {
                    Text("\(shown.count) items").monospacedDigit()
                    Spacer(minLength: 0)
                    DevCheckedLabel(loadedAt: model.skills.loadedAt, isLoading: model.skills.isLoading)
                }
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                list
            }
        } trailing: {
            if let skill = model.skill {
                DevSkillDetail(skill: skill, provider: model.provider)
            } else {
                DevNothingSelected(title: "No Skill Selected", systemImage: "wand.and.stars",
                                   detail: "Choose a skill, hook or standard to read it.")
            }
        }
    }

    /// Repositories' skills under each repository's name, the person's own last.
    private var groups: [(source: String, skills: [SkillCatalog.Skill])] {
        var order: [String] = []
        var found: [String: [SkillCatalog.Skill]] = [:]
        for skill in shown {
            if found[skill.source] == nil { order.append(skill.source) }
            found[skill.source, default: []].append(skill)
        }
        let sorted = order.sorted { lhs, rhs in
            if (lhs == SkillCatalog.userSource) != (rhs == SkillCatalog.userSource) { return rhs == SkillCatalog.userSource }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        return sorted.map { ($0, (found[$0] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
    }

    private var list: some View {
        let rows = shown
        return List(selection: $model.selectedSkill) {
            ForEach(groups, id: \.source) { group in
                Section {
                    ForEach(group.skills) { skill in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Image(systemName: skill.kind.symbol).foregroundStyle(.secondary).frame(width: 14)
                                Text(skill.name).appFont(.body, weight: .medium)
                                if !skill.files.isEmpty {
                                    Text("\(skill.files.count) \(skill.files.count == 1 ? "file" : "files")")
                                        .appFont(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if !skill.description.isEmpty {
                                Text(skill.description).appFont(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(skill.id)
                    }
                } header: {
                    Text(group.source == SkillCatalog.userSource ? "This Mac" : group.source)
                        .appFont(.caption, weight: .semibold)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: SkillCatalog.Skill.ID.self) { ids in
            if let skill = rows.first(where: { ids.contains($0.id) }) {
                Button(skill.kind == .skill ? "Open SKILL.md" : "Open") { GitFilesPanel.openInTextEditor(skill.file) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([skill.file]) }
                Divider()
                Button("Copy Path") { DevWeb.copy(skill.file.path) }
                if skill.kind == .skill { Button("Copy Command (/\(skill.name))") { DevWeb.copy("/" + skill.name) } }
            }
        } primaryAction: { ids in
            if let skill = rows.first(where: { ids.contains($0.id) }) { GitFilesPanel.openInTextEditor(skill.file) }
        }
        .onCopyCommand {
            guard let skill = model.skill else { return [] }
            return [NSItemProvider(object: skill.file.path as NSString)]
        }
        .overlay {
            if rows.isEmpty, !model.skills.isLoading {
                ContentUnavailableView("No Skills", systemImage: "wand.and.stars",
                                       description: Text("No SKILL.md in the repositories' .claude/skills or .agents/skills, or in ~/.claude/skills."))
            }
        }
    }
}

/// One skill: its name and where it comes from, its path and summary, how to
/// call it, then its SKILL.md.
private struct DevSkillDetail: View {
    let skill: SkillCatalog.Skill
    let provider: any DevelopmentProvider
    @State private var text = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(skill.name).appFont(.title3, weight: .semibold)
                    Text("\(skill.kind.singular) · " + (skill.source == SkillCatalog.userSource ? "this Mac" : skill.source))
                        .appFont(.caption, weight: .medium)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                    Spacer()
                    Button("Open") { GitFilesPanel.openInTextEditor(skill.file) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([skill.file]) }
                }
                Text(skill.location)
                    .appFont(.caption, design: .monospaced)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if !skill.description.isEmpty {
                    Text(skill.description).appFont(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if skill.kind == .skill {
                    HStack(spacing: 6) {
                        Image(systemName: "terminal").foregroundStyle(.secondary)
                        Text("In an agent session: /\(skill.name)").appFont(.callout, design: .monospaced).textSelection(.enabled)
                    }
                }
                if !skill.files.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Files").appFont(.headline)
                        ForEach(skill.files, id: \.self) { name in
                            HStack(spacing: 6) {
                                Image(systemName: "doc").foregroundStyle(.secondary)
                                Text(name).appFont(.callout, design: .monospaced).textSelection(.enabled)
                                Spacer(minLength: 4)
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting(
                                        [skill.file.deletingLastPathComponent().appendingPathComponent(name)])
                                }
                                .buttonStyle(.borderless)
                                .appFont(.caption)
                            }
                        }
                    }
                }
                Divider()
                if skill.kind == .hook {
                    Text(text.isEmpty ? "The hook is empty." : text)
                        .appFont(.callout, design: .monospaced)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    DevMarkdown(content: text, provider: provider,
                                emptyText: skill.kind == .skill ? "SKILL.md is empty." : "The file is empty.")
                        .frame(maxWidth: 900, alignment: .leading)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: skill.id) {
            let file = skill.file
            let isSkill = skill.kind == .skill
            text = await DevelopmentModel.offMain {
                let raw = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                return isSkill ? SkillCatalog.body(of: raw) : raw
            }
        }
    }
}

extension SkillCatalog.Kind {
    var symbol: String {
        switch self {
        case .skill: "wand.and.stars"
        case .hook: "link"
        case .standard: "checklist"
        }
    }
}

import AppKit
import DevMateCore
import DevMateGit
import SwiftUI

/// The commits a lightbox can step through, and the one it shows.
@MainActor
final class CommitLightboxModel: ObservableObject {
    enum Phase {
        case loading
        case ready(CommitDetail, DiffPatch)
        case failed(String)
    }

    let commits: [RepoCommit]
    @Published private(set) var index: Int
    @Published private(set) var phase: Phase = .loading
    private let source: ChangesSource
    private var task: Task<Void, Never>?

    init(commits: [RepoCommit], showing sha: String, source: ChangesSource) {
        self.commits = commits
        index = commits.firstIndex { $0.sha == sha } ?? 0
        self.source = source
        load()
    }

    var commit: RepoCommit { commits[index] }
    func canStep(_ delta: Int) -> Bool { commits.indices.contains(index + delta) }

    func step(_ delta: Int) {
        guard canStep(delta) else { return }
        index += delta
        load()
    }

    func load() {
        task?.cancel()
        phase = .loading
        let source = source, sha = commit.sha
        task = Task { [weak self] in
            let result: Phase
            do {
                let detail = try await source.commit(sha)
                let patch = await DevelopmentModel.offMain { DiffParser.parse(detail.diff) }
                result = .ready(detail, patch)
            } catch {
                result = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            // A slower read of a commit already stepped past says nothing now.
            guard !Task.isCancelled, let self, self.commit.sha == sha else { return }
            self.phase = result
        }
    }

    func stop() { task?.cancel() }
}

/// One commit over the whole window: 90% of its width and height on a dimmed
/// backdrop, as the Development tabs show one. The Changes column is too
/// narrow to hold it, so it is a window of its own laid over the app's.
@MainActor
final class CommitLightbox {
    private var panel: CommitLightboxPanel?
    private var model: CommitLightboxModel?
    private var notes: [NSObjectProtocol] = []

    /// The radius of a window's corners, so the backdrop stays inside them.
    static let windowCorner: CGFloat = 26

    func show(_ commit: RepoCommit, of commits: [RepoCommit], source: ChangesSource, over parent: NSWindow?) {
        guard let parent = parent ?? NSApp.keyWindow else { return }
        close(animated: false)
        let model = CommitLightboxModel(commits: commits, showing: commit.sha, source: source)
        let panel = makePanel(model, frame: parent.frame,
                              corner: parent.styleMask.contains(.fullScreen) ? 0 : Self.windowCorner)
        panel.appearance = parent.effectiveAppearance
        (self.panel, self.model) = (panel, model)
        observe(parent)
        panel.alphaValue = 0
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
    }

    func close(animated: Bool = true) {
        guard let panel else { return }
        self.panel = nil
        model?.stop()
        model = nil
        notes.forEach(NotificationCenter.default.removeObserver)
        notes = []
        let parent = panel.parent
        if panel.isKeyWindow { parent?.makeKey() }
        let end = { @MainActor in
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.close()
        }
        guard animated, panel.isVisible else { end(); return }
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { end() }
        }
    }

    /// Without showing it, so a test can draw it.
    func makePanel(_ model: CommitLightboxModel, frame: NSRect, corner: CGFloat) -> CommitLightboxPanel {
        let panel = CommitLightboxPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.dismiss = { [weak self] in self?.close() }
        let host = NSHostingController(rootView: CommitLightboxView(model: model, corner: corner) { [weak self] in self?.close() })
        host.sizingOptions = []
        panel.contentViewController = host
        panel.setFrame(frame, display: false)
        return panel
    }

    private func observe(_ parent: NSWindow) {
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (CommitLightbox, NSWindow) -> Void) {
            notes.append(NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self, weak parent] _ in
                MainActor.assumeIsolated { if let self, let parent { act(self, parent) } }
            })
        }
        on(NSWindow.didResizeNotification) { box, parent in box.panel?.setFrame(parent.frame, display: true) }
        on(NSWindow.willCloseNotification) { box, _ in box.close(animated: false) }
    }
}

final class CommitLightboxPanel: NSPanel {
    var dismiss: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// ⌘W closes the lightbox, never the window or lane under it.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            dismiss?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { dismiss?() } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { dismiss?() }
}

struct CommitLightboxView: View {
    @ObservedObject var model: CommitLightboxModel
    let corner: CGFloat
    let close: () -> Void
    @State private var opened = Date()

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(Color.black.opacity(0.35))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // The second click of a double-click on the row lands here.
                        if Date().timeIntervalSince(opened) > NSEvent.doubleClickInterval { close() }
                    }
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    chrome
                    Divider()
                    CommitDetailPane(model: model).id(model.commit.sha)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
                .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
                .frame(width: geo.size.width * 0.9, height: geo.size.height * 0.9)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityLabel("Commit \(model.commit.shortSha), \(model.commit.subject)")
            }
        }
        .ignoresSafeArea()
    }

    private var chrome: some View {
        HStack(spacing: 8) {
            ControlGroup {
                Button { model.step(-1) } label: { Label("Newer Commit", systemImage: "chevron.up") }
                    .keyboardShortcut(.upArrow, modifiers: [.control, .command])
                    .disabled(!model.canStep(-1))
                    .help("Newer commit (⌃⌘↑)")
                Button { model.step(1) } label: { Label("Older Commit", systemImage: "chevron.down") }
                    .keyboardShortcut(.downArrow, modifiers: [.control, .command])
                    .disabled(!model.canStep(1))
                    .help("Older commit (⌃⌘↓)")
            }
            .labelStyle(.iconOnly)
            .fixedSize()
            Text("Commit \(model.index + 1) of \(model.commits.count)")
                .monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button(action: close) { Label("Close", systemImage: "xmark") }
                .labelStyle(.iconOnly)
                .help("Close (Esc)")
        }
        .controlSize(.regular)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// The commit's message and facts, then every file it changed.
struct CommitDetailPane: View {
    @ObservedObject var model: CommitLightboxModel
    @AppStorage(DiffLayout.storageKey) private var layout: DiffLayout = .split
    @State private var copied = false

    /// A file with more lines than this opens closed, so a commit of
    /// generated files opens at once.
    static let longFile = 1500

    private var detail: CommitDetail? { if case .ready(let detail, _) = model.phase { detail } else { nil } }

    var body: some View {
        ScrollView {
            // Files are drawn as they are scrolled to.
            LazyVStack(alignment: .leading, spacing: 12) {
                header
                facts
                if let body = detail?.body, !body.isEmpty {
                    Text(body).textSelection(.enabled)
                        .frame(maxWidth: 960, alignment: .leading)
                        .padding(.top, 4)
                }
                Divider().padding(.vertical, 4)
                changes
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(model.commit.subject).font(.title2.weight(.semibold)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                DevWeb.copy(model.commit.sha)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                Label(copied ? "Copied" : "Copy SHA", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .help("Copy the full SHA")
            if let page = detail?.webAddress {
                Button { DevWeb.open(page) } label: { Label("Open in Browser", systemImage: "globe") }
                    .help("Open the commit on its host. It has a page there once it is pushed.")
            }
        }
    }

    private var facts: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
            fact("Commit") { Text(model.commit.sha).monospaced() }
            fact("Author") { Text(person(model.commit.author, model.commit.date) + (model.commit.email.isEmpty ? "" : " \u{00B7} \(model.commit.email)")) }
            if let detail {
                if !detail.committer.isEmpty, detail.committer != detail.commit.author || detail.committedAt != detail.commit.date {
                    fact("Committed") { Text(person(detail.committer, detail.committedAt)) }
                }
                if !detail.refs.isEmpty { fact("Branches and tags") { Text(detail.refs.joined(separator: ", ")) } }
                if !detail.parents.isEmpty {
                    fact(detail.parents.count == 1 ? "Parent" : "Parents") {
                        Text(detail.parents.map { String($0.prefix(10)) }.joined(separator: ", ")).monospaced()
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func fact(_ name: String, @ViewBuilder value: () -> some View) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            value()
        }
    }

    private func person(_ name: String, _ date: Date?) -> String {
        guard let date else { return name }
        return name + ", " + date.formatted(date: .long, time: .shortened)
    }

    @ViewBuilder
    private var changes: some View {
        switch model.phase {
        case .loading:
            ProgressView("Reading the changes…").frame(maxWidth: .infinity).padding(.top, 40)
        case .failed(let message):
            ContentUnavailableView {
                Label("Could Not Read the Commit", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.load() }
            }
        case .ready(let detail, let patch):
            HStack(spacing: 8) {
                Text("\(patch.files.count) \(patch.files.count == 1 ? "file" : "files") changed").font(.headline)
                Text("+\(patch.files.reduce(0) { $0 + $1.insertions })").foregroundStyle(ChangeColors.addition)
                Text("\u{2212}\(patch.files.reduce(0) { $0 + $1.deletions })").foregroundStyle(ChangeColors.deletion)
                Spacer()
                Picker("Diff Layout", selection: $layout) {
                    Label("Side by Side", systemImage: "rectangle.split.2x1").tag(DiffLayout.split)
                    Label("Inline", systemImage: "rectangle.grid.1x2").tag(DiffLayout.inline)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .labelsHidden()
                .fixedSize()
                .help("Show changes side by side or inline")
            }
            .monospacedDigit()
            if detail.parents.count > 1 {
                Text("A merge, shown against its first parent.").font(.callout).foregroundStyle(.secondary)
            }
            if detail.withheldFiles > 0 {
                Label("\(detail.withheldFiles) \(detail.withheldFiles == 1 ? "file" : "files") withheld by this app.", systemImage: "eye.slash")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(patch.files) { file in
                DevPullDiffFile(file: file, layout: layout,
                                startsExpanded: file.hunks.reduce(0) { $0 + $1.lines.count } <= Self.longFile)
            }
            if detail.isCut {
                Text("This commit is too long to show in full. Open it in the browser to see the rest.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Opens a commit from the inspector's list in the lightbox.
struct OpenCommitAction {
    let open: @MainActor (RepoCommit, [RepoCommit]) -> Void
    @MainActor func callAsFunction(_ commit: RepoCommit, of commits: [RepoCommit]) { open(commit, commits) }
}

extension EnvironmentValues {
    @Entry var openCommit: OpenCommitAction?
}

/// Where the pane under the file list is on screen: what the Quick Look
/// window grows out of, and which window a lightbox covers.
@MainActor
final class ChangesPaneAnchor {
    fileprivate(set) weak var view: NSView?

    var window: NSWindow? { view?.window }

    /// The pane's visible part, in screen coordinates.
    var screenFrame: NSRect? {
        guard let view, let window = view.window, window.isVisible, !view.isHiddenOrHasHiddenAncestor else { return nil }
        let shown = view.convert(view.visibleRect, to: nil)
        return shown.width > 1 && shown.height > 1 ? window.convertToScreen(shown) : nil
    }
}

struct ChangesPaneAnchorView: NSViewRepresentable {
    let anchor: ChangesPaneAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

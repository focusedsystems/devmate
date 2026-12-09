import AppKit
import DevMateCore
import SwiftUI

/// Puts the lightbox over the Development view: a panel 90% of its width and
/// height, centred over a dimmed backdrop, with Back, Forward and a trail of
/// every place it has shown. A double-click in Pulls or Pipelines opens it,
/// and a link to a pull request or run clicked inside adds to its trail.
struct DevLightboxHost: ViewModifier {
    @ObservedObject var model: DevelopmentModel
    /// False where the app hosts the lightbox over its whole window instead.
    var isEnabled = true

    func body(content: Content) -> some View {
        let isOpen = isEnabled && model.lightbox != nil
        content
            // VoiceOver stays inside the lightbox while it is up.
            .accessibilityHidden(isOpen)
            .overlay {
                if isEnabled, let history = model.lightbox {
                    DevLightboxOverlay(model: model, history: history)
                        .environment(\.devOpenItem, DevOpenItemAction { [weak model] url in
                            model?.openInLightbox(url) ?? false
                        })
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: isOpen)
    }
}

private struct DevLightboxOverlay: View {
    @ObservedObject var model: DevelopmentModel
    let history: LightboxHistory<DevLightboxItem>

    @FocusState private var panelFocused: Bool
    @AccessibilityFocusState private var voiceOverCrumb: Int?

    private var current: DevLightboxItem { history.current }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // The backdrop takes clicks, not focus, and VoiceOver skips it.
                Color.black.opacity(0.35)
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeLightbox() }
                    .accessibilityHidden(true)
                panel
                    .frame(width: geo.size.width * 0.9, height: geo.size.height * 0.9)
            }
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            chrome
            Divider()
            DevLightboxDestination(model: model, item: current)
                .id(current)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
        .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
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
                Label("Open in \(homeTitle)", systemImage: homeSymbol)
            }
            .help("Close the lightbox and show this in \(homeTitle)")

            Button { model.closeLightbox() } label: { Label("Close", systemImage: "xmark") }
                .labelStyle(.iconOnly)
                .help("Close (Esc)")
                .accessibilityLabel("Close lightbox")
        }
        .controlSize(.regular)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// Every place in the trail. The current one is bold; places ahead of it,
    /// which Forward returns to, are dimmed.
    private var breadcrumbs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(history.entries.enumerated()), id: \.offset) { position, item in
                        if position > 0 {
                            Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                        crumb(item, at: position).id(position)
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

    private func crumb(_ item: DevLightboxItem, at position: Int) -> some View {
        let isCurrent = position == history.index
        let title = model.lightboxTitle(item)
        return Button { model.showLightboxCrumb(at: position) } label: {
            HStack(spacing: 4) {
                Image(systemName: Self.symbol(for: item))
                Text(title).lineLimit(1).truncationMode(.tail)
            }
            .appFont(.callout, weight: isCurrent ? .semibold : .regular)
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

    private var isRun: Bool {
        switch current {
        case .run: true
        case .pull, .commit: false
        case .address(let address, _): address.kind == .run || address.kind == .pipeline
        }
    }

    private var isCommit: Bool {
        switch current {
        case .commit: true
        case .pull, .run: false
        case .address(let address, _): address.kind == .commit
        }
    }

    private var homeTitle: String { isRun ? "Pipelines" : isCommit ? "Commits" : "Pulls" }
    private var homeSymbol: String {
        isRun ? "play.circle" : isCommit ? "point.topleft.down.to.point.bottomright.curvepath" : "arrow.triangle.pull"
    }

    static func symbol(for item: DevLightboxItem) -> String {
        switch item {
        case .pull: return "arrow.triangle.pull"
        case .run: return "play.circle"
        case .commit: return "point.topleft.down.to.point.bottomright.curvepath"
        case .address(let address, _):
            switch address.kind {
            case .pull: return "arrow.triangle.pull"
            case .run, .pipeline: return "play.circle"
            case .commit: return "point.topleft.down.to.point.bottomright.curvepath"
            }
        }
    }
}

/// The pull request or run viewer for what the lightbox shows. An address
/// is read first, then replaced in the trail by what it named.
private struct DevLightboxDestination: View {
    @ObservedObject var model: DevelopmentModel
    let item: DevLightboxItem
    @State private var problem: String?

    var body: some View {
        switch item {
        case .pull(let pull):
            DevPullDetailView(model: model, pull: pull)
        case .run(let run):
            DevRunDetailPane(model: model, run: run)
        case .commit(let commit):
            DevCommitDetailView(model: model, commit: commit)
        case .address(let address, let host):
            Group {
                if let problem {
                    ContentUnavailableView {
                        Label("Could Not Open \(address.title.capitalizedFirst)", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(problem)
                    } actions: {
                        Button("Try Again") { Task { await read(address, host: host) } }
                        if let web = address.webAddress { Button("Open in Browser") { DevWeb.open(web) } }
                    }
                } else {
                    ProgressView("Reading \(address.title)…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task { await read(address, host: host) }
        }
    }

    private func read(_ address: DevItemAddress, host: RepoProviderKind) async {
        problem = nil
        switch await model.readLightboxItem(address, host: host) {
        case .success(.pull(let pull)): model.lightbox?.replaceCurrent(with: .pull(pull))
        case .success(.run(let run)): model.lightbox?.replaceCurrent(with: .run(run))
        case .success(.commit(let commit)): model.lightbox?.replaceCurrent(with: .commit(commit))
        case .failure(let error):
            problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

import DevMateCore
import DevMateGit
import SwiftUI

private struct AppFontModifier: ViewModifier {
    @Environment(\.devMateFontScale) private var scale
    let size: CGFloat
    let weight: Font.Weight?
    let design: Font.Design?

    func body(content: Content) -> some View {
        content.font(.system(size: (size * CGFloat(scale)).rounded(), weight: weight ?? .regular, design: design ?? .default))
    }
}

extension View {
    func appFont(_ style: DevTextStyle, weight: Font.Weight? = nil, design: Font.Design? = nil) -> some View {
        modifier(AppFontModifier(size: style.size, weight: weight ?? style.weight, design: design))
    }

    func appFont(fixed size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(AppFontModifier(size: size, weight: weight, design: design))
    }
}

extension EnvironmentValues {
    var appFontScale: Double { devMateFontScale }
}

/// Title and icon when there is room, icon only when there isn't. The title
/// stays the accessibility label either way.
struct AdaptiveLabelStyle: LabelStyle {
    let iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            Label(configuration).labelStyle(.iconOnly)
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}

extension DevRepo {
    /// The checkout's absolute path.
    var localPath: String { GitPaths.expand(path) }
    func checkout(_ withheld: WithheldPaths) -> GitCheckout {
        GitCheckout(id: id, displayName: name, path: localPath, withheld: withheld)
    }
}

/// How an app that owns the repository list lets Repos change it. DevMate
/// never writes the registry itself: with no writer, the list is read-only
/// and Repos offers neither Stop Tracking, Delete Local Clone nor the
/// first-run search for clones.
@MainActor
public struct RepoRegistryWriter {
    /// Removes a repository from the list. The folder is left alone.
    public var stopTracking: (DevRepo) async throws -> Void
    /// Adds repositories found on disk to the list.
    public var track: ([DevRepo]) async throws -> Void

    public init(stopTracking: @escaping (DevRepo) async throws -> Void,
                track: @escaping ([DevRepo]) async throws -> Void) {
        self.stopTracking = stopTracking
        self.track = track
    }
}

/// Views an app adds to the Repos workspace, such as agent actions. DevMate
/// knows nothing about what they do.
@MainActor
public struct RepoWorkspaceSlots {
    public var repositoryMenu: (DevRepo) -> AnyView
    public var fileMenu: (DevRepo, String) -> AnyView
    /// Actions for a linked worktree, by its path, such as opening a lane.
    public var worktreeMenu: (DevRepo, String) -> AnyView
    /// Folders this app must never show, search, stash or commit, whatever
    /// `.gitignore` says.
    public var withheld: WithheldPaths
    /// Shown in the editor's header for the open file: a repository and the
    /// file's path from its root.
    public var editorHeader: (DevRepo, String) -> AnyView
    /// Hands a repository or file to the app's agent. Nil hides the items.
    public var sendToAgent: DevAgentSend?
    /// Lets Repos change the app's repository list. Nil keeps it read-only.
    public var registry: RepoRegistryWriter?

    public init(repositoryMenu: @escaping (DevRepo) -> AnyView = { _ in AnyView(EmptyView()) },
                fileMenu: @escaping (DevRepo, String) -> AnyView = { _, _ in AnyView(EmptyView()) },
                worktreeMenu: @escaping (DevRepo, String) -> AnyView = { _, _ in AnyView(EmptyView()) },
                withheld: WithheldPaths = .none,
                editorHeader: @escaping (DevRepo, String) -> AnyView = { _, _ in AnyView(EmptyView()) },
                sendToAgent: DevAgentSend? = nil,
                registry: RepoRegistryWriter? = nil) {
        self.editorHeader = editorHeader
        self.sendToAgent = sendToAgent
        self.registry = registry
        self.worktreeMenu = worktreeMenu
        self.repositoryMenu = repositoryMenu
        self.fileMenu = fileMenu
        self.withheld = withheld
    }
}

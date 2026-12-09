import AppKit
import DevMateCore
import SwiftUI

/// Where an app keeps the extra skill folders: a key in user defaults the
/// app chooses. The list is stored as JSON.
public struct SkillFolderStore: Sendable {
    public let key: String
    private let suiteName: String?

    /// Uses the standard user defaults, or the suite named.
    public init(key: String, suiteName: String? = nil) {
        self.key = key
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func load() -> [SkillCatalog.ExtraFolder] {
        guard let data = defaults.data(forKey: key),
              let folders = try? JSONDecoder().decode([SkillCatalog.ExtraFolder].self, from: data) else { return [] }
        return folders
    }

    public func save(_ folders: [SkillCatalog.ExtraFolder]) {
        if let data = try? JSONEncoder().encode(folders) { defaults.set(data, forKey: key) }
    }
}

/// Adding and removing extra skill folders, apart from the view so the rules
/// can be tested.
enum SkillFolderEditing {
    /// The list with each folder added once, under its own name. A folder
    /// already listed, or that is not a folder, is left out.
    static func adding(_ urls: [URL], to folders: [SkillCatalog.ExtraFolder],
                       isFolder: (URL) -> Bool = SkillFolderEditing.isFolder) -> [SkillCatalog.ExtraFolder] {
        var result = folders
        for url in urls {
            let folder = url.standardizedFileURL
            guard isFolder(folder), !result.contains(where: { $0.folder.standardizedFileURL.path == folder.path }) else { continue }
            result.append(SkillCatalog.ExtraFolder(source: folder.lastPathComponent, folder: folder))
        }
        return result
    }

    static func removing(_ paths: Set<String>, from folders: [SkillCatalog.ExtraFolder]) -> [SkillCatalog.ExtraFolder] {
        folders.filter { !paths.contains($0.folder.path) }
    }

    static func isFolder(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }
}

/// The Skills list's extra folders, for an app's Settings window: add folders
/// with an open panel or by dragging them in from the Finder, rename the
/// heading each is listed under, and remove them. The app keeps the list,
/// through a binding or a `SkillFolderStore`.
///
/// ```swift
/// Settings {
///     SkillFoldersSettingsView(model: development, store: SkillFolderStore(key: "skillFolders"))
/// }
/// ```
public struct SkillFoldersSettingsView: View {
    private let model: DevelopmentModel?
    private let store: SkillFolderStore?
    private let external: Binding<[SkillCatalog.ExtraFolder]>?
    @State private var stored: [SkillCatalog.ExtraFolder]
    @State private var selection: Set<String> = []

    /// Edits `folders`, which the app persists. With a model, the Skills list
    /// follows each change.
    public init(model: DevelopmentModel? = nil, folders: Binding<[SkillCatalog.ExtraFolder]>) {
        self.model = model
        self.store = nil
        self.external = folders
        _stored = State(initialValue: folders.wrappedValue)
    }

    /// Reads and writes the list through `store`, and keeps the model's
    /// folders in step with it.
    public init(model: DevelopmentModel, store: SkillFolderStore) {
        self.model = model
        self.store = store
        self.external = nil
        _stored = State(initialValue: store.load())
    }

    private var folders: Binding<[SkillCatalog.ExtraFolder]> {
        external ?? $stored
    }

    public var body: some View {
        Form {
            Section {
                List(selection: $selection) {
                    ForEach(folders) { $folder in
                        row($folder).tag(folder.folder.path)
                    }
                }
                .frame(minHeight: 140)
                .overlay {
                    if folders.wrappedValue.isEmpty {
                        Text("No extra folders. Click Add, or drag folders here from the Finder.")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    }
                }
                .onDeleteCommand { removeSelected() }
                .dropDestination(for: URL.self) { urls, _ in
                    let before = folders.wrappedValue.count
                    update(SkillFolderEditing.adding(urls, to: folders.wrappedValue))
                    return folders.wrappedValue.count > before
                }
                .contextMenu(forSelectionType: String.self) { paths in
                    if !paths.isEmpty {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
                        }
                        Divider()
                        Button("Remove") { update(SkillFolderEditing.removing(paths, from: folders.wrappedValue)) }
                    }
                }
                HStack(spacing: 8) {
                    Button("Add Folder…") { addFolders() }
                    Button("Remove") { removeSelected() }
                        .disabled(selection.isEmpty)
                    Spacer()
                }
            } header: {
                Text("Skill Folders")
            } footer: {
                Text("Skills lists the skills, hooks and standards in each folder, besides those in the repositories and your own. A folder's skills are read from its skills folder, hooks from githooks, and standards from AGENTS.shared.md and scopes.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        // Every edit is saved; the Skills list reads again only when a
        // folder is added or removed, a heading is submitted, or the
        // settings close, not at each keystroke.
        .onChange(of: stored) { _, value in
            if external == nil { store?.save(value) }
        }
        .onAppear { model?.setExtraSkillFolders(folders.wrappedValue) }
        .onDisappear { model?.setExtraSkillFolders(folders.wrappedValue) }
    }

    private func row(_ folder: Binding<SkillCatalog.ExtraFolder>) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: folder.wrappedValue.folder.path))
                .resizable()
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                TextField("Heading", text: folder.source, prompt: Text(folder.wrappedValue.folder.lastPathComponent))
                    .textFieldStyle(.plain)
                    .onSubmit { update(folders.wrappedValue) }
                    .accessibilityLabel("Heading for \(folder.wrappedValue.folder.lastPathComponent)")
                Text((folder.wrappedValue.folder.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.wrappedValue.folder.path)
            }
        }
        .padding(.vertical, 2)
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders whose skills, hooks and standards Skills should list."
        guard panel.runModal() == .OK else { return }
        update(SkillFolderEditing.adding(panel.urls, to: folders.wrappedValue))
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        update(SkillFolderEditing.removing(selection, from: folders.wrappedValue))
        selection = []
    }

    private func update(_ value: [SkillCatalog.ExtraFolder]) {
        folders.wrappedValue = value
        model?.setExtraSkillFolders(value)
    }
}

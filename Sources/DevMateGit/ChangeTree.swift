import Foundation

/// A folder or file in the changed-files outline.
public struct ChangeTreeNode: Identifiable, Hashable, Sendable {
    /// The folder's or file's path from the top of the checkout.
    public var id: String
    /// What the row says. A chain of folders with one folder in each reads as one row, such as `Sources/Feature`.
    public var name: String
    public var file: ChangedFile?
    /// Nil for a file.
    public var children: [ChangeTreeNode]?
    public var insertions: Int
    public var deletions: Int
    public var fileCount: Int
}

public enum ChangeTree {
    /// The files grouped by folder, folders first. Every folder is a node of its own so a view can expand all of them.
    public static func build(_ files: [ChangedFile]) -> [ChangeTreeNode] {
        final class Folder {
            var folders: [String: Folder] = [:]
            var files: [ChangedFile] = []
        }
        let root = Folder()
        for file in files {
            let parts = file.path.split(separator: "/").map(String.init)
            var folder = root
            for name in parts.dropLast() {
                if let next = folder.folders[name] { folder = next } else {
                    let next = Folder()
                    folder.folders[name] = next
                    folder = next
                }
            }
            folder.files.append(file)
        }

        func nodes(_ folder: Folder, prefix: String) -> [ChangeTreeNode] {
            let folders = folder.folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name -> ChangeTreeNode in
                var path = prefix + name
                var display = name
                var current = folder.folders[name]!
                // A folder with a single child, folder or file, gets no row of its own.
                while true {
                    if current.files.isEmpty, current.folders.count == 1, let only = current.folders.first {
                        path += "/" + only.key
                        display += "/" + only.key
                        current = only.value
                    } else if current.folders.isEmpty, current.files.count == 1, let only = current.files.first {
                        return ChangeTreeNode(id: only.path, name: display + "/" + (only.path as NSString).lastPathComponent,
                                              file: only, children: nil, insertions: only.insertions ?? 0,
                                              deletions: only.deletions ?? 0, fileCount: 1)
                    } else {
                        break
                    }
                }
                let children = nodes(current, prefix: path + "/")
                return ChangeTreeNode(id: path + "/", name: display, file: nil, children: children,
                                      insertions: children.reduce(0) { $0 + $1.insertions },
                                      deletions: children.reduce(0) { $0 + $1.deletions },
                                      fileCount: children.reduce(0) { $0 + $1.fileCount })
            }
            let leaves = folder.files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }.map {
                ChangeTreeNode(id: $0.path, name: ($0.path as NSString).lastPathComponent, file: $0, children: nil,
                               insertions: $0.insertions ?? 0, deletions: $0.deletions ?? 0, fileCount: 1)
            }
            return folders + leaves
        }
        return nodes(root, prefix: "")
    }

    /// The ids of every file in tree order, which is the order the outline shows them in and arrow keys walk.
    public static func fileOrder(_ nodes: [ChangeTreeNode]) -> [String] {
        nodes.flatMap { $0.file.map { [$0.path] } ?? fileOrder($0.children ?? []) }
    }
}

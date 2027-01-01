import DevMateCore
import Foundation

/// A part of an item that is changed on its own.
enum WorkEditField: Hashable, Sendable {
    case title, body, plan
    /// One of `WorkFieldKey`'s, or another the provider's schema names.
    case field(String)
}

/// An edit under way: what the field held when it began, and the new text.
struct WorkFieldEdit: Equatable {
    var base: String
    var draft: String
    var isSaving = false
    var error: String?
    /// Said when saving turns the text into another format.
    var notice: String?
}

// Changing one field at a time. Each save reads the item first, so a field
// someone else changed is shown rather than written over, and sends only that
// field.
extension ProjectsModel {
    func text(of field: WorkEditField, in item: WorkItem) -> String {
        switch field {
        case .title: item.title
        case .body: item.body ?? ""
        case .plan: item.plan?.id ?? ""
        case .field(let key): currentValue(of: key, in: item)
        }
    }

    func edit(_ field: WorkEditField, of item: WorkItem) -> WorkFieldEdit? { fieldEdits[item.id]?[field] }

    /// Opens the field's editor, or leaves one already open as it is.
    func beginEdit(_ field: WorkEditField, of item: WorkItem) {
        guard features.contains(.edit), edit(field, of: item) == nil else { return }
        let now = text(of: field, in: item)
        var edit = WorkFieldEdit(base: now, draft: now)
        if field == .body { edit.notice = Self.conversionNotice(html: item.bodyHTML) }
        fieldEdits[item.id, default: [:]][field] = edit
    }

    /// Starts editing the open item's title, for a menu command.
    public func editTitle() { if let item = itemToEdit { beginEdit(.title, of: item) } }

    /// Starts editing the open item's description, for a menu command.
    public func editDescription() { if let item = itemToEdit { beginEdit(.body, of: item) } }

    public var canEditOpenItem: Bool { itemToEdit != nil && features.contains(.edit) }

    func endEdit(_ field: WorkEditField, of id: WorkItem.ID) {
        fieldEdits[id]?[field] = nil
        if fieldEdits[id]?.isEmpty == true { fieldEdits[id] = nil }
    }

    func setDraft(_ text: String, for field: WorkEditField, of id: WorkItem.ID) {
        guard fieldEdits[id]?[field] != nil, fieldEdits[id]?[field]?.draft != text else { return }
        fieldEdits[id]?[field]?.draft = text
    }

    /// What saving a description kept as HTML does to it.
    static func conversionNotice(html: String?) -> String? {
        guard let html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var lost = RichBody.parse(html, webRoot: nil)?.editingBlockers(for: .markdown) ?? []
        if html.range(of: "data-vss-mention", options: .caseInsensitive) != nil { lost.append("the link behind a mention") }
        let start = "This description is kept as HTML. Saving turns it into Markdown for good"
        return lost.isEmpty ? start + "." : start + ", and it would lose \(lost.formatted(.list(type: .and)))."
    }

    /// Saves one open editor, and closes it once the change has landed.
    func saveEdit(_ field: WorkEditField, of item: WorkItem) async {
        guard let edit = edit(field, of: item), !edit.isSaving else { return }
        var draft = edit.draft
        if field == .title {
            draft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !draft.isEmpty else {
                fieldEdits[item.id]?[field]?.error = "A title cannot be empty."
                return
            }
        }
        guard draft != edit.base else { return endEdit(field, of: item.id) }
        fieldEdits[item.id]?[field]?.isSaving = true
        fieldEdits[item.id]?[field]?.error = nil
        let change = switch field {
        case .title: WorkItemChange(title: draft)
        case .body: WorkItemChange(body: draft)
        case .plan: WorkItemChange(plan: draft.isEmpty ? .remove : .set(draft))
        case .field(let key): WorkItemChange(setFields: [key: draft])
        }
        switch await save(item, change, field: field, base: edit.base) {
        case .saved:
            endEdit(field, of: item.id)
        case .changedElsewhere(let theirs):
            // Saving again is then a choice made knowing what it replaces.
            fieldEdits[item.id]?[field]?.base = theirs
            fieldEdits[item.id]?[field]?.isSaving = false
            fieldEdits[item.id]?[field]?.error = Self.conflictText(field, theirs: theirs)
        case .failed(let message):
            fieldEdits[item.id]?[field]?.isSaving = false
            fieldEdits[item.id]?[field]?.error = message
        }
    }

    static func conflictText(_ field: WorkEditField, theirs: String) -> String {
        let now = theirs.isEmpty ? "It is now empty."
            : theirs.count <= 120 && !theirs.contains("\n") ? "It now reads “\(theirs)”." : "Cancel to read it as it is now."
        return "Someone changed this while you were editing. \(now) Nothing was saved. Save again to replace it with yours."
    }

    /// Makes a change a menu or calendar chose, with no editor to say how it
    /// went: a failure shows in the error line.
    @discardableResult
    func saveNow(_ item: WorkItem, _ change: WorkItemChange, field: WorkEditField? = nil) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        switch await save(item, change, field: field, base: field.map { self.text(of: $0, in: item) } ?? "") {
        case .saved: return true
        case .changedElsewhere(let theirs):
            actionError = theirs.isEmpty ? "Someone cleared this field first, so it was left alone."
                : "Someone set this to “\(theirs)” first, so it was left alone."
            return false
        case .failed(let message):
            actionError = message
            return false
        }
    }

    enum SaveResult: Equatable { case saved, changedElsewhere(String), failed(String) }

    /// Reads the item, makes sure `field` still holds `base`, and sends the
    /// change for that version. Another field changing in between only means
    /// reading it again.
    private func save(_ item: WorkItem, _ change: WorkItemChange, field: WorkEditField?, base: String) async -> SaveResult {
        do {
            for _ in 0..<3 {
                let fresh = try await provider.fullItem(item)
                if let field {
                    let now = text(of: field, in: fresh)
                    if now != base {
                        show(fresh)
                        return .changedElsewhere(now)
                    }
                }
                var change = change
                change.ifRevision = fresh.revision
                do {
                    try await provider.apply(change, to: fresh)
                } catch is WorkItemChangedError {
                    continue
                }
                show(fresh.applying(change, metadata: metadata[item.container] ?? WorkMetadata()))
                await refreshDetail(of: item)
                return .saved
            }
            return .failed("This item keeps changing. Try again in a moment.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Puts a newer copy of an item everywhere it shows.
    private func show(_ item: WorkItem) {
        if detail?.id == item.id { detail = item }
        if lightboxItems[item.id] != nil { lightboxItems[item.id] = item }
        store(item)
        if let index = assigned.firstIndex(where: { $0.id == item.id }) { assigned[index] = item.summary }
    }
}

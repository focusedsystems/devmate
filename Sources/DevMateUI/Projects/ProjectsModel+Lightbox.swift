import DevMateCore
import Foundation

// The work-item lightbox: an item in full over the view, with Back, Forward
// and a trail of every item it has shown. A link to another of the
// provider's items clicked inside adds to the trail.
extension ProjectsModel {
    public var isLightboxOpen: Bool { lightbox != nil }

    /// Opens `id` the way a link or a reference to it opens: in the
    /// Projects view, selected in its list, when the app has said how to show
    /// that view (`onShowProjects`); in the lightbox otherwise. An app can
    /// route a link to an item here.
    public func openLightbox(_ id: WorkItem.ID) {
        if onShowProjects != nil { reveal(id) } else { presentLightbox(id) }
    }

    /// Opens `id` in the lightbox, or adds it to the trail when the lightbox
    /// is already up. Only an explicit request for the lightbox comes here:
    /// Return or a double-click on a row, or a link inside the lightbox.
    public func presentLightbox(_ id: WorkItem.ID) {
        if lightbox == nil { lightbox = LightboxHistory(id) } else { lightbox?.push(id) }
        loadLightboxItem(id)
    }

    public func openLightbox(container: String, number: Int) {
        openLightbox(WorkItemReference(container: container, number: number).id)
    }

    public func closeLightbox() {
        if lightbox != nil { lightbox = nil }
    }

    public func lightboxBack() {
        lightbox?.back()
        if let id = lightbox?.current { loadLightboxItemIfNeeded(id) }
    }

    public func lightboxForward() {
        lightbox?.forward()
        if let id = lightbox?.current { loadLightboxItemIfNeeded(id) }
    }

    public func showLightboxCrumb(at position: Int) {
        lightbox?.go(to: position)
        if let id = lightbox?.current { loadLightboxItemIfNeeded(id) }
    }

    /// Closes the lightbox and selects the item in the list, switching to a
    /// list that holds it when the open one does not, and asks the app to
    /// show the Projects view.
    public func showInList(_ id: WorkItem.ID) {
        selectInList(id)
        onShowProjects?()
    }

    func selectInList(_ id: WorkItem.ID) {
        closeLightbox()
        if let full = lightboxItems[id] { include(full) }
        // The map shows an item wherever it is, so it stays open.
        if mode == .map {
            selectMapItem(id)
            focusMap(on: id)
            return
        }
        if mode == .board || !visible.contains(where: { $0.id == id }) {
            if mode != .recent { mode = .recent }
            if !visible.contains(where: { $0.id == id }) { clearFilters() }
            if !visible.contains(where: { $0.id == id }) { query.state = .all }
        }
        selectedItemID = id
    }

    /// The item the lightbox shows, in full once read, with any change on
    /// its way shown as if landed.
    func lightboxItem(_ id: WorkItem.ID) -> WorkItem? {
        let summary = pendingItems[id] ?? items.first { $0.id == id } ?? queryItem(id)
        guard var full = lightboxItems[id] else { return summary }
        if let summary, pendingItems[id] != nil {
            full.tags = summary.tags
            full.people = summary.people
            full.plan = summary.plan
            full.isOpen = summary.isOpen
            full.stateName = summary.stateName
            full.resolution = summary.resolution
        }
        return full
    }

    func isLightboxFull(_ id: WorkItem.ID) -> Bool { lightboxItems[id] != nil }

    /// Words for a crumb: the item's title when known, else its reference.
    public func lightboxTitle(_ id: WorkItem.ID) -> String {
        if let item = lightboxItem(id) { return "#\(item.number) \(item.title)" }
        return WorkItemReference(id: id).map { "\($0.container) #\($0.number)" } ?? id
    }

    func loadLightboxItemIfNeeded(_ id: WorkItem.ID) {
        if lightboxItems[id] == nil, !lightboxLoading.contains(id) { loadLightboxItem(id) }
    }

    /// Reads the item, and its linked pull requests, for the lightbox.
    func loadLightboxItem(_ id: WorkItem.ID) {
        guard let reference = WorkItemReference(id: id) else {
            lightboxErrors[id] = "That is not an item this view can read."
            return
        }
        lightboxLoading.insert(id)
        lightboxErrors[id] = nil
        let provider = provider
        let wantsLinks = features.contains(.linkedPullRequests)
        let wantsRelations = features.contains(.relations)
        let wantsSchema = features.contains(.fields)
        let wantsAttachments = features.contains(.attachments)
        // A row already listed goes back to the host that listed it.
        let known = pendingItems[id] ?? items.first { $0.id == id } ?? assigned.first { $0.id == id } ?? queryItem(id)
        Task {
            do {
                let full: WorkItem
                if let known {
                    full = try await provider.fullItem(known)
                } else {
                    full = try await provider.item(container: reference.container, number: reference.number)
                }
                // The item shows before its linked pull requests are listed.
                lightboxItems[id] = full
                lightboxLoading.remove(id)
                lightboxLinks[id] = wantsLinks ? ((try? await provider.links(for: full)) ?? []) : []
                if wantsRelations {
                    let found = try? await provider.relations(for: full)
                    lightboxRelations[id] = found ?? []
                    if let found { noteRelations(found, of: full) }
                }
                if wantsAttachments { lightboxAttachments[id] = (try? await provider.attachments(for: full)) ?? [] }
                if wantsSchema, let schema = try? await provider.fieldSchema(for: full) { fieldSchemas[id] = schema }
                store(full)
            } catch {
                lightboxErrors[id] = error.localizedDescription
            }
            lightboxLoading.remove(id)
        }
        loadMetadata(reference.container)
    }

    /// A link clicked inside the lightbox: one of the provider's items joins
    /// the trail, and any other web address opens in the browser.
    func lightboxOpen(_ url: URL) -> Bool {
        if let id = itemID(for: url) {
            presentLightbox(id)
            return true
        }
        if onOpenForeign?(url) == true { return true }
        return false
    }

    /// The item the Edit commands work on: the lightbox's when it is up, else the
    /// selected one.
    var itemToEdit: WorkItem? {
        if let id = lightbox?.current { return lightboxItems[id] }
        return detail
    }
}

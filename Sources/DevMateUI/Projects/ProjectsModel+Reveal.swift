import DevMateCore
import Foundation

// Opening an item where it lives: selected in the Projects list, with its
// detail beside it, rather than in an overlay over whatever view was open.
// A link, an Azure Boards reference, a search hit or a dashboard row all
// come here; the app shows its Projects view through `onShowProjects`, so its
// own Back returns to where the person was.
extension ProjectsModel {
    /// Selects `id` in the Projects list, reading it first when no loaded
    /// list holds it, and asks the app to show the Projects view. An app
    /// with no Projects view (no `onShowProjects`) gets the lightbox.
    public func reveal(_ id: WorkItem.ID) {
        guard onShowProjects != nil else {
            presentLightbox(id)
            return
        }
        navigate(to: id)
        onShowProjects?()
    }

    public func reveal(container: String, number: Int) {
        reveal(WorkItemReference(container: container, number: number).id)
    }

    /// Reveals the item a reference names, such as `AB#n`, `#n` or
    /// `owner/repo#n`, asking each container in turn when the reference
    /// does not say which holds it. False when nothing answers.
    @discardableResult
    public func reveal(reference: String) async -> Bool {
        guard let item = await lookup(reference: Self.plainReference(reference)) else { return false }
        include(item)
        reveal(item.id)
        return true
    }

    /// `AB#n` is how Azure Boards writes a reference in a commit or a pull
    /// request; its prefix names no container, so it reads as `#n`.
    nonisolated static func plainReference(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.uppercased().hasPrefix("AB#") ? String(trimmed.dropFirst(2)) : trimmed
    }

    /// Reveals the item a web address points at, when it is one of the
    /// provider's own items. False leaves the address to the caller.
    @discardableResult
    public func reveal(url: URL) -> Bool {
        guard let id = itemID(for: url) else { return false }
        reveal(id)
        return true
    }

    /// The provider item an address names: one the provider recognises, or
    /// a loaded item with exactly that address.
    func itemID(for url: URL) -> WorkItem.ID? {
        if let reference = provider.itemReference(for: url) { return reference.id }
        let address = url.absoluteString
        return (items + queryItems).first(where: { !$0.url.isEmpty && $0.url == address })?.id
    }

    /// Selects `id` inside the Projects view, adding it to the trail the
    /// detail's Back and Forward walk. A parent or related item clicked in
    /// the detail comes here.
    public func navigate(to id: WorkItem.ID) {
        if let current = revealing ?? selectedItemID, current != id {
            if selectionTrail == nil || selectionTrail?.current != current {
                selectionTrail = LightboxHistory(current)
            }
            selectionTrail?.push(id)
        } else if selectionTrail == nil {
            selectionTrail = LightboxHistory(id)
        }
        select(id)
    }

    /// A selection made in the list itself leaves the trail behind, so
    /// Back and Forward only walk it while it still holds the shown item.
    private var trailIsCurrent: Bool {
        guard let trail = selectionTrail else { return false }
        return trail.current == (revealing ?? selectedItemID)
    }

    public var canGoBackInDetail: Bool { trailIsCurrent && selectionTrail?.canGoBack == true }
    public var canGoForwardInDetail: Bool { trailIsCurrent && selectionTrail?.canGoForward == true }

    /// The item shown before this one, reached by a link or a parent.
    public func detailBack() {
        guard canGoBackInDetail else { return }
        selectionTrail?.back()
        if let id = selectionTrail?.current { select(id) }
    }

    public func detailForward() {
        guard canGoForwardInDetail else { return }
        selectionTrail?.forward()
        if let id = selectionTrail?.current { select(id) }
    }

    /// A link clicked in the detail beside the list: one of the provider's
    /// items is selected in place, a link the app knows goes to it, and any
    /// other web address is left to the browser (false).
    func openFromDetail(_ url: URL) -> Bool {
        if let id = itemID(for: url) {
            navigate(to: id)
            return true
        }
        return onOpenForeign?(url) == true
    }

    /// Selects `id`, putting it in a list that shows it. An item no loaded
    /// list holds is read first; the detail says it is reading until then.
    private func select(_ id: WorkItem.ID) {
        revealError = nil
        if loadedItems.contains(where: { $0.id == id }) || lightboxItems[id] != nil {
            revealing = nil
            selectInList(id)
            return
        }
        guard let reference = WorkItemReference(id: id) else { return }
        closeLightbox()
        revealing = id
        let provider = provider
        Task {
            do {
                let full = try await provider.item(container: reference.container, number: reference.number)
                guard revealing == id else { return }
                // The host names the container that holds it, which a bare
                // reference may have guessed wrong.
                include(full)
                revealing = nil
                if full.id != id, selectionTrail?.current == id { selectionTrail?.replaceCurrent(with: full.id) }
                selectInList(full.id)
            } catch {
                guard revealing == id else { return }
                revealError = error.localizedDescription
            }
        }
    }

    /// Reads the item being revealed again after it failed.
    public func retryReveal() {
        guard let id = revealing else { return }
        select(id)
    }
}

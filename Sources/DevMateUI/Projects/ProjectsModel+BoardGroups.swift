import DevMateCore
import Foundation

/// A provider board laid out by a field instead of by its columns.
extension ProjectsModel {
    /// The groupings the app offers, always starting with Columns.
    public var boardGroupings: [BoardGrouping] {
        let configured = configuration.boardGroupings
        return configured.contains(.columns) ? configured : [.columns] + configured
    }

    /// Whether the Group By choice shows.
    public var offersBoardGrouping: Bool { boardID != nil && boardGroupings.count > 1 }

    /// The grouping the open board uses, saved per board.
    public var boardGrouping: BoardGrouping {
        guard let boardID else { return .columns }
        let saved = boardGroupChoices[boardID] ?? defaults.string(forKey: boardGroupKey(boardID))
        return boardGroupings.first { $0.id == saved } ?? boardGroupings.first ?? .columns
    }

    public func setBoardGrouping(_ grouping: BoardGrouping) {
        guard let boardID else { return }
        boardGroupChoices[boardID] = grouping.id
        defaults.set(grouping.id, forKey: boardGroupKey(boardID))
    }

    private func boardGroupKey(_ boardID: String) -> String { key("boardGroup." + boardID) }

    /// True when the open board shows lanes of a field in place of columns.
    var groupsBoardByField: Bool { boardID != nil && !boardGrouping.groupsByColumns }

    /// The item behind a card: the one still changing, the loaded one, or the
    /// one the card carries.
    func boardItem(for card: WorkBoardCard) -> WorkItem? {
        if let id = card.itemID {
            if let pending = pendingItems[id] { return pending }
            if let loaded = items.first(where: { $0.id == id }) { return loaded }
        }
        return card.item
    }

    /// Whether the filters leave a card of the open board.
    func boardCardIsVisible(_ card: WorkBoardCard) -> Bool {
        guard let id = card.itemID, let item = displayedItems.first(where: { $0.id == id }) else {
            let active = activeQuery
            if let project = active.project, let projects = active.projects {
                return card.item.map { projects.key(for: $0) == project } ?? false
            }
            return active.container == nil || card.container == active.container
        }
        return activeQuery.matches(item)
    }

    /// The lanes of the open board under the open grouping.
    func boardLanes() -> [BoardLane] {
        guard let board = displayedBoard else { return [] }
        let cards = board.cards.filter(boardCardIsVisible)
        var order = board.columns.map(\.name)
        var seen = Set(order.map { $0.lowercased() })
        let containers = Set(cards.compactMap { $0.item?.container ?? $0.container })
        for container in configuration.containers where containers.contains(container) {
            for state in metadata[container]?.states(for: nil) ?? [] where seen.insert(state.lowercased()).inserted {
                order.append(state)
            }
        }
        return boardGrouping.lanes(for: cards, item: boardItem(for:), stateOrder: order)
    }

    func laneMoveTargets(forItemID itemID: String) -> [BoardMoveTarget] {
        guard boardGrouping.canMove(features: features) else { return [] }
        let lanes = boardLanes()
        let current = lanes.first { $0.cards.contains { $0.itemID == itemID } }
        return lanes.map { BoardMoveTarget(id: $0.id, name: $0.name, isCurrent: $0.id == current?.id) }
    }

    func canDropOnLane(_ drag: WorkCardDrag, laneID: String) -> Bool {
        guard boardGrouping.canMove(features: features),
              let card = displayedBoard?.cards.first(where: { $0.id == drag.cardID }),
              let item = boardItem(for: card),
              let lane = boardLanes().first(where: { $0.id == laneID }) else { return false }
        return boardGrouping.change(moving: item, from: drag.columnKey, to: lane.key) != nil
    }

    @discardableResult
    func dropOnLane(_ drag: WorkCardDrag, laneID: String) -> Bool {
        guard canDropOnLane(drag, laneID: laneID),
              let card = displayedBoard?.cards.first(where: { $0.id == drag.cardID }),
              let item = boardItem(for: card),
              let lane = boardLanes().first(where: { $0.id == laneID }),
              let change = boardGrouping.change(moving: item, from: drag.columnKey, to: lane.key) else { return false }
        applyBoardChange(item: item, change: change, destination: lane.name)
        return true
    }

    /// Moves a card to a lane from the keyboard, the menu bar or VoiceOver.
    func moveCardToLane(_ card: WorkBoardCard, laneID: String) {
        guard boardGrouping.canMove(features: features), let item = boardItem(for: card),
              let lane = boardLanes().first(where: { $0.id == laneID }) else { return }
        let from = boardLanes().first { $0.cards.contains { $0.id == card.id } }?.key
        guard let change = boardGrouping.change(moving: item, from: from, to: lane.key) else { return }
        applyBoardChange(item: item, change: change, destination: lane.name)
    }

    func applyBoardChange(itemID: String, change: WorkItemChange, destination: String) {
        guard let card = displayedBoard?.cards.first(where: { $0.itemID == itemID }) ?? displayedBoard?.cards.first(where: { $0.id == itemID }),
              let item = boardItem(for: card) else { return }
        applyBoardChange(item: item, change: change, destination: destination)
    }

    /// Sends the change through the provider with the card shown as landed,
    /// and puts it back with a banner when the provider refuses.
    func applyBoardChange(item: WorkItem, change: WorkItemChange, destination: String) {
        guard pendingItems[item.id] == nil else { return }
        moveFailure = nil
        let known = metadata[item.container] ?? WorkMetadata()
        pendingItems[item.id] = item.applying(change, metadata: known)
        let provider = provider
        let boardID = boardID
        Task {
            do {
                try await provider.apply(change, to: item)
                if let fresh = try? await provider.fullItem(item) {
                    store(fresh)
                    if detail?.id == fresh.id { detail = fresh }
                }
                pendingItems[item.id] = nil
                if let boardID { loadBoard(boardID) }
            } catch {
                pendingItems[item.id] = nil
                moveFailure = BoardMoveFailure(cardID: item.id, title: item.title, destination: destination,
                                               message: error.localizedDescription,
                                               retry: .fields(itemID: item.id, change: change, destination: destination))
            }
        }
    }
}

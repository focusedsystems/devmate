import AppKit
import DevMateCore
import SwiftUI

/// The space before a row in a hierarchy: a full step for each level, lines
/// that join a parent to what is under it, and the disclosure triangle.
struct OutlineGutter: View {
    @ObservedObject var model: ProjectsModel
    let row: WorkOutline.Row
    /// Where the row's first line of text is centred, or nil for the middle.
    var anchor: CGFloat?
    @Environment(\.devMateFontScale) private var scale

    private var step: CGFloat { (22 * CGFloat(scale)).rounded() }
    private var triangle: CGFloat { (16 * CGFloat(scale)).rounded() }

    var body: some View {
        GeometryReader { proxy in
            let middle = anchor.map { $0 * CGFloat(scale) } ?? proxy.size.height / 2
            lines(height: proxy.size.height, middle: middle)
                .stroke(Color.secondary.opacity(0.55), lineWidth: 1)
            if row.hasChildren {
                Button { model.setExpanded(row.id, !row.isExpanded, deep: NSEvent.modifierFlags.contains(.option)) } label: {
                    Image(systemName: "chevron.right").appFont(fixed: 10, weight: .bold)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .frame(width: triangle, height: triangle + 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .position(x: x(row.depth), y: middle)
                .help(row.isExpanded ? "Close (Option-click closes everything under it)" : "Open (Option-click opens everything under it)")
                .accessibilityLabel(row.isExpanded ? "Collapse" : "Expand")
            }
        }
        .frame(width: CGFloat(row.depth) * step + triangle)
    }

    /// The line a level's children hang from.
    private func x(_ depth: Int) -> CGFloat { CGFloat(depth) * step + triangle / 2 }

    private func lines(height: CGFloat, middle: CGFloat) -> Path {
        Path { path in
            for (index, continues) in row.continues.enumerated() {
                let isOwn = index == row.depth - 1
                guard continues || isOwn else { continue }
                path.move(to: CGPoint(x: x(index), y: 0))
                path.addLine(to: CGPoint(x: x(index), y: continues ? height : middle))
                if isOwn {
                    path.move(to: CGPoint(x: x(index), y: middle))
                    path.addLine(to: CGPoint(x: x(row.depth) + (row.hasChildren ? -triangle / 2 + 2 : triangle / 2), y: middle))
                }
            }
            if row.isExpanded {
                path.move(to: CGPoint(x: x(row.depth), y: middle + triangle / 2 + 1))
                path.addLine(to: CGPoint(x: x(row.depth), y: height))
            }
        }
    }
}

/// How heavy a title is in a hierarchy: the broader the item, the heavier.
enum OutlineWeight {
    static func title(_ row: WorkOutline.Row) -> Font.Weight {
        guard row.item.kind != nil else { return row.hasChildren ? .semibold : .regular }
        switch WorkMapRank(row.item.kind) {
        case .top: return .bold
        case .middle: return .semibold
        case .item: return .medium
        case .work: return .regular
        }
    }
}

/// An item in a hierarchy: its title, and one line of what else there is to
/// know, so that the shape of the tree is what stands out.
struct WorkOutlineRow: View {
    @ObservedObject var model: ProjectsModel
    let row: WorkOutline.Row

    private var item: WorkItem { row.item }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            OutlineGutter(model: model, row: row, anchor: 15)
            WorkItemIcon(item: item).devFont(.body).frame(width: 20).padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.title).devFont(.body, weight: OutlineWeight.title(row)).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(row.isContext ? .secondary : .primary)
                    if item.isLocked { Image(systemName: "lock.fill").devFont(.caption).accessibilityLabel("Locked") }
                }
                OutlineFacts(item: item, openBelow: model.openBelow[item.id] ?? 0, blockers: model.graph.blockers(of: item.id))
                    .devFont(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .help(Text(verbatim: "#\(item.number) \(item.title)" + (row.isContext ? "\nNot in this list. Shown because something under it is." : "")))
        .accessibilityElement(children: .combine)
        .outlineAccessibility(model: model, row: row)
    }
}

/// The second line. It drops what the icon already says, then tags, before it
/// cuts anything short. The number is in
/// the row's tooltip.
private struct OutlineFacts: View {
    let item: WorkItem
    let openBelow: Int
    let blockers: [WorkItem]

    var body: some View {
        let most = min(3, item.tags.count)
        ViewThatFits(in: .horizontal) {
            line(tags: most, kind: true)
            ForEach(Array((0...most).reversed()), id: \.self) { line(tags: $0, kind: false) }
            line(tags: 0, kind: false, person: false)
        }
    }

    private func line(tags: Int, kind: Bool, person: Bool = true) -> some View {
        HStack(spacing: 8) {
            WorkStateLabel(item: item)
            if openBelow > 0 { Text("\(openBelow) open").monospacedDigit().help("\(openBelow) unfinished under it") }
            if !blockers.isEmpty {
                Image(systemName: "hand.raised.fill").foregroundStyle(.red)
                    .help("Blocked by " + blockers.map { "#\($0.number) \($0.title)" }.joined(separator: "\n"))
                    .accessibilityLabel("Blocked by \(blockers.count)")
            }
            if kind, let kind = item.kind { Text(kind) }
            if person { Text(item.people.isEmpty ? "Unassigned" : item.people.map(\.display).joined(separator: ", ")) }
            Text(WorkTime.relative(item.updatedAt)).help(item.updatedAt?.formatted(date: .complete, time: .shortened) ?? "")
            if !item.tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(item.tags.prefix(tags)) { TagChip(tag: $0) }
                    if item.tags.count > tags { Text("+\(item.tags.count - tags)").monospacedDigit() }
                }
                .help(item.tags.map(\.name).joined(separator: ", "))
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: person, vertical: false)
    }
}

extension View {
    /// Says a row's level and whether it is open, and lets VoiceOver open it.
    @ViewBuilder
    func outlineAccessibility(model: ProjectsModel, row: WorkOutline.Row) -> some View {
        if row.hasChildren {
            accessibilityValue("Level \(row.depth + 1), \(row.isExpanded ? "expanded" : "collapsed")")
                .accessibilityAction(named: row.isExpanded ? "Collapse" : "Expand") { model.setExpanded(row.id, !row.isExpanded) }
        } else {
            accessibilityValue(row.depth > 0 ? "Level \(row.depth + 1)" : "")
        }
    }

    /// The left and right arrows on a list or table that shows a hierarchy,
    /// and keeping a selection made elsewhere in sight.
    func outlineKeys(_ model: ProjectsModel) -> some View {
        onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard let move = model.hierarchyMove(right: press.key == .rightArrow) else { return .ignored }
            // After the key press, which SwiftUI delivers inside an update.
            Task { move() }
            return .handled
        }
        .task(id: model.selectedItemID) { if let id = model.selectedItemID { model.revealInHierarchy(id) } }
    }
}

/// Switches a list between one level and a hierarchy.
struct ListStyleToggle: View {
    @ObservedObject var model: ProjectsModel

    var body: some View {
        if model.offersHierarchy {
            Toggle(isOn: Binding(get: { model.listStyle == .hierarchy }, set: { model.listStyle = $0 ? .hierarchy : .list })) {
                Label("As Hierarchy", systemImage: "list.bullet.indent")
            }
            .toggleStyle(.button).labelStyle(.iconOnly).controlSize(.small)
            .help(model.listStyle == .hierarchy ? "Show as one list" : "Show as a hierarchy")
        }
    }
}

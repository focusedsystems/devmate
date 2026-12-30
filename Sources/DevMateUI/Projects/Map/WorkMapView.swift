import AppKit
import DevMateCore
import SwiftUI

/// How items connect, drawn as a map: parents to the left, children to the
/// right, dependencies as arrows. It opens on one branch and each item opens
/// further on request. Pinch, the zoom buttons or Command-plus and
/// Command-minus zoom it; the arrow keys walk it.
struct WorkMapView: View {
    @ObservedObject var model: ProjectsModel
    /// The item it is about; nil follows the model's own focus.
    var fixedFocus: WorkItem.ID?
    /// Opens the same map larger, where there is a larger place for it.
    var onExpand: (() -> Void)?

    /// Small, inside an item: always the whole map, leaving scrolling to the
    /// view it is in.
    private var isEmbedded: Bool { onExpand != nil }

    @State private var zoom: CGFloat = 1
    @State private var pinchBase: CGFloat?
    @State private var offset: CGPoint = .zero
    @State private var viewSize: CGSize = .zero
    @State private var position = ScrollPosition(point: .zero)
    @State private var placedFor: String?
    @State private var localSelection: WorkItem.ID?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var focus: WorkItem.ID? { fixedFocus ?? model.mapFocus }
    private var selection: WorkItem.ID? { fixedFocus == nil ? model.selectedItemID : localSelection ?? fixedFocus }
    private var words: ProjectsVocabulary { model.vocabulary }

    var body: some View {
        let map = model.map(focus: focus)
        VStack(spacing: 0) {
            bar(map)
            Divider()
            if let error = model.mapError {
                Label(error, systemImage: "exclamationmark.triangle.fill").devFont(.caption)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12))
            }
            if map.nodes.isEmpty { empty } else { canvas(map) }
        }
        .task(id: focus) {
            // A list being walked with the arrow keys reads only where it stops.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            if let focus { model.loadBranch(of: focus) } else { model.loadDependencies() }
        }
        .onChange(of: focus) { _, _ in localSelection = nil }
    }

    @ViewBuilder
    private var empty: some View {
        if let focus, model.mapLoading.contains(focus) || model.isLoading {
            ProgressView("Reading how this \(words.itemNoun.lowercased()) connects…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Nothing to Map", systemImage: "point.3.connected.trianglepath.dotted",
                                   description: Text("No \(words.itemNoun.lowercased()) here has a parent or children."))
        }
    }

    // MARK: Bar

    private func bar(_ map: WorkMap) -> some View {
        HStack(spacing: 8) {
            if fixedFocus == nil, focus != nil {
                Button { model.focusMap(on: nil) } label: { Label("Overview", systemImage: "square.grid.3x3") }
                    .help("Show every top \(words.itemNoun.lowercased())")
            }
            if fixedFocus == nil, let selected = selection, selected != focus {
                Button { model.focusMap(on: selected) } label: { Label("Focus", systemImage: "scope") }
                    .help("Show the branch the selected \(words.itemNoun.lowercased()) is on")
            }
            Button { model.expandMap(true, focus: focus) } label: { Label("Expand All", systemImage: "plus.square.on.square") }
                .help("Open everything under this")
            Button { model.expandMap(false, focus: focus) } label: { Label("Collapse", systemImage: "minus.square") }
                .help("Back to one branch")
            Toggle(isOn: $model.mapShowsLinks) { Label("Links", systemImage: "arrow.triangle.branch") }
                .toggleStyle(.button)
                .help("Show dependencies and related \(words.itemNoun.lowercased())s")
            if focus.map(model.mapLoading.contains) == true { ProgressView().controlSize(.small) }
            if map.truncated {
                Text("First \(WorkMap.limit)").devFont(.caption).foregroundStyle(.secondary)
                    .help("The map stops at \(WorkMap.limit) \(words.itemNoun.lowercased())s. Collapse some to see others.")
            }
            Spacer(minLength: 0)
            if !isEmbedded { ControlGroup {
                Button { step(1 / 1.25, map) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
                    .keyboardShortcut("-", modifiers: .command).help("Zoom out (⌘-)")
                Button { setZoom(1, map) } label: { Text("\(Int((zoom * 100).rounded()))%").monospacedDigit() }
                    .keyboardShortcut("0", modifiers: .command).help("Actual size (⌘0)")
                    .accessibilityLabel("Actual size, now \(Int((zoom * 100).rounded())) percent")
                Button { step(1.25, map) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
                    .keyboardShortcut("=", modifiers: .command).help("Zoom in (⌘+)")
                Button { fit(map) } label: { Label("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
                    .keyboardShortcut("9", modifiers: .command).help("Zoom to fit (⌘9)")
            }
            .fixedSize() }
            if let onExpand {
                Button(action: onExpand) { Label("Open Larger", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .help("Open the map over the whole view")
            }
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: Canvas

    private func canvas(_ map: WorkMap) -> some View {
        GeometryReader { geo in
            let size = geo.size
            let content = WorkMapViewport.contentSize(map: map.size, view: size, zoom: zoom)
            let origin = WorkMapViewport.origin(map: map.size, view: size, zoom: zoom)
            let shown = CGRect(origin: offset, size: size).insetBy(dx: -200, dy: -120)
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { focused = true }
                    // As large as the view and moved with it: a canvas the size
                    // of a wide-open map would be past what can be drawn.
                    WorkMapConnectors(map: map, zoom: zoom, origin: CGPoint(x: origin.x - offset.x, y: origin.y - offset.y),
                                      selection: selection)
                        .frame(width: size.width, height: size.height)
                        .offset(x: offset.x, y: offset.y)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    ForEach(map.nodes.filter { frame($0, origin).intersects(shown) }) { node in
                        let rect = frame(node, origin)
                        WorkMapNodeView(model: model, node: node, zoom: zoom, isSelected: node.id == selection,
                                        isLoading: model.mapLoading.contains(node.id),
                                        blockers: model.graph.blockers(of: node.id).count,
                                        progress: model.graph.childSummary(of: node.id, short: true))
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                            .onTapGesture(count: 2) { open(node.id) }
                            .simultaneousGesture(TapGesture().onEnded { select(node.id) })
                            .contextMenu { menu(node) }
                    }
                }
                .frame(width: content.width, height: content.height, alignment: .topLeading)
            }
            .scrollPosition($position)
            .scrollDisabled(isEmbedded)
            .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { _, new in offset = new }
            .gesture(isEmbedded ? nil : MagnifyGesture().onChanged { value in
                let base = pinchBase ?? zoom
                pinchBase = base
                let anchor = CGPoint(x: value.startAnchor.x * size.width, y: value.startAnchor.y * size.height)
                setZoom(base * value.magnification, map, anchor: anchor, animated: false)
            }.onEnded { _ in pinchBase = nil })
            .onAppear { viewSize = size; place(map) }
            .onChange(of: size) { _, new in viewSize = new; place(map) }
            .onChange(of: focus) { _, _ in place(map) }
            .onChange(of: map.nodes.count) { _, _ in place(map) }
        }
        .background(Color(nsColor: .textBackgroundColor))
        // The bottom of the view belongs to the list's own footer.
        .overlay(alignment: isEmbedded ? .bottomLeading : .topLeading) { WorkMapLegend(map: map).padding(10) }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onMoveCommand { direction in move(direction, map) }
        .onKeyPress(.return) { act { open($0) } }
        .onKeyPress(.space) { act { id in if let node = map.node(id) { toggle(node) } } }
        .onCopyCommand {
            guard let item = map.node(selection)?.item else { return [] }
            return [NSItemProvider(object: "\(model.provider.reference(for: item)) \(item.title)\n\(item.url)" as NSString)]
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Map of \(map.nodes.count) \(words.itemNoun.lowercased())s")
    }

    private func frame(_ node: WorkMap.Node, _ origin: CGPoint) -> CGRect {
        CGRect(x: node.frame.minX * zoom + origin.x, y: node.frame.minY * zoom + origin.y,
               width: node.frame.width * zoom, height: node.frame.height * zoom)
    }

    @ViewBuilder
    private func menu(_ node: WorkMap.Node) -> some View {
        if node.canExpand { Button("Expand") { model.setMapExpanded(node.id, true) } }
        if node.canCollapse { Button("Collapse") { model.setMapExpanded(node.id, false) } }
        if fixedFocus == nil, node.id != focus { Button("Focus on This") { select(node.id); model.focusMap(on: node.id) } }
        Divider()
        WorkItemMenuItems(model: model, item: node.item)
    }

    // MARK: Actions

    private func act(_ action: (WorkItem.ID) -> Void) -> KeyPress.Result {
        guard let selection else { return .ignored }
        action(selection)
        return .handled
    }

    private func select(_ id: WorkItem.ID) {
        focused = true
        if fixedFocus == nil { model.selectMapItem(id) } else { localSelection = id }
    }

    private func open(_ id: WorkItem.ID) {
        if model.mapLightbox != nil { model.mapLightbox = nil }
        model.presentLightbox(id)
    }

    private func toggle(_ node: WorkMap.Node) {
        if node.canCollapse { model.setMapExpanded(node.id, false) } else if node.canExpand { model.setMapExpanded(node.id, true) }
    }

    private func move(_ direction: MoveCommandDirection, _ map: WorkMap) {
        let way: WorkMap.Direction = switch direction {
        case .up: .up
        case .down: .down
        case .left: .left
        default: .right
        }
        guard let next = map.neighbour(of: selection, way) else { return }
        select(next)
        guard let node = map.node(next) else { return }
        let rect = frame(node, WorkMapViewport.origin(map: map.size, view: viewSize, zoom: zoom))
        if !CGRect(origin: offset, size: viewSize).contains(rect) { centre(node, map) }
    }

    // MARK: Zoom

    private func step(_ factor: CGFloat, _ map: WorkMap) { setZoom(zoom * factor, map) }

    private func setZoom(_ value: CGFloat, _ map: WorkMap, anchor: CGPoint? = nil, animated: Bool = true) {
        let new = WorkMapViewport.clamp(value)
        guard new != zoom else { return }
        let anchor = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let point = WorkMapViewport.offset(keeping: anchor, from: zoom, to: new, offset: offset, map: map.size, view: viewSize)
        withAnimation(animated && !reduceMotion ? .easeOut(duration: 0.15) : nil) {
            zoom = new
            position.scrollTo(point: point)
        }
    }

    private func fit(_ map: WorkMap) {
        zoom = WorkMapViewport.fit(map: map.size, view: viewSize)
        position.scrollTo(point: .zero)
    }

    private func centre(_ node: WorkMap.Node, _ map: WorkMap) {
        let point = WorkMapViewport.offset(centring: CGPoint(x: node.frame.midX, y: node.frame.midY), map: map.size,
                                           view: viewSize, zoom: zoom)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { position.scrollTo(point: point) }
    }

    /// Fits a map when it first opens, but never so small it cannot be read:
    /// past that it opens at a readable size on the item it is about. A map
    /// that grows afterwards leaves the zoom alone.
    private func place(_ map: WorkMap) {
        if isEmbedded {
            zoom = WorkMapViewport.fit(map: map.size, view: viewSize)
            return
        }
        let key = focus ?? "overview"
        guard placedFor != key, viewSize.width > 60, !map.nodes.isEmpty else { return }
        if focus.map(model.mapLoading.contains) != true { placedFor = key }
        zoom = max(WorkMapViewport.fit(map: map.size, view: viewSize), 0.7)
        if let node = map.node(focus) { centre(node, map) } else { position.scrollTo(point: .zero) }
    }
}

/// The lines between items: solid from parent to child, an arrow from a
/// blocker to what waits for it, dotted between related items.
private struct WorkMapConnectors: View {
    let map: WorkMap
    let zoom: CGFloat
    let origin: CGPoint
    let selection: WorkItem.ID?

    var body: some View {
        Canvas { context, size in
            let frames = Dictionary(uniqueKeysWithValues: map.nodes.map { node in
                (node.id, CGRect(x: node.frame.minX * zoom + origin.x, y: node.frame.minY * zoom + origin.y,
                                 width: node.frame.width * zoom, height: node.frame.height * zoom))
            })
            let bounds = CGRect(origin: .zero, size: size)
            for edge in map.edges {
                guard let from = frames[edge.from], let to = frames[edge.to], from.union(to).intersects(bounds) else { continue }
                let lit = edge.from == selection || edge.to == selection
                switch edge.kind {
                case .child:
                    context.stroke(Self.curve(from, to), with: .color(lit ? .accentColor : .secondary),
                                   style: StrokeStyle(lineWidth: (lit ? 2 : 1.25) * max(zoom, 0.6)))
                case .blocks:
                    let path = Self.curve(from, to)
                    context.stroke(path, with: .color(.red), style: StrokeStyle(lineWidth: 1.75 * max(zoom, 0.6)))
                    context.fill(Self.arrow(into: to, from: from, size: 8 * max(zoom, 0.6)), with: .color(.red))
                case .related:
                    context.stroke(Self.curve(from, to), with: .color(.blue),
                                   style: StrokeStyle(lineWidth: 1.5 * max(zoom, 0.6), dash: [2, 4]))
                }
            }
        }
    }

    /// Side to side when one is right of the other; down the right edge when
    /// they share a column.
    static func curve(_ from: CGRect, _ to: CGRect) -> Path {
        Path { path in
            if from.maxX <= to.minX || to.maxX <= from.minX {
                let forward = from.maxX <= to.minX
                let start = CGPoint(x: forward ? from.maxX : from.minX, y: from.midY)
                let end = CGPoint(x: forward ? to.minX : to.maxX, y: to.midY)
                let middle = (start.x + end.x) / 2
                path.move(to: start)
                path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: end.y))
            } else {
                let reach = max(from.maxX, to.maxX) + from.width * 0.12
                path.move(to: CGPoint(x: from.maxX, y: from.midY))
                path.addCurve(to: CGPoint(x: to.maxX, y: to.midY), control1: CGPoint(x: reach, y: from.midY),
                              control2: CGPoint(x: reach, y: to.midY))
            }
        }
    }

    static func arrow(into to: CGRect, from: CGRect, size: CGFloat) -> Path {
        let entersLeft = from.maxX <= to.minX
        let tip = CGPoint(x: entersLeft ? to.minX : to.maxX, y: to.midY)
        let back = entersLeft ? tip.x - size : tip.x + size
        return Path { path in
            path.move(to: tip)
            path.addLine(to: CGPoint(x: back, y: tip.y - size * 0.55))
            path.addLine(to: CGPoint(x: back, y: tip.y + size * 0.55))
            path.closeSubpath()
        }
    }
}

/// One item on the map: a filled shape with its icon and title, and its
/// number, state and progress below once there is room to read them.
private struct WorkMapNodeView: View {
    @ObservedObject var model: ProjectsModel
    let node: WorkMap.Node
    let zoom: CGFloat
    let isSelected: Bool
    let isLoading: Bool
    let blockers: Int
    let progress: String?

    private var item: WorkItem { node.item }
    private var showsDetails: Bool { zoom >= 0.55 }

    private var fill: Color {
        if isSelected { return .accentColor }
        let kind = WorkKindStyle.color(item.kind)
        return kind.opacity(node.role == .focus ? 0.32 : 0.14)
    }

    var body: some View {
        HStack(spacing: 7 * zoom) {
            WorkItemIcon(item: item)
                .font(.system(size: 14 * zoom))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(WorkKindStyle.color(item.kind)))
            VStack(alignment: .leading, spacing: 2 * zoom) {
                Text(item.title)
                    .font(.system(size: 12.5 * zoom, weight: node.role == .focus ? .bold : .medium))
                    .lineLimit(showsDetails ? 1 : 2)
                if showsDetails {
                    HStack(spacing: 5 * zoom) {
                        if let link = node.role.linkTitle { Text(link).fontWeight(.semibold) }
                        Text(verbatim: "#\(item.number)").monospacedDigit()
                        Circle().fill(isSelected ? .white : WorkStateColor.color(for: item)).frame(width: 7 * zoom, height: 7 * zoom)
                        Text(item.stateName)
                        if let progress { Text(progress) }
                        if blockers > 0 { Label("\(blockers)", systemImage: "hand.raised.fill").labelStyle(.titleAndIcon) }
                    }
                    .font(.system(size: 10.5 * zoom))
                    .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isLoading { ProgressView().controlSize(.mini) } else { expander }
        }
        .foregroundStyle(isSelected ? .white : .primary)
        .opacity(item.isOpen || isSelected ? 1 : 0.65)
        .padding(.horizontal, 9 * zoom)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 9 * zoom, style: .continuous).fill(Color(nsColor: .textBackgroundColor))
            RoundedRectangle(cornerRadius: 9 * zoom, style: .continuous).fill(fill)
        }
        .contentShape(Rectangle())
        .help(Text(verbatim: "\(item.kind.map { "\($0) " } ?? "")#\(item.number) \(item.title)\n\(item.stateName)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: node.isExpanded ? "Collapse" : "Expand") {
            model.setMapExpanded(node.id, !node.isExpanded)
        }
        .accessibilityAction(named: "Open") { model.presentLightbox(node.id) }
    }

    @ViewBuilder
    private var expander: some View {
        if node.canExpand || node.canCollapse {
            Button { model.setMapExpanded(node.id, !node.canCollapse) } label: {
                Text(node.canCollapse ? "−" : node.hiddenChildren > 0 ? "+\(node.hiddenChildren)" : "+")
                    .font(.system(size: 11 * zoom, weight: .bold)).monospacedDigit()
                    .padding(.horizontal, 6 * zoom).padding(.vertical, 2 * zoom)
                    .background(isSelected ? Color.white.opacity(0.25) : Color.primary.opacity(0.12), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(node.canCollapse ? "Collapse" : node.role == .ancestor ? "Show its other children" : "Show its children")
        }
    }

    private var spoken: String {
        var parts = [node.role.linkTitle, item.kind, "\(item.number)", item.title, item.stateName, progress].compactMap { $0 }
        if blockers > 0 { parts.append("blocked by \(blockers)") }
        parts.append("level \(node.depth + 1)")
        if node.hiddenChildren > 0 { parts.append("\(node.hiddenChildren) not shown") }
        return parts.joined(separator: ", ")
    }
}

/// Says what the lines mean, naming only the kinds the map has.
private struct WorkMapLegend: View {
    let map: WorkMap

    var body: some View {
        let kinds = Set(map.edges.map(\.kind))
        if kinds.contains(.blocks) || kinds.contains(.related) {
            HStack(spacing: 12) {
                entry("Parent to child", .secondary, dash: [])
                if kinds.contains(.blocks) { entry("Blocks", .red, dash: [], arrow: true) }
                if kinds.contains(.related) { entry("Related", .blue, dash: [2, 4]) }
            }
            .devFont(.caption)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private func entry(_ title: String, _ color: Color, dash: [CGFloat], arrow: Bool = false) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 0) {
                Path { $0.move(to: CGPoint(x: 0, y: 4)); $0.addLine(to: CGPoint(x: 20, y: 4)) }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.75, dash: dash)).frame(width: 20, height: 8)
                if arrow { Image(systemName: "arrowtriangle.right.fill").font(.system(size: 7)).foregroundStyle(color) }
            }
            .accessibilityHidden(true)
            Text(title)
        }
    }
}

/// The map on its own over the Projects view, for digging in.
struct WorkMapLightbox: View {
    @ObservedObject var model: ProjectsModel
    let id: WorkItem.ID

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.35).contentShape(Rectangle())
                    .onTapGesture { close() }.accessibilityHidden(true)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "point.3.connected.trianglepath.dotted").accessibilityHidden(true)
                        Text(model.graph.items[id].map { "#\($0.number) \($0.title)" } ?? "Map").devFont(.headline).lineLimit(1)
                        Spacer()
                        Button("Open in Map View") { close(); model.showMap(of: id) }
                        Button(action: close) { Label("Close", systemImage: "xmark") }
                            .labelStyle(.iconOnly).keyboardShortcut(.cancelAction).help("Close (Esc)")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    Divider()
                    WorkMapView(model: model, fixedFocus: id)
                }
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
                .frame(width: geo.size.width * 0.94, height: geo.size.height * 0.92)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
            }
        }
        .onExitCommand(perform: close)
    }

    private func close() { model.mapLightbox = nil }
}

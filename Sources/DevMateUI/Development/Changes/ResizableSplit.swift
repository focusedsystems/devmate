import AppKit
import SwiftUI

/// Two panes one above the other with a divider the person drags. Where the
/// divider sits is kept per window in scene storage, as a share of the height,
/// and starts at 45 percent for the top.
struct ResizableSplit<Top: View, Bottom: View>: View {
    @SceneStorage("devmate.changes.split") private var stored = ResizableSplit.defaultFraction
    /// The position last chosen here. Scene storage keeps nothing in a view an
    /// app hosts outside a SwiftUI scene, and the divider must still stay put.
    @State private var chosen: Double?
    @State private var dragStart: Double?
    @State private var live: Double?
    /// Without the bottom pane the top one has the whole height, and the divider keeps its place for when it returns.
    let showsBottom: Bool
    /// Follows the place of the bottom pane, whether it is shown or not.
    let place: ChangesPaneAnchor?
    let top: Top
    let bottom: Bottom

    static var defaultFraction: Double { 0.45 }
    static var minimumPane: CGFloat { 120 }
    private static var handle: CGFloat { 9 }

    init(showsBottom: Bool = true, place: ChangesPaneAnchor? = nil,
         @ViewBuilder top: () -> Top, @ViewBuilder bottom: () -> Bottom) {
        self.showsBottom = showsBottom
        self.place = place
        self.top = top()
        self.bottom = bottom()
    }

    /// The fraction kept within what leaves both panes their minimum height.
    static func clamped(_ fraction: Double, height: CGFloat) -> Double {
        guard height > minimumPane * 2 + handle else { return defaultFraction }
        let low = Double(minimumPane / height), high = 1 - low
        return min(max(fraction, low), high)
    }

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let fraction = Self.clamped(live ?? chosen ?? stored, height: height)
            let topHeight = max(0, (height - Self.handle) * fraction)
            VStack(spacing: 0) {
                top.frame(height: showsBottom ? topHeight : height)
                if showsBottom {
                    divider(height: height, fraction: fraction)
                    bottom.frame(maxHeight: .infinity)
                }
            }
            .background(alignment: .bottom) {
                if let place {
                    ChangesPaneAnchorView(anchor: place).frame(height: max(0, height - Self.handle - topHeight))
                }
            }
        }
    }

    private func keep(_ fraction: Double) {
        chosen = fraction
        stored = fraction
    }

    private func divider(height: CGFloat, fraction: Double) -> some View {
        ZStack {
            Divider()
            SplitHandle(
                changed: { distance in
                    let start = dragStart ?? fraction
                    dragStart = start
                    live = Self.clamped(start + Double(distance / max(1, height - Self.handle)), height: height)
                },
                ended: {
                    if let live { keep(live) }
                    live = nil
                    dragStart = nil
                },
                reset: { keep(Self.defaultFraction) })
        }
        .frame(height: Self.handle)
        .accessibilityElement()
        .accessibilityLabel("Divider between changed files and diff")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent for the file list")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.05 : -0.05
            keep(Self.clamped(fraction + step, height: height))
        }
        .help("Drag to resize. Double-click to reset.")
    }
}

/// The divider's grab area: an AppKit view, so it tracks the whole drag
/// whatever the panes beside it do with the mouse, takes the first click in a
/// window behind, and shows the resize pointer over its whole height.
struct SplitHandle: NSViewRepresentable {
    /// The pointer is this far below where the drag began.
    let changed: (CGFloat) -> Void
    let ended: () -> Void
    let reset: () -> Void

    func makeNSView(context: Context) -> HandleView {
        let view = HandleView()
        view.handle = self
        return view
    }

    func updateNSView(_ view: HandleView, context: Context) { view.handle = self }

    final class HandleView: NSView {
        var handle: SplitHandle?
        private var start: CGFloat?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                start = nil
                handle?.reset()
            } else {
                start = event.locationInWindow.y
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            handle?.changed(start - event.locationInWindow.y)
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            start = nil
            handle?.ended()
        }
    }
}

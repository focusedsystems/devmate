import AppKit
import SwiftUI

/// Two panes one above the other with a divider the person drags. Where the
/// divider sits is kept per window in scene storage, as a share of the height,
/// and starts at 45 percent for the top.
struct ResizableSplit<Top: View, Bottom: View>: View {
    @SceneStorage("devmate.changes.split") private var stored = ResizableSplit.defaultFraction
    @State private var dragStart: Double?
    @State private var live: Double?
    let top: Top
    let bottom: Bottom

    static var defaultFraction: Double { 0.45 }
    static var minimumPane: CGFloat { 120 }
    private static var handle: CGFloat { 9 }

    init(@ViewBuilder top: () -> Top, @ViewBuilder bottom: () -> Bottom) {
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
            let fraction = Self.clamped(live ?? stored, height: height)
            let topHeight = max(0, (height - Self.handle) * fraction)
            VStack(spacing: 0) {
                top.frame(height: topHeight)
                divider(height: height, fraction: fraction)
                bottom.frame(maxHeight: .infinity)
            }
        }
    }

    private func divider(height: CGFloat, fraction: Double) -> some View {
        ZStack {
            Color.clear
            Divider()
        }
        .frame(height: Self.handle)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let start = dragStart ?? fraction
                dragStart = start
                live = Self.clamped(start + Double(value.translation.height / max(1, height - Self.handle)), height: height)
            }
            .onEnded { _ in
                if let live { stored = live }
                live = nil
                dragStart = nil
            })
        .onTapGesture(count: 2) { stored = Self.defaultFraction }
        .accessibilityElement()
        .accessibilityLabel("Divider between changed files and diff")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent for the file list")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.05 : -0.05
            stored = Self.clamped(fraction + step, height: height)
        }
        .help("Drag to resize. Double-click to reset.")
    }
}

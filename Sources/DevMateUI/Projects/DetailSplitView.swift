import AppKit
import SwiftUI

/// A list beside a detail pane with a draggable divider, the way Mail and
/// Xcode lay out a sidebar and its content.
///
/// Until the person drags the divider, the list opens at a quarter of the
/// width, or wider when the rows marked with ``View/splitSidebarFit()`` need
/// more to show unclipped. Once dragged, the detail keeps the share of the
/// width it was given (`fraction`), and that is saved when the divider is let
/// go. A `fraction` of zero or less means the person has not dragged it.
///
/// The list sits on the sidebar material and the detail on the content
/// background, with a separator between them, so the two read as different
/// columns. While the divider is being dragged only this view updates.
public struct DetailSplitView<Leading: View, Trailing: View>: View {
    @Binding var fraction: Double
    let showsDetail: Bool
    let minLeading: CGFloat
    let minTrailing: CGFloat
    let leadingIsSidebar: Bool
    let leading: () -> Leading
    let trailing: () -> Trailing

    @State private var dragFraction: Double?
    @State private var dragStart: Double?
    @State private var hoveringDivider = false
    /// The widest the marked rows have asked to be, so a label that changes
    /// as time passes does not make the list jitter.
    @State private var fit: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The list's share of the width until the person drags the divider.
    public static var defaultLeadingFraction: Double { 0.25 }

    /// `showsDetail: false` gives the list the whole width; keep it true for a
    /// list whose detail should stay put while nothing is selected.
    /// `leadingIsSidebar: false` leaves the list on the content background,
    /// for a table or board rather than a source list.
    public init(fraction: Binding<Double>, showsDetail: Bool, minLeading: CGFloat = 320, minTrailing: CGFloat = 440,
                leadingIsSidebar: Bool = true,
                @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder trailing: @escaping () -> Trailing) {
        _fraction = fraction
        self.showsDetail = showsDetail
        self.minLeading = minLeading
        self.minTrailing = minTrailing
        self.leadingIsSidebar = leadingIsSidebar
        self.leading = leading
        self.trailing = trailing
    }

    public var body: some View {
        GeometryReader { geo in
            let total = geo.size.width
            let detail = showsDetail ? Self.detailWidth(total: total, fraction: dragFraction ?? fraction, fit: fit,
                                                        minLeading: minLeading, minTrailing: minTrailing) : 0
            HStack(spacing: 0) {
                leading()
                    .frame(width: max(total - detail - (showsDetail ? 1 : 0), 0))
                    .background { if leadingIsSidebar { SidebarMaterial() } }
                    .clipped()
                if showsDetail {
                    divider(total: total, detail: detail)
                    trailing()
                        .frame(width: detail)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipped()
                        .transition(.move(edge: .trailing))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: showsDetail)
        }
        .onPreferenceChange(SplitSidebarFitKey.self) { width in
            let width = width.rounded(.up)
            if width > fit { fit = width }
        }
        .onDisappear(perform: endHover)
    }

    /// The detail's width. Before the person drags, the list takes a quarter
    /// of `total`, or `fit` or `minLeading` when either is wider; after, the
    /// detail takes `fraction` of it. Either way both keep their minimums
    /// where the width allows, the detail first.
    static func detailWidth(total: CGFloat, fraction: Double, fit: CGFloat = 0, minLeading: CGFloat,
                            minTrailing: CGFloat) -> CGFloat {
        let wanted: CGFloat
        if fraction > 0 {
            wanted = total * fraction
        } else {
            let list = max(total * defaultLeadingFraction, fit, minLeading)
            wanted = total - list
        }
        let upper = max(total - max(minLeading, fraction > 0 ? 0 : fit), minTrailing)
        return min(max(wanted, minTrailing), upper)
    }

    private func endHover() {
        if hoveringDivider { NSCursor.pop() }
        hoveringDivider = false
    }

    private func divider(total: CGFloat, detail: CGFloat) -> some View {
        let shown = total > 0 ? Double(detail / total) : 0.5
        return Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .contentShape(Rectangle().inset(by: -4))
            .onHover { inside in
                guard inside != hoveringDivider else { return }
                hoveringDivider = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear(perform: endHover)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        guard total > 0 else { return }
                        let start = dragStart ?? shown
                        dragStart = start
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            dragFraction = min(max(start - value.translation.width / total, 0.1), 0.9)
                        }
                    }
                    .onEnded { _ in
                        if let dragFraction { fraction = dragFraction }
                        dragFraction = nil
                        dragStart = nil
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Detail width")
            .accessibilityValue("\(Int((shown * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: fraction = min(shown + 0.05, 0.9)
                case .decrement: fraction = max(shown - 0.05, 0.1)
                @unknown default: break
                }
            }
    }
}

/// The widest a split's list needs to be for the marked rows to show whole.
struct SplitSidebarFitKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

public extension View {
    /// Marks rows a ``DetailSplitView``'s list must show unclipped when it
    /// opens, such as its filter bar: the list opens at least as wide as
    /// they ask to be.
    func splitSidebarFit() -> some View { modifier(SplitSidebarFit()) }
}

/// Measures the rows at their own width with a hidden copy behind them, since
/// the rows themselves are laid out at the list's width.
private struct SplitSidebarFit: ViewModifier {
    func body(content: Content) -> some View {
        content.background(alignment: .leading) {
            content
                .fixedSize(horizontal: true, vertical: false)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(key: SplitSidebarFitKey.self, value: geo.size.width)
                    }
                }
        }
    }
}

/// The system's sidebar material, as behind a source list in Mail or Xcode.
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

import AppKit
import SwiftUI

/// A native segmented control whose segments share its width equally, as a
/// sidebar's view switcher does in Xcode. SwiftUI's segmented picker sizes
/// each segment to its label, so a picker stretched across a sidebar leaves
/// the extra room at the ends.
struct EqualSegmentedControl<Value: Hashable>: NSViewRepresentable {
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String
    var accessibilityLabel = ""

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentStyle = .automatic
        control.trackingMode = .selectOne
        control.segmentDistribution = .fillEqually
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        if control.segmentCount != options.count { control.segmentCount = options.count }
        for (index, option) in options.enumerated() where control.label(forSegment: index) != title(option) {
            control.setLabel(title(option), forSegment: index)
        }
        if let index = options.firstIndex(of: selection), control.selectedSegment != index {
            control.selectedSegment = index
        }
        control.setAccessibilityLabel(accessibilityLabel)
    }

    /// As wide as offered; its labels' width when nothing is offered, which
    /// is what a `ViewThatFits` checks against.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView control: NSSegmentedControl, context: Context) -> CGSize? {
        let natural = control.intrinsicContentSize
        guard let width = proposal.width, width.isFinite else { return natural }
        return CGSize(width: max(width, natural.width), height: natural.height)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: EqualSegmentedControl

        init(_ parent: EqualSegmentedControl) { self.parent = parent }

        @objc func changed(_ control: NSSegmentedControl) {
            let index = control.selectedSegment
            guard parent.options.indices.contains(index) else { return }
            parent.selection = parent.options[index]
        }
    }
}

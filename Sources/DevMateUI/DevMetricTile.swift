import SwiftUI

/// The small graph in a tile.
public enum DevTileGraph {
    /// A share of a whole, split into named parts that can each be chosen.
    public struct Segment: Identifiable {
        public var label: String
        public var count: Int
        public var color: Color
        /// The count as it is shown, such as "59.2M".
        public var text: String
        public var id: String { label }

        public init(_ label: String, count: Int, color: Color, text: String? = nil) {
            self.label = label
            self.count = count
            self.color = color
            self.text = text ?? count.formatted()
        }
    }

    public struct Bar: Identifiable {
        /// A letter or two under the bar.
        public var label: String
        /// What the bar counts, in full, for the tooltip and VoiceOver.
        public var name: String
        public var count: Int
        /// The bar for now, drawn stronger than the others.
        public var isCurrent: Bool
        /// The count as it is shown, such as "59.2M".
        public var text: String
        public var id: String { name }

        public init(_ label: String, name: String, count: Int, isCurrent: Bool = true, text: String? = nil) {
            self.label = label
            self.name = name
            self.count = count
            self.isCurrent = isCurrent
            self.text = text ?? count.formatted()
        }
    }

    /// Something to open from the tile.
    public struct Link: Identifiable {
        public var label: String
        public var help: String
        public var open: @MainActor () -> Void
        public var id: String { label }

        public init(_ label: String, help: String, open: @escaping @MainActor () -> Void) {
            self.label = label
            self.help = help
            self.open = open
        }
    }

    case none
    case segments([Segment], chosen: String?, choose: @MainActor (String) -> Void)
    /// A part of a whole, from 0 to 1, and what the whole is.
    case share(Double, of: String)
    case bars([Bar])
    case links([Link], more: Int)
}

/// A figure with its name and a small graph of what is in it. Clicking the
/// tile does its action; parts of the graph that can be chosen do their own.
/// It fills the width it is given.
public struct DevMetricTile: View {
    private let title: String
    private let value: String
    private let spokenValue: String
    private let detail: String?
    private let graph: DevTileGraph
    private let isOn: Bool
    private let help: String
    private let action: () -> Void
    @Environment(\.devMateFontScale) private var scale

    public init(_ title: String, value: Int, detail: String? = nil, graph: DevTileGraph = .none, isOn: Bool = false,
                help: String = "", action: @escaping () -> Void) {
        self.init(title, value: value.formatted(), detail: detail, graph: graph, isOn: isOn, help: help, action: action)
    }

    /// A figure that is not a plain whole number, such as "59.2M", "16%" or a
    /// dash. `spokenValue` is what VoiceOver reads in its place, such as the
    /// number in full, or "unknown" for a dash.
    public init(_ title: String, value: String, spokenValue: String? = nil, detail: String? = nil, graph: DevTileGraph = .none,
                isOn: Bool = false, help: String = "", action: @escaping () -> Void) {
        self.title = title
        self.value = value
        self.spokenValue = spokenValue ?? value
        self.detail = detail
        self.graph = graph
        self.isOn = isOn
        self.help = help
        self.action = action
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(title).devFont(.caption).lineLimit(1)
                if let detail {
                    Spacer(minLength: 0)
                    Text(detail).devFont(.caption).lineLimit(1).foregroundStyle(Color.secondary)
                }
            }
            .allowsHitTesting(false)
            HStack(alignment: .bottom, spacing: 10) {
                Text(value).appFont(fixed: 20, weight: .semibold).monospacedDigit().fixedSize()
                    .allowsHitTesting(false)
                Spacer(minLength: 0)
                picture
            }
            .frame(height: 34 * CGFloat(scale))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            Button(action: action) {
                // A tint and an outline rather than a solid fill, so the
                // graph keeps its colours while its tile is on.
                RoundedRectangle(cornerRadius: 8).fill(isOn ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.07))
                    .overlay { if isOn { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2) } }
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(spokenLabel)
            .accessibilityValue(spoken)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }

    @ViewBuilder
    private var picture: some View {
        switch graph {
        case .none: EmptyView()
        case .segments(let segments, let chosen, let choose): SegmentGraph(segments: segments, chosen: chosen, choose: choose)
        case .share(let part, let whole):
            VStack(alignment: .trailing, spacing: 3) {
                Capsule().fill(Color.accentColor.opacity(0.22)).frame(height: 7)
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule().fill(Color.accentColor).frame(width: part > 0 ? max(7, proxy.size.width * min(part, 1)) : 0)
                        }
                    }
                Text("\(part.formatted(.percent.precision(.fractionLength(0)))) of \(whole)").devFont(.caption).lineLimit(1)
                    .foregroundStyle(Color.secondary)
            }
            .frame(maxWidth: 150)
            .padding(.bottom, 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        case .bars(let bars): BarGraph(bars: bars, action: action)
        case .links(let links, let more):
            HStack(spacing: 6) {
                ForEach(links) { link in
                    Button(link.label, action: link.open).buttonStyle(.plain).foregroundStyle(Color.accentColor)
                        .help(link.help).accessibilityLabel("Open \(link.help)")
                }
                if more > 0 { Text("+\(more)").foregroundStyle(Color.secondary).fixedSize() }
            }
            .devFont(.caption).lineLimit(1).truncationMode(.tail)
            .padding(.bottom, 4)
        }
    }

    var spokenLabel: String { "\(title), \(spokenValue)" }

    var spoken: String {
        switch graph {
        case .none, .links: ""
        case .segments(let segments, _, _): segments.map { "\($0.label) \($0.text)" }.joined(separator: ", ")
        case .share(let part, let whole): "\(part.formatted(.percent.precision(.fractionLength(0)))) of \(whole)"
        case .bars(let bars): bars.map { "\($0.name) \($0.text)" }.joined(separator: ", ")
        }
    }
}

/// Upright bars from a shared baseline, each with a letter or two under it.
private struct BarGraph: View {
    let bars: [DevTileGraph.Bar]
    let action: () -> Void
    @Environment(\.devMateFontScale) private var scale

    var body: some View {
        let top = max(1, bars.map(\.count).max() ?? 1)
        let width: CGFloat = bars.count > 4 ? 10 : 26
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(bars) { bar in
                VStack(spacing: 1) {
                    Spacer(minLength: 0)
                    UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                        .fill(bar.count == 0 ? Color.secondary.opacity(0.35) : Color.accentColor.opacity(bar.isCurrent ? 1 : 0.6))
                        .frame(height: bar.count == 0 ? 1 : max(2, 21 * CGFloat(scale) * CGFloat(bar.count) / CGFloat(top)))
                    Text(bar.label).appFont(fixed: 9).foregroundStyle(Color.secondary).fixedSize()
                }
                .frame(width: width * CGFloat(scale))
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
                .help("\(bar.name): \(bar.text)")
            }
        }
        .accessibilityHidden(true)
    }
}

/// One bar of parts with a gap between each, and a legend that says how many
/// are in each part. Both can be clicked.
private struct SegmentGraph: View {
    let segments: [DevTileGraph.Segment]
    let chosen: String?
    let choose: @MainActor (String) -> Void

    var body: some View {
        let total = max(1, segments.map(\.count).reduce(0, +))
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                let room = proxy.size.width - CGFloat(max(0, segments.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(segments) { segment in
                        part(segment) {
                            Rectangle().fill(segment.color)
                                .frame(width: max(3, room * CGFloat(segment.count) / CGFloat(total)))
                        }
                    }
                }
            }
            .frame(height: 9)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            HStack(spacing: 10) {
                ForEach(segments) { segment in
                    part(segment) {
                        HStack(spacing: 4) {
                            Circle().fill(segment.color).frame(width: 7, height: 7)
                            Text(segment.label).fontWeight(chosen == segment.label ? .semibold : nil)
                            Text(segment.text).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .fixedSize()
                    }
                }
            }
            .devFont(.caption)
        }
        .padding(.bottom, 2)
        .accessibilityElement(children: .contain)
    }

    private func part<Content: View>(_ segment: DevTileGraph.Segment, @ViewBuilder content: () -> Content) -> some View {
        Button { choose(segment.label) } label: { content().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .opacity(chosen != nil && chosen != segment.label ? 0.4 : 1)
            .help(chosen == segment.label ? "Show everything again" : "\(segment.label): \(segment.text). Show only these")
            .accessibilityLabel("\(segment.label), \(segment.text)")
            .accessibilityAddTraits(chosen == segment.label ? .isSelected : [])
    }
}

/// Tiles in one row that share its width by weight, none narrower than it
/// asks. The row asks for the sum of those, so a wider form can give way to a
/// plainer one with `ViewThatFits`.
public struct DevTileRow: Layout {
    public struct Share: LayoutValueKey, Sendable {
        public static let defaultValue = Share(minimum: 112, weight: 1)
        public var minimum: CGFloat
        public var weight: CGFloat
    }

    public var spacing: CGFloat

    public init(spacing: CGFloat = 8) { self.spacing = spacing }

    private func widths(_ subviews: Subviews, in width: CGFloat?) -> [CGFloat] {
        let shares = subviews.map { $0[Share.self] }
        let gaps = spacing * CGFloat(max(0, shares.count - 1))
        let least = shares.map(\.minimum).reduce(0, +)
        let extra = max(0, (width ?? 0) - gaps - least)
        let weight = max(1, shares.map(\.weight).reduce(0, +))
        return shares.map { $0.minimum + extra * $0.weight / weight }
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(subviews, in: proposal.width.flatMap { $0.isFinite ? $0 : nil })
        let height = zip(subviews, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)), height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(subviews, in: bounds.width)) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

extension View {
    /// The least width a tile takes in a `DevTileRow`, and its share of what
    /// is left over.
    public func devTileShare(minimum: CGFloat, weight: CGFloat = 1) -> some View {
        layoutValue(key: DevTileRow.Share.self, value: DevTileRow.Share(minimum: minimum, weight: weight))
    }
}

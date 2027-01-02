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
/// It fills the width it is given, and draws in the tint around it, which is
/// the accent colour unless a view sets another.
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
                Text(title).devFont(.caption).lineLimit(1).allowsHitTesting(false)
                if let detail {
                    Spacer(minLength: 0)
                    // Takes the pointer for its tooltip, so it has to pass the
                    // click on.
                    Text(detail).devFont(.caption).lineLimit(1).foregroundStyle(Color.secondary)
                        .contentShape(Rectangle()).onTapGesture(perform: action).help(Text(verbatim: detail))
                }
            }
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
                RoundedRectangle(cornerRadius: 8).fill(isOn ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(Color.primary.opacity(0.07)))
                    .overlay { if isOn { RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 2) } }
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
                Capsule().fill(.tint.opacity(0.22)).frame(height: 7)
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule().fill(.tint).frame(width: part > 0 ? max(7, proxy.size.width * min(part, 1)) : 0)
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
                    Button(link.label, action: link.open).buttonStyle(.plain).foregroundStyle(.tint)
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
struct BarGraph: View {
    let bars: [DevTileGraph.Bar]
    let action: () -> Void
    @Environment(\.devMateFontScale) private var scale

    var body: some View {
        let top = max(1, bars.map(\.count).max() ?? 1)
        let width: CGFloat = bars.count > 4 ? 10 : 26
        let step = Self.labelStep(bars.map(\.label), pitch: width + 2)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(bars.enumerated()), id: \.element.id) { index, bar in
                VStack(spacing: 1) {
                    Spacer(minLength: 0)
                    UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                        .fill(bar.count == 0 ? AnyShapeStyle(Color.secondary.opacity(0.35)) : AnyShapeStyle(.tint.opacity(bar.isCurrent ? 1 : 0.6)))
                        .frame(height: bar.count == 0 ? 1 : max(2, 21 * CGFloat(scale) * CGFloat(bar.count) / CGFloat(top)))
                    Text((bars.count - 1 - index).isMultiple(of: step) ? bar.label : " ").appFont(fixed: 9).foregroundStyle(Color.secondary).fixedSize()
                }
                .frame(width: width * CGFloat(scale))
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
                .help("\(bar.name): \(bar.text)")
            }
        }
        .accessibilityHidden(true)
    }

    /// Labels every bar, or every second or third counting back from the last
    /// when the labels are too wide to sit side by side. Both widths are at
    /// the standard text size, and grow together.
    static func labelStep(_ labels: [String], pitch: CGFloat) -> Int {
        let widest = CGFloat(labels.map(\.count).max() ?? 0) * 5.6 + 3
        return max(1, Int((widest / pitch).rounded(.up)))
    }
}

/// One bar of parts with a gap between each, and a legend that says how many
/// are in each part. Both can be clicked.
struct SegmentGraph: View {
    let segments: [DevTileGraph.Segment]
    let chosen: String?
    let choose: @MainActor (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                let widths = Self.widths(segments.map(\.count), in: proxy.size.width)
                HStack(spacing: 2) {
                    ForEach(Array(zip(segments, widths)), id: \.0.id) { segment, width in
                        part(segment) { Rectangle().fill(segment.color).frame(width: width) }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .frame(height: 9)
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

    /// Each part's width, with 2 points between parts. A part too small to see
    /// gets a little more than its share, which the others give up, so
    /// together they fill the bar and no more.
    static func widths(_ counts: [Int], in width: CGFloat, least: CGFloat = 4) -> [CGFloat] {
        let room = max(0, width - CGFloat(max(0, counts.count - 1)) * 2)
        guard room > least * CGFloat(counts.count) else { return counts.map { _ in room / CGFloat(max(1, counts.count)) } }
        var small = Set<Int>()
        while true {
            let rest = counts.indices.filter { !small.contains($0) }
            let total = CGFloat(max(1, rest.map { counts[$0] }.reduce(0, +)))
            let left = room - least * CGFloat(small.count)
            let found = rest.filter { left * CGFloat(counts[$0]) / total < least }
            if found.isEmpty || found.count == rest.count {
                return counts.indices.map { small.contains($0) ? least : left * CGFloat(counts[$0]) / total }
            }
            small.formUnion(found)
        }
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
/// asks, or than its text and graph need when it does not say. The row asks for the sum of those, so a wider form can give way to a
/// plainer one with `ViewThatFits`.
public struct DevTileRow: Layout {
    public struct Share: LayoutValueKey, Sendable {
        public static let defaultValue = Share(minimum: nil, weight: 1)
        /// Nil for the width the tile's own text and graph need.
        public var minimum: CGFloat?
        public var weight: CGFloat
    }

    public var spacing: CGFloat
    /// The most a tile is given for its own text, so one long name cannot take
    /// the row.
    static let mostForContent: CGFloat = 340

    public init(spacing: CGFloat = 8) { self.spacing = spacing }

    /// What a tile's content asks for, up to the limit, but never less than
    /// the parts that cannot be cut short, such as a legend, which would
    /// otherwise run into the tile's edge.
    private static func contentWidth(_ subview: LayoutSubview) -> CGFloat {
        let wanted = subview.sizeThatFits(.unspecified).width
        let least = subview.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
        return max(min(mostForContent, wanted), least).rounded(.up)
    }

    private func widths(_ subviews: Subviews, in width: CGFloat?) -> [CGFloat] {
        let shares = subviews.map { $0[Share.self] }
        let gaps = spacing * CGFloat(max(0, shares.count - 1))
        let minimums = zip(subviews, shares).map { subview, share in
            share.minimum ?? Self.contentWidth(subview)
        }
        let least = minimums.reduce(0, +)
        let extra = max(0, (width ?? 0) - gaps - least)
        let weight = max(1, shares.map(\.weight).reduce(0, +))
        return zip(minimums, shares).map { $0 + extra * $1.weight / weight }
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
    /// is left over. Without a minimum the tile takes what its content needs.
    public func devTileShare(minimum: CGFloat? = nil, weight: CGFloat = 1) -> some View {
        layoutValue(key: DevTileRow.Share.self, value: DevTileRow.Share(minimum: minimum, weight: weight))
    }
}

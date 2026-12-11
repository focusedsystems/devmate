import DevMateCore
import SwiftUI

/// Lays a lightbox detail view out across the width it has, following
/// `LightboxColumns`: stacked when narrow, reading beside fields at a laptop
/// size, and reading, discussion and fields as three independently scrolling
/// columns on a large display. The columns fill the width: the reading text
/// keeps a readable measure from the leading edge and the fields column sits
/// at the trailing edge, so no empty gutter opens on either side.
struct LightboxColumnsView<Reading: View, Discussion: View, Composer: View, Side: View>: View {
    /// False when the view has no discussion worth its own column.
    var hasDiscussion: Bool = true
    @ViewBuilder var reading: () -> Reading
    @ViewBuilder var discussion: () -> Discussion
    /// The new-comment field. Pinned under the discussion column when it has
    /// one, so it stays in reach however long the thread is.
    @ViewBuilder var composer: () -> Composer
    @ViewBuilder var side: () -> Side

    var body: some View {
        GeometryReader { geo in
            let plan = LightboxColumns.plan(width: geo.size.width, hasDiscussion: hasDiscussion)
            arranged(plan)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
    }

    @ViewBuilder
    private func arranged(_ plan: LightboxColumns) -> some View {
        switch plan.arrangement {
        case .stacked:
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    readingColumn
                    sectionDivider
                    discussionColumn
                    sectionDivider
                    composer()
                    sectionDivider
                    side()
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .readingAndSide:
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        readingColumn
                        sectionDivider
                        discussionColumn
                        sectionDivider
                        composer()
                    }
                    .frame(maxWidth: Self.measure, alignment: .leading)
                    .modifier(ColumnPadding())
                }
                .frame(width: plan.readingWidth)

                Divider()

                sideColumn
                    .frame(width: plan.sideWidth)
            }

        case .readingDiscussionAndSide:
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    readingColumn
                        .frame(maxWidth: Self.measure, alignment: .leading)
                        .modifier(ColumnPadding())
                }
                .frame(width: plan.readingWidth)

                Divider()

                VStack(spacing: 0) {
                    ScrollView {
                        discussionColumn
                            .modifier(ColumnPadding())
                    }
                    Divider()
                    composer()
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                }
                .frame(width: plan.discussionWidth)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Discussion")

                Divider()

                sideColumn
                    .frame(width: plan.sideWidth)
            }
        }
    }

    /// The reading text's widest line, less the column's own padding.
    private static var measure: CGFloat { LightboxColumns.readingMax - 40 }

    private var readingColumn: some View {
        reading()
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var discussionColumn: some View {
        discussion()
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sideColumn: some View {
        ScrollView {
            side()
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Details")
    }

    private var sectionDivider: some View {
        Divider().padding(.vertical, 10)
    }
}

private struct ColumnPadding: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

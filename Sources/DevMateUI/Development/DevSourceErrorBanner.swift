import SwiftUI

/// The sources that failed while others returned rows, in a bar above the
/// list. It starts collapsed to one line, opens to name each source and its
/// message, and can be dismissed. A different set of failures brings it back,
/// and a read where every source succeeds removes it.
struct DevSourceErrorBanner: View {
    let errors: [String]
    @State private var dismissed: [String] = []
    @State private var isExpanded = false

    var body: some View {
        if !errors.isEmpty, errors != dismissed {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    DisclosureGroup(isExpanded: $isExpanded) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(errors, id: \.self) { error in
                                Text(error)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.top, 2)
                    } label: {
                        Label(summary, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Button {
                        dismissed = errors
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                }
                .appFont(.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.bar)
                Divider()
            }
            .accessibilityElement(children: .contain)
        }
    }

    private var summary: String {
        errors.count == 1 ? "1 source could not be read" : "\(errors.count) sources could not be read"
    }
}

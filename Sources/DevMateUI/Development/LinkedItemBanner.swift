import DevMateCore
import SwiftUI

/// Above a list: that a link's item is being read, or why it could not be.
/// Nothing shows once the item has arrived.
struct LinkedItemBanner: View {
    @ObservedObject var model: DevelopmentModel

    var body: some View {
        if let link = model.link {
            switch link.phase {
            case .reading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading \(link.address.title)…").appFont(.body)
                    Spacer()
                    Button("Dismiss") { model.dismissLink() }
                }
                .padding(8)
                .background(.bar)
                .accessibilityElement(children: .combine)
            case .failed(let message):
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Could not read \(link.address.title): \(message)")
                        .appFont(.body).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Button("Retry") { model.retryLink() }
                    if let web = link.address.webAddress {
                        Button("Open in Browser") { DevWeb.open(web) }
                    }
                    Button("Dismiss") { model.dismissLink() }
                }
                .padding(8)
                .background(.bar)
                .accessibilityElement(children: .contain)
            case .shown:
                EmptyView()
            }
        }
    }
}

/// Where a list would say "nothing open" because every repository failed: the
/// reasons, and a way to read again.
struct DevReadFailure: View {
    let what: String
    let errors: [String]
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Could Not Read \(what)", systemImage: "exclamationmark.triangle")
        } description: {
            Text(errors.prefix(3).joined(separator: "\n") + (errors.count > 3 ? "\n…and \(errors.count - 3) more" : ""))
                .textSelection(.enabled)
        } actions: {
            Button("Retry", action: retry)
        }
    }
}

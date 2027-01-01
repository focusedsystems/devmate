import AppKit
import DevMateCore
@preconcurrency import MarkdownUI
import SwiftUI

// MARK: Text size

private struct DevMateFontScaleKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    /// Multiplies every size in DevMate's views, for an app with its own zoom.
    public var devMateFontScale: Double {
        get { self[DevMateFontScaleKey.self] }
        set { self[DevMateFontScaleKey.self] = newValue }
    }
}

enum DevTextStyle {
    case title3, headline, body, callout, subheadline, footnote, caption

    var size: CGFloat {
        switch self {
        case .title3: return 16
        case .headline: return 14
        case .body, .callout: return 13
        case .subheadline: return 12
        case .footnote, .caption: return 11
        }
    }

    var weight: Font.Weight { self == .headline ? .semibold : .regular }
}

private struct DevFontModifier: ViewModifier {
    @Environment(\.devMateFontScale) private var scale
    let style: DevTextStyle
    let weight: Font.Weight?

    func body(content: Content) -> some View {
        content.font(.system(size: (style.size * CGFloat(scale)).rounded(), weight: weight ?? style.weight))
    }
}

extension View {
    func devFont(_ style: DevTextStyle, weight: Font.Weight? = nil) -> some View {
        modifier(DevFontModifier(style: style, weight: weight))
    }
}

// MARK: Markdown

/// Provider Markdown. Text can be selected and copied, a link opens only when
/// it is http(s), and an image loads only when the provider allows its address.
struct WorkMarkdown: View {
    let content: String
    let provider: any ProjectsProvider
    var emptyText = "No description."
    /// Loads an allowed image with the app's sign-in, when it has one.
    var imageLoader: (@Sendable (URL) async -> Data?)?

    var body: some View {
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(emptyText).devFont(.body).foregroundStyle(.secondary)
        } else {
            let allows: @Sendable (URL?) -> Bool = { [provider] in provider.allowsImage($0) }
            // Markdown shows inserted text's tags as text, so they are left out.
            Markdown(content.replacingOccurrences(of: "</?(?:ins|u)>", with: "", options: .regularExpression))
                .markdownTheme(.basic)
                .markdownImageProvider(AllowlistedImageProvider(allows: allows, note: provider.vocabulary.imagePolicyNote, loader: imageLoader))
                .markdownInlineImageProvider(AllowlistedInlineImageProvider(allows: allows))
                .textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction(url) : .discarded
                })
        }
    }
}

/// Any image the provider does not allow shows a placeholder naming its host,
/// so an issue cannot plant a tracking pixel.
struct AllowlistedImageProvider: ImageProvider {
    let allows: @Sendable (URL?) -> Bool
    let note: String
    var loader: (@Sendable (URL) async -> Data?)?

    @ViewBuilder
    func makeImage(url: URL?) -> some View {
        if allows(url), let url, let loader {
            AuthenticatedImage(url: url, loader: loader)
        } else if allows(url) {
            DefaultImageProvider.default.makeImage(url: url)
        } else {
            Label("Image not loaded\(url?.host.map { " (\($0))" } ?? "")", systemImage: "photo")
                .devFont(.caption)
                .foregroundStyle(.secondary)
                .padding(6)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                .help(note)
        }
    }
}

struct AllowlistedInlineImageProvider: InlineImageProvider {
    struct Blocked: Error {}
    let allows: @Sendable (URL?) -> Bool

    func image(with url: URL, label: String) async throws -> Image {
        guard allows(url) else { throw Blocked() }
        return try await DefaultInlineImageProvider.default.image(with: url, label: label)
    }
}

// MARK: Small views

struct TagChip: View {
    let tag: WorkTag

    var body: some View {
        Text(tag.name)
            .devFont(.caption, weight: .medium)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(TagColor.color(tag.color) ?? Color.secondary.opacity(0.25), in: Capsule())
            .foregroundStyle(TagColor.readable(on: tag.color))
            .help(tag.description ?? tag.name)
            .accessibilityLabel(tag.name)
    }
}

enum TagColor {
    static func rgb(_ hex: String?) -> (Double, Double, Double)? {
        guard var hex else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit), let value = Int(hex, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    static func color(_ hex: String?) -> Color? {
        rgb(hex).map { Color(red: $0.0, green: $0.1, blue: $0.2) }
    }

    /// Black on light colours, white on dark ones.
    static func readable(on hex: String?) -> Color {
        guard let (r, g, b) = rgb(hex) else { return .primary }
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.6 ? .black : .white
    }
}

struct WorkStateIcon: View {
    let item: WorkItem

    private var symbol: String {
        if item.isOpen { return "smallcircle.filled.circle" }
        return item.resolution == .notPlanned ? "slash.circle" : "checkmark.circle"
    }

    private var tint: Color {
        if item.isOpen { return .green }
        return item.resolution == .notPlanned ? .secondary : .purple
    }

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(tint)
            .accessibilityLabel(item.stateName)
    }
}

/// An item's type as a symbol and colour, for providers whose items have
/// types. Common type names get their own symbol; any other gets a page.
enum WorkKindStyle {
    static func symbol(_ kind: String?) -> String {
        switch (kind ?? "").lowercased() {
        case "initiative", "epic": return "crown.fill"
        case "workstream", "feature": return "trophy.fill"
        case "deliverable", "user story", "product backlog item", "story": return "checkmark.square.fill"
        case "task": return "list.clipboard.fill"
        case "bug": return "ladybug.fill"
        case "issue", "impediment": return "exclamationmark.triangle.fill"
        default: return "doc.fill"
        }
    }

    /// A type's colours: one dark enough for white text and for an icon on a
    /// light background, and a brighter one for an icon on a dark background.
    struct Shade: Equatable {
        let deep: UInt32, bright: UInt32

        static func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }

    static func shade(_ kind: String?) -> Shade {
        switch (kind ?? "").lowercased() {
        case "initiative", "epic": return Shade(deep: 0xC2410C, bright: 0xFB923C)
        case "workstream", "feature": return Shade(deep: 0x7E22CE, bright: 0xC084FC)
        case "deliverable", "user story", "product backlog item", "story": return Shade(deep: 0x15803D, bright: 0x4ADE80)
        case "task": return Shade(deep: 0xA16207, bright: 0xFACC15)
        case "bug": return Shade(deep: 0xB91C1C, bright: 0xF87171)
        case "issue", "impediment": return Shade(deep: 0xBE185D, bright: 0xF472B6)
        default: return Shade(deep: 0x4B5563, bright: 0x9CA3AF)
        }
    }

    /// For an icon, on whatever the window's background is.
    static func color(_ kind: String?) -> Color {
        let shade = shade(kind)
        return Color(nsColor: NSColor(name: nil) { appearance in
            Shade.color(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? shade.bright : shade.deep)
        })
    }

    /// Behind white text.
    static func fill(_ kind: String?) -> Color { Color(nsColor: Shade.color(shade(kind).deep)) }
}

/// The type icon when the item has a type, else its open or closed icon.
struct WorkItemIcon: View {
    let item: WorkItem
    /// In place of the type's own colour, on a coloured background.
    var tint: Color?

    var body: some View {
        if let kind = item.kind {
            Image(systemName: WorkKindStyle.symbol(kind))
                .foregroundStyle(tint ?? WorkKindStyle.color(kind))
                .help(kind)
                .accessibilityLabel(kind)
        } else {
            WorkStateIcon(item: item)
        }
    }
}

/// An item's type in a pill. Every pill is the same width, so a column of
/// them lines up, and white on a solid colour, so each can be read.
struct WorkKindBadge: View {
    let kind: String
    @Environment(\.devMateFontScale) private var scale

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: WorkKindStyle.symbol(kind)).imageScale(.small).frame(width: 12 * CGFloat(scale))
            Text(kind).lineLimit(1).minimumScaleFactor(0.75)
        }
        .devFont(.caption, weight: .semibold)
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .frame(width: (104 * CGFloat(scale)).rounded(), height: (18 * CGFloat(scale)).rounded())
        .background(WorkKindStyle.fill(kind), in: Capsule())
        .help(kind)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind)
    }
}

/// A state's colour: grey before work starts, blue while it is under way,
/// orange once resolved, green when done. Unknown open states are blue.
enum WorkStateColor {
    static func color(for item: WorkItem) -> Color { color(named: item.stateName, isOpen: item.isOpen) }

    static func color(named name: String, isOpen: Bool = true) -> Color {
        switch name.lowercased() {
        case "new", "to do", "proposed", "open": return .gray
        case "active", "in progress", "doing", "committed": return .blue
        case "resolved", "removed", "cut": return .orange
        case "closed", "done", "completed": return .green
        default: return isOpen ? .blue : .green
        }
    }
}

/// A coloured dot and the state's name.
struct WorkStateLabel: View {
    let item: WorkItem

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(WorkStateColor.color(for: item)).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(item.stateName).lineLimit(1)
        }
    }
}

struct WorkStateBadge: View {
    let item: WorkItem

    var body: some View {
        WorkStateLabel(item: item)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(WorkStateColor.color(for: item).opacity(0.12), in: Capsule())
            .accessibilityElement(children: .combine)
    }
}

/// A dismissible line saying something failed.
struct ProjectsErrorBanner: View {
    @Binding var message: String?

    var body: some View {
        if let message {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).devFont(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                Button("Dismiss") { self.message = nil }
            }
            .padding(10)
            .background(Color.orange.opacity(0.12))
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}

/// Says a card went back, with Try Again.
struct MoveFailureBanner: View {
    @ObservedObject var model: ProjectsModel

    var body: some View {
        if let failure = model.moveFailure {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.uturn.backward.circle.fill").foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("“\(failure.title)” could not move to \(failure.destination), so it went back.")
                        .devFont(.callout, weight: .medium)
                    Text(failure.message).devFont(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Try Again") { model.retryFailedMove() }
                Button("Dismiss") { model.moveFailure = nil }
            }
            .padding(10)
            .background(Color.red.opacity(0.12))
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .contain)
        }
    }
}

struct ProjectsLoadFooter: View {
    let isLoading: Bool
    let loadedAt: Date?
    let errors: [String]
    let count: String
    /// Says the host would not give the whole list.
    var truncation: String?
    /// How far the list has been read, while it is.
    var progress: WorkLoadProgress?

    var body: some View {
        HStack(spacing: 6) {
            if isLoading { ProgressView().controlSize(.small) }
            if !errors.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help(errors.joined(separator: "\n"))
                    .accessibilityLabel("Some could not be read")
            }
            Text(text).devFont(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(8)
    }

    private var text: String {
        var parts = [count]
        if let truncation { parts.append(truncation) }
        if let progress { parts.append(progress.text) }
        else if let loadedAt { parts.append("updated \(loadedAt.formatted(date: .omitted, time: .shortened))") }
        else if isLoading { parts.append("reading…") }
        if !errors.isEmpty { parts.append("\(errors.count) not read") }
        return parts.joined(separator: " · ")
    }
}

enum WorkTime {
    static func relative(_ date: Date?) -> String {
        guard let date else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

enum WorkLinks {
    static func open(_ address: String?) {
        guard let address, let url = URL(string: address),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }

    static func copy(_ text: String, url: String? = nil) {
        let board = NSPasteboard.general
        board.clearContents()
        if let url, let link = URL(string: url) { board.writeObjects([link as NSURL]) }
        board.setString(text, forType: .string)
    }
}

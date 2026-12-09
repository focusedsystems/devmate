import AppKit
import SwiftUI

/// Where the Development and Projects views put their own controls.
public enum DevMateControlsPlacement: Sendable {
    /// In the window's toolbar, with its search field.
    case windowToolbar
    /// In a header inside the view, so the view adds nothing to the window's
    /// toolbar. For an app whose toolbar has its own search or a centred
    /// control that must not move.
    case pane
    /// Like `.pane`, without the search field, for an app that owns the
    /// window's single search field and drives `model.search` (Development)
    /// and `model.query.search` (Projects) from it. Every other control stays.
    case paneWithoutSearch

    /// Whether the in-view header draws its own search field.
    var showsPaneSearch: Bool { self == .pane }
}

/// The header that holds a view's controls when they are not in the window's
/// toolbar. The search field is one view at every width, so resizing the
/// window keeps the cursor in it; only the leading controls change form.
struct PaneHeader<Leading: View, Actions: View>: View {
    var search: Binding<String>?
    let prompt: String
    var onSubmit: (() -> Void)?
    @ViewBuilder let leading: Leading
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                leading.layoutPriority(1)
                Spacer(minLength: 0)
                actions.labelStyle(.iconOnly)
                if let search {
                    GlassSearchField(text: search, prompt: prompt, controlSize: .regular, onSubmit: onSubmit, takesFind: true)
                        .frame(minWidth: 110, idealWidth: 220, maxWidth: 260)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Divider()
        }
    }
}

/// The Development views as a native segmented control, or a pop-up menu
/// where the segments do not fit.
struct PaneSegmentPicker: View {
    @Binding var selection: DevelopmentModel.Segment
    let segments: [DevelopmentModel.Segment]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker.pickerStyle(.segmented).fixedSize()
            picker.pickerStyle(.menu).fixedSize()
        }
    }

    private var picker: some View {
        Picker("Development View", selection: $selection) {
            ForEach(segments, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .accessibilityLabel("Development View")
    }
}

/// A search field that can take Command-F. It leaves the shortcut to anything
/// with a Find of its own, such as a text editor or a terminal, by acting only
/// while the window, a list or another field has the keyboard.
final class FindableSearchField: NSSearchField {
    var takesFind = false

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if takesFind, Self.isFind(event), let window, window.isKeyWindow,
           !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty,
           Self.yieldsFind(window.firstResponder) {
            return window.makeFirstResponder(self)
        }
        return super.performKeyEquivalent(with: event)
    }

    static func isFind(_ event: NSEvent) -> Bool {
        event.type == .keyDown
            && event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
            && event.charactersIgnoringModifiers?.lowercased() == "f"
    }

    static func yieldsFind(_ responder: NSResponder?) -> Bool {
        switch responder {
        case nil, is NSWindow, is NSTableView: return true
        case let text as NSTextView: return text.isFieldEditor
        default: return false
        }
    }
}

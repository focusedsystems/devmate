import AppKit
import SwiftUI

/// Whose search field filters the Development and Projects lists. The views
/// switch and the other controls sit in the window's toolbar at every
/// placement, beside Back and Forward, so neither view adds a row of its own
/// above its lists.
public enum DevMateControlsPlacement: Sendable {
    /// The view's own search field, in the window's toolbar.
    case windowToolbar
    /// The same as `.windowToolbar`. It once put the controls in a header
    /// row inside the view, and stays so apps that pass it keep building.
    case pane
    /// No search field of the view's own, for an app that owns the window's
    /// single search field and drives `model.search` (Development) and
    /// `model.query.search` (Projects) from it.
    case paneWithoutSearch

    /// Whether the view adds a search field of its own.
    var showsOwnSearch: Bool { self != .paneWithoutSearch }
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

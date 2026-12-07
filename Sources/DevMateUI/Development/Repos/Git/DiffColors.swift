import AppKit
import SwiftUI

/// The one colour definition for removed lines, shared by every surface
/// that draws a deletion: diff rows, gutter bars, hunk and file headers,
/// removed-line counts, the deleted status chip, the word-level highlight
/// inside a changed line and the Removed chart series. All of them are
/// built on system red and adapt to light and dark, so a removal is never
/// orange. Conflicted files stay orange so they remain distinct from deleted.
public enum DiffColors {
    /// Text and counts for removals: system red, darkened in light mode so
    /// it keeps contrast on a white background.
    public static let removedText = Color(nsColor: removedTextColor)
    /// Row fill behind a removed line.
    public static let removedFill = Color(nsColor: removedFillColor)
    /// The gutter bar beside a removed line, the status chip and chart series.
    public static let removedGutter = Color(nsColor: .systemRed)
    /// Highlight over the words that changed inside a removed line.
    public static let removedWordHighlight = Color(nsColor: removedWordHighlightColor)
    /// Conflicted files, kept apart from deleted ones.
    public static let conflicted = Color(nsColor: .systemOrange)

    public static let removedTextColor = dynamic(light: darker(.systemRed), dark: .systemRed)
    public static let removedFillColor = dynamic(light: NSColor.systemRed.withAlphaComponent(0.14),
                                                 dark: NSColor.systemRed.withAlphaComponent(0.22))
    public static let removedWordHighlightColor = dynamic(light: NSColor.systemRed.withAlphaComponent(0.30),
                                                          dark: NSColor.systemRed.withAlphaComponent(0.42))

    private static func darker(_ color: NSColor) -> NSColor {
        color.blended(withFraction: 0.25, of: .black) ?? color
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}

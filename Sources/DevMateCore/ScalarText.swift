import Foundation

/// Checks and escapes that look at unicode scalars, not Characters.
///
/// A Character is a whole grapheme cluster, so an apostrophe or a slash that
/// is followed by a combining mark is a different Character from `"'"` or
/// `"/"`, and `contains`, `hasPrefix`, `split` and a default
/// `replacingOccurrences` all walk straight past it. The receiving program
/// still sees the plain ASCII byte first. Anything that guards a path, an
/// option or a quoted string compares scalars instead.
public extension String {
    func containsScalar(_ scalar: Unicode.Scalar) -> Bool {
        unicodeScalars.contains(scalar)
    }

    func hasScalarPrefix(_ scalar: Unicode.Scalar) -> Bool {
        unicodeScalars.first == scalar
    }

    /// Every one of these scalars replaced, whatever mark follows it.
    func replacingScalars(_ replacements: [Unicode.Scalar: String]) -> String {
        var out = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            if let text = replacements[scalar] { out.append(contentsOf: text.unicodeScalars) } else { out.append(scalar) }
        }
        return String(out)
    }

    /// Safe as HTML text and inside a quoted attribute.
    var escapingHTML: String {
        replacingScalars(["&": "&amp;", "<": "&lt;", ">": "&gt;", "\"": "&quot;", "'": "&#39;"])
    }

    /// Every `'` doubled, which is how SQL-style and WIQL string literals escape one.
    var doublingSingleQuotes: String {
        var out = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            out.append(scalar)
            if scalar == "'" { out.append(scalar) }
        }
        return String(out)
    }
}

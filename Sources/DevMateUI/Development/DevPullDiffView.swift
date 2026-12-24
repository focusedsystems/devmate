import DevMateGit
import SwiftUI

/// One file of a pull request's changes, drawn inline in the viewer's page:
/// a header naming the file and its counts, then each hunk side by side or as
/// one column, as `layout` says. Long lines wrap, so both sides stay in view.
struct DevPullDiffFile: View {
    let file: DiffFile
    let layout: DiffLayout
    @State private var isExpanded: Bool

    init(file: DiffFile, layout: DiffLayout, startsExpanded: Bool = true) {
        self.file = file
        self.layout = layout
        _isExpanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded {
                if file.hunks.isEmpty {
                    Text("Binary or mode-only change, no text diff.")
                        .appFont(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                } else {
                    ForEach(file.hunks) { hunk in DevPullDiffHunk(hunk: hunk, layout: layout) }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var header: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .appFont(fixed: 10, weight: .semibold)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                GitFileGlyph(relativePath: file.displayPath)
                Text(file.displayPath).appFont(.callout, weight: .semibold).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if file.insertions > 0 { Text("+\(file.insertions)").appFont(.caption, design: .monospaced).foregroundStyle(.green) }
                if file.deletions > 0 { Text("−\(file.deletions)").appFont(.caption, design: .monospaced).foregroundStyle(DiffColors.removedText) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(file.displayPath)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .contextMenu {
            Button("Copy Path") { DevWeb.copy(file.displayPath) }
        }
    }
}

struct DevPullDiffHunk: View {
    let hunk: DiffHunk
    let layout: DiffLayout
    private let emphasis: [UUID: Range<Int>]

    init(hunk: DiffHunk, layout: DiffLayout) {
        self.hunk = hunk
        self.layout = layout
        emphasis = Self.intralineEmphasis(hunk.lines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(hunk.header)
                .appFont(.caption, design: .monospaced)
                .foregroundStyle(.blue)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.08))
            if layout == .split {
                ForEach(hunk.splitRows) { row in
                    HStack(spacing: 0) {
                        DevDiffCell(line: row.left, number: row.left?.oldLine, emphasis: row.left.flatMap { emphasis[$0.id] })
                        Divider()
                        DevDiffCell(line: row.right, number: row.right?.newLine, emphasis: row.right.flatMap { emphasis[$0.id] })
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(hunk.lines) { line in
                    DevDiffCell(line: line, number: line.oldLine, secondNumber: line.newLine, showsSecondNumber: true,
                                emphasis: emphasis[line.id])
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Pairs each run of removed lines with the run of added lines after it
    /// and marks the part of each pair that differs, so the changed words
    /// stand out. Pairs with nothing in common get no mark.
    static func intralineEmphasis(_ lines: [DiffLine]) -> [UUID: Range<Int>] {
        var result: [UUID: Range<Int>] = [:]
        var i = 0
        while i < lines.count {
            guard lines[i].kind == .deletion else { i += 1; continue }
            var deletions: [Int] = []
            while i < lines.count, lines[i].kind == .deletion { deletions.append(i); i += 1 }
            var additions: [Int] = []
            while i < lines.count, lines[i].kind == .addition { additions.append(i); i += 1 }
            for (d, a) in zip(deletions, additions) {
                let old = Array(lines[d].content)
                let new = Array(lines[a].content)
                var prefix = 0
                while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
                var suffix = 0
                while suffix < old.count - prefix, suffix < new.count - prefix,
                      old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
                guard prefix + suffix > 0 else { continue }
                if prefix < old.count - suffix { result[lines[d].id] = prefix..<(old.count - suffix) }
                if prefix < new.count - suffix { result[lines[a].id] = prefix..<(new.count - suffix) }
            }
        }
        return result
    }
}

/// One diff line, or one half of a side-by-side row: line numbers, a
/// coloured gutter and the wrapped text. An empty half is shaded so the gap
/// reads as "no line here".
struct DevDiffCell: View {
    let line: DiffLine?
    let number: Int?
    var secondNumber: Int? = nil
    var showsSecondNumber = false
    var emphasis: Range<Int>?

    var body: some View {
        HStack(spacing: 0) {
            numberCell(number)
            if showsSecondNumber { numberCell(secondNumber) }
            Rectangle().fill(gutter).frame(width: 3)
            Group {
                if let line {
                    Text(Self.attributed(line, emphasis: emphasis))
                        .appFont(fixed: 12, design: .monospaced)
                        .foregroundStyle(line.kind == .noNewline ? Color.secondary : Color.primary)
                        .textSelection(.enabled)
                } else {
                    Color.clear
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(fill)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private func numberCell(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .appFont(fixed: 11, design: .monospaced)
            .foregroundStyle(.secondary)
            .frame(width: 40, alignment: .trailing)
            .padding(.trailing, 5)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color.secondary.opacity(0.05))
    }

    static func attributed(_ line: DiffLine, emphasis: Range<Int>?) -> AttributedString {
        let marker: String = switch line.kind {
        case .addition: "+ "
        case .deletion: "- "
        case .context: "  "
        case .noNewline: "\\ "
        }
        var text = AttributedString(marker + line.content)
        if let emphasis, emphasis.upperBound <= line.content.count {
            let start = text.characters.index(text.startIndex, offsetBy: marker.count + emphasis.lowerBound)
            let end = text.characters.index(start, offsetBy: emphasis.count)
            text[start..<end].backgroundColor = line.kind == .addition ? Color.green.opacity(0.32) : DiffColors.removedWordHighlight
        }
        return text
    }

    private var fill: Color {
        switch line?.kind {
        case .addition: Color.green.opacity(0.14)
        case .deletion: DiffColors.removedFill
        case .none: Color.secondary.opacity(0.06)
        default: Color.clear
        }
    }

    private var gutter: Color {
        switch line?.kind {
        case .addition: Color.green
        case .deletion: DiffColors.removedGutter
        default: Color.clear
        }
    }

    private var accessibilityText: String {
        guard let line else { return "No line" }
        let kind = switch line.kind {
        case .addition: "Added"
        case .deletion: "Removed"
        case .context: "Unchanged"
        case .noNewline: ""
        }
        return "\(kind) \(number.map { "line \($0), " } ?? "")\(line.content)"
    }
}

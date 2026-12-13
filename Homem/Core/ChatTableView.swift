import Accessibility
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Only ordinary inline formatting and web links belong in a reply. Fall back to
/// the original text, not the parser's label without the rejected destination.
enum ChatInline {
    static func render(_ string: String) -> AttributedString {
        #if os(macOS)
        render(string, codeFont: .system(size: 14, design: .monospaced))
        #else
        render(string, codeFont: .body.monospaced())
        #endif
    }

    fileprivate static func render(_ string: String, codeFont: Font) -> AttributedString {
        // Markdown can silently discard HTML, images and empty link labels.
        guard string.utf8.count <= 256 * 1024,
              string.contains("*") || string.contains("_") || string.contains("`") || string.contains("[") || string.contains("~~"),
              !hasHTML(string), !string.contains("!["), !string.contains("^["),
              !string.contains("[]("), !string.contains("]()"),
              var text = try? AttributedString(markdown: string, options: .init(
                allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace
              )) else { return AttributedString(string) }

        for run in text.runs {
            if let link = run.link {
                guard let scheme = link.scheme?.lowercased(), scheme == "https" || scheme == "http",
                      link.host()?.isEmpty == false else { return AttributedString(string) }
            }
            if let intent = run.inlinePresentationIntent {
                guard intent.isSubset(of: [.stronglyEmphasized, .emphasized, .strikethrough, .code, .softBreak, .lineBreak]) else {
                    return AttributedString(string)
                }
                if intent.contains(.code) {
                    text[run.range].font = codeFont
                    #if os(macOS)
                    text[run.range].backgroundColor = Color.secondary.opacity(0.12)
                    #else
                    text[run.range].backgroundColor = Color(uiColor: .tertiarySystemFill)
                    #endif
                }
            }
        }
        return text
    }

    /// Only a *closed*, equal-length pair of backtick runs protects tag-like text.
    /// A comparison such as x < 5 must not disable formatting elsewhere in a reply.
    private static func hasHTML(_ string: String) -> Bool {
        guard string.contains("<"), string.contains(">") else { return false }
        var rest = string[...]
        var ticks = 0
        var tagInUnclosedSpan = false
        while let character = rest.popFirst() {
            if character == "\\", ticks == 0 {
                _ = rest.popFirst()
            } else if character == "`" {
                let run = rest.prefix(while: { $0 == "`" })
                let length = 1 + run.count
                rest = rest[run.endIndex...]
                if ticks == 0 { ticks = length }
                else if ticks == length { ticks = 0; tagInUnclosedSpan = false }
            } else if character == "<", let next = rest.first,
                      next == "!" || next == "?" || next == "/" || (next.isASCII && next.isLetter) {
                if ticks == 0 { return true }
                tagInUnclosedSpan = true
            }
        }
        return tagInUnclosedSpan
    }
}

struct ChatTableView: View {
    let table: ChatTable
    var literal = false
    var summary: [String]? = nil
    var title: String? = nil
    var footnote: String? = nil

    @Environment(\.displayScale) private var displayScale
    @State private var viewportWidth: CGFloat = 0
    @State private var overflow: Edge.Set = []
    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var minColumn: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var maxColumn: CGFloat = 216
    private let cellFont = Font.body
    private let cellInset: CGFloat = 8
    private let rowMinimum: CGFloat = 34
    #else
    @ScaledMetric(relativeTo: .subheadline) private var minColumn: CGFloat = 64
    @ScaledMetric(relativeTo: .subheadline) private var maxColumn: CGFloat = 220
    private let cellFont = Font.subheadline
    private let cellInset: CGFloat = 10
    private let rowMinimum: CGFloat = 40
    #endif

    private var border: Color { .primary.opacity(0.14) }
    private var copyButton: some View { TableCopyButton(source: table.source).id(table.source) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let headings = table.header.map(render)
        let rowCount = table.rows.count + (summary == nil ? 0 : 1)
        VStack(alignment: .leading, spacing: 0) {
            if let title = title?.nonEmpty {
                HStack(spacing: 8) {
                    Text(verbatim: title).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled).accessibilityHidden(true) // Named once on the scroll container.
                    Spacer(minLength: 0)
                    copyButton
                }
            }
            ScrollView(.horizontal) {
                ChatTableLayout(alignments: table.alignments, viewport: viewportWidth, limits: minColumn...maxColumn) {
                    cells(headings, headings: headings, row: 0)
                    ForEach(table.rows.indices, id: \.self) { index in
                        cells(table.rows[index].map(render), headings: headings, row: index + 1)
                    }
                    if let summary {
                        cells(summary.map(render), headings: headings, row: rowCount, isSummary: true)
                    }
                }
                .font(cellFont.monospacedDigit())
                .textSelection(.enabled)
                .onGeometryChange(for: Edge.Set.self) { proxy in
                    guard let visible = proxy.bounds(of: .scrollView(axis: .horizontal)) else { return [] }
                    var edges: Edge.Set = []
                    if visible.minX > 0.5 { edges.insert(.leading) }
                    if visible.maxX < proxy.size.width - 0.5 { edges.insert(.trailing) }
                    return edges
                } action: { overflow = $0 }
            }
            .fixedSize(horizontal: false, vertical: true)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollIndicatorsFlash(onAppear: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
            .mask {
                // Keep a continuation cue after the native indicator fades, only at hidden edges.
                HStack(spacing: 0) {
                    if overflow.contains(.leading) { feather(from: .leading, to: .trailing) }
                    Color.black
                    if overflow.contains(.trailing) { feather(from: .trailing, to: .leading) }
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(border, lineWidth: 1 / displayScale).allowsHitTesting(false))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat.table")
            .accessibilityLabel(Text(verbatim: title?.nonEmpty ?? "Table".localized))
            .accessibilityValue(Text(verbatim: AppLocalization.format("Rows: %lld. Columns: %lld.", rowCount, headings.count)))
            .accessibilityHint(Text(verbatim: overflow.isEmpty ? "" : "Scroll horizontally for more columns.".localized))

            if title?.nonEmpty == nil { copyButton.frame(maxWidth: .infinity, alignment: .trailing) }
            if let footnote, !footnote.isEmpty {
                Text(verbatim: footnote).font(.footnote).foregroundStyle(Color.replySecondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 7)
            }
        }
        .lineLimit(nil)
    }

    private func feather(from start: UnitPoint, to end: UnitPoint) -> some View {
        LinearGradient(colors: [.clear, .black], startPoint: start, endPoint: end).frame(width: 14)
    }

    private func render(_ value: String) -> AttributedString {
        literal ? AttributedString(value) : ChatInline.render(value, codeFont: cellFont.monospaced())
    }

    private func cells(_ values: [AttributedString], headings: [AttributedString], row: Int, isSummary: Bool = false) -> some View {
        ForEach(headings.indices, id: \.self) { column in
            let heading = String(headings[column].characters).nonEmpty ?? AppLocalization.format("Column %lld", column + 1)
            let value = values[column]
            let blank = value.characters.isEmpty
            let alignment = table.alignments[column]
            Group {
                if blank {
                    // SwiftUI can drop Text("") from the accessibility tree. Give the cell
                    // a real line box without adding a selectable or copied character.
                    Text(verbatim: "\u{00A0}").textSelection(.disabled)
                } else {
                    Text(value)
                }
            }
                .fontWeight(row == 0 || isSummary ? .semibold : nil)
                .multilineTextAlignment(alignment.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(cellInset)
                .frame(maxWidth: .infinity, minHeight: rowMinimum, maxHeight: .infinity, alignment: alignment.frame(header: row == 0))
                .background(Color.secondary.opacity(row == 0 ? 0.12 : isSummary ? 0.06 : 0))
                .overlay(alignment: .top) {
                    if row > 0 { border.frame(height: 1 / displayScale).allowsHitTesting(false) }
                }
                .accessibilityElement(children: blank ? .ignore : .combine)
                .accessibilityLabel(Text(verbatim: row == 0 ? heading : AppLocalization.format("Row %lld, %@", row, heading)))
                .accessibilityValue(Text(verbatim: row == 0 ? "" : blank ? "Empty cell".localized : String(value.characters)))
                .accessibilityAddTraits(row == 0 ? .isHeader : .isStaticText)
                .accessibilitySortPriority(-Double(row * headings.count + column))
        }
    }
}

private extension ChatTable.Alignment {
    var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    func frame(header: Bool) -> SwiftUI.Alignment {
        switch self {
        case .leading: header ? .leading : .topLeading
        case .center: header ? .center : .top
        case .trailing: header ? .trailing : .topTrailing
        }
    }
}

/// A horizontal ScrollView proposes no width. Measure the actual styled cells,
/// then ask for heights again at their shared, bounded column widths.
private struct ChatTableLayout: Layout {
    let alignments: [ChatTable.Alignment]
    let viewport: CGFloat
    let limits: ClosedRange<CGFloat>

    struct Cache {
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let columns = alignments.count
        guard columns > 0, subviews.count.isMultiple(of: columns) else { cache = Cache(); return .zero }
        let cap = viewport > 0 ? min(limits.upperBound, max(limits.lowerBound, viewport - 14)) : limits.upperBound
        var widths = Array(repeating: limits.lowerBound, count: columns)
        for index in subviews.indices {
            let column = index % columns
            let ideal = subviews[index].sizeThatFits(.unspecified).width.rounded(.up)
            widths[column] = max(widths[column], min(ideal, cap))
        }
        let natural = widths.reduce(0, +)
        let textColumns = alignments.indices.filter { alignments[$0] == .leading }
        if viewport > natural {
            let flexible = textColumns.max { widths[$0] < widths[$1] } ?? 0
            widths[flexible] += viewport - natural
        } else if viewport > 0, natural > viewport {
            // Wrap verbose text first if it saves a small overflow without squeezing short fields.
            let slack = textColumns.map { max(0, widths[$0] - 2 * limits.lowerBound) }
            let available = slack.reduce(0, +)
            if natural - viewport <= available {
                for (column, space) in zip(textColumns, slack) {
                    widths[column] -= space * (natural - viewport) / available
                }
            }
        }
        var heights = Array(repeating: CGFloat.zero, count: subviews.count / columns)
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.init(width: widths[index % columns], height: nil))
            heights[index / columns] = max(heights[index / columns], size.height)
        }
        cache = Cache(widths: widths, heights: heights)
        return CGSize(width: widths.reduce(0, +), height: heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var origin = bounds.origin
        for (row, height) in cache.heights.enumerated() {
            for (column, width) in cache.widths.enumerated() {
                subviews[row * cache.widths.count + column].place(at: origin, proposal: .init(width: width, height: height))
                origin.x += width
            }
            origin.x = bounds.minX
            origin.y += height
        }
    }
}

private struct TableCopyButton: View {
    let source: String
    @State private var feedback: UUID?
    #if os(macOS)
    private let target: CGFloat = 28
    #elseif os(visionOS)
    private let target: CGFloat = 60
    #else
    private let target: CGFloat = 44
    #endif

    var body: some View {
        let label = feedback == nil ? "Copy table".localized : "Copied".localized
        Button(action: copy) {
            Image(systemName: feedback == nil ? "doc.on.doc" : "checkmark")
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: target, height: target).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect()
        #endif
        .accessibilityIdentifier("chat.table.copy")
        .accessibilityLabel(Text(verbatim: label))
        .help(label)
        .onDisappear { feedback = nil }
        .task(id: feedback) {
            guard feedback != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { feedback = nil }
        }
    }

    private func copy() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(source, forType: .string) else { return }
        #else
        UIPasteboard.general.string = source
        #endif
        feedback = UUID()
        AccessibilityNotification.Announcement("Copied".localized).post()
    }
}

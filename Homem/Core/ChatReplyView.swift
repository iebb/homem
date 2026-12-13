import SwiftUI

// Secondary labels can fall below 4.5:1 against the chat canvas in light
// appearance. Limit the adjustment to reply text; keep native materials on
// Mac and visionOS, and leave existing icon and control styles untouched.
extension Color {
    static var replySecondary: Color {
        #if os(iOS)
        Color(uiColor: UIColor { traits in
            if traits.accessibilityContrast == .high { return .label }
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 184/255, green: 184/255, blue: 192/255, alpha: 1)
            }
            return UIColor(red: 91/255, green: 91/255, blue: 101/255, alpha: 1)
        })
        #else
        .secondary
        #endif
    }
}

/// Only assistant text is routed here. Workspace files, user examples and tool
/// output stay in their literal renderers. Never feed this projection back to Memoh.
struct ChatReplyView: View, Equatable {
    let text: String
    let isFinal: Bool

    var body: some View {
        let blocks = ChatBlock.parse(text)
        let markers = listMarkers(in: blocks)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                ReplyBlock(block: blocks[index], isFinal: isFinal, widestMarker: markers[index])
                    .equatable()
                    .padding(.top, index > 0 ? gap(after: blocks[index - 1], next: blocks[index]) : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Measure a single marker column for each run (9., 10., …). Ordered
    // markers use monospaced digits, so each run needs only its longest marker.
    private func listMarkers(in blocks: [ChatBlock]) -> [String?] {
        var result = [String?](repeating: nil, count: blocks.count)
        var start = 0
        while start < blocks.count {
            guard case .ordered(let first, _) = blocks[start] else { start += 1; continue }
            var widest = first
            var end = start + 1
            while end < blocks.count, case .ordered(let marker, _) = blocks[end] {
                if marker.count > widest.count { widest = marker }
                end += 1
            }
            for index in start..<end { result[index] = widest }
            start = end
        }
        return result
    }

    private func gap(after previous: ChatBlock, next: ChatBlock) -> CGFloat {
        switch (previous, next) {
        case (.heading, _), (.bullet, .bullet), (.ordered, .ordered): 6
        case (_, .heading): 16
        default: 12
        }
    }
}

private struct ReplyBlock: View, Equatable {
    let block: ChatBlock
    let isFinal: Bool
    let widestMarker: String?

    var body: some View {
        switch block {
        case .paragraph(let text): prose(text)
        case .heading(let level, let text):
            prose(text, font: heading(level))
                .accessibilityAddTraits(.isHeader)
        case .bullet(let text): listItem("•", text: text)
        case .ordered(let marker, let text): listItem(marker, text: text)
        case .quote(let text):
            prose(text)
                .foregroundStyle(Color.replySecondary)
                .padding(.vertical, 2).padding(.leading, 15)
                .overlay(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.46)).frame(width: 3)
                }
        case .divider: Divider().frame(maxWidth: 680)
        case .table(let table): ChatTableView(table: table)
        case let .code(text, language, complete):
            if isFinal, complete, language == "spec", let tables = MemohComparison.parse(text) {
                ComparisonView(tables: tables, source: text)
            } else {
                ReplyCode(text: text, language: language)
            }
        }
    }

    private func listItem(_ marker: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ZStack(alignment: .trailing) {
                if let widestMarker { Text(verbatim: widestMarker).hidden().accessibilityHidden(true) }
                Text(verbatim: marker)
            }.font(bodyFont.monospacedDigit()).fixedSize()
            prose(text)
        }
        .frame(maxWidth: 680, alignment: .leading)
    }

    private var bodyFont: Font {
        #if os(macOS)
        .system(size: 14)
        #else
        .body
        #endif
    }

    private func heading(_ level: Int) -> Font {
        #if os(macOS)
        .system(size: level == 1 ? 19 : level == 2 ? 17 : 15, weight: .semibold)
        #else
        level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline
        #endif
    }

    private func prose(_ text: String, font: Font? = nil) -> some View {
        Text(ChatInline.render(text)).font(font ?? bodyFont)
            .lineSpacing(3).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 680, alignment: .leading)
    }
}

private struct ComparisonView: View {
    let tables: [MemohComparison]
    let source: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(tables.indices, id: \.self) { index in
                let item = tables[index]
                notes(item.precedingText)
                ChatTableView(table: item.table, literal: true, summary: item.summary,
                              title: item.title, footnote: item.footnote)
                notes(item.followingText)
            }
            Button { expanded.toggle() } label: {
                Label((expanded ? "Hide source" : "Show full source").localized,
                      systemImage: expanded ? "chevron.down" : "chevron.forward")
                    #if os(iOS)
                    .font(.subheadline.weight(.medium))
                    #else
                    .font(.subheadline)
                    #endif
                    #if !os(macOS)
                    .frame(minHeight: 44)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #if os(iOS)
            .foregroundStyle(.primary)
            #else
            .foregroundStyle(.secondary)
            #endif
            .accessibilityIdentifier("chat.source")
            if expanded { ReplyCode(text: source, language: "spec", copyAction: "Copy source") }
        }
        .onChange(of: source) { expanded = false }
    }

    private func notes(_ lines: [String]) -> some View {
        ForEach(lines.indices, id: \.self) { index in
            Text(verbatim: lines[index]).textSelection(.enabled).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 680, alignment: .leading)
        }
    }
}

private struct ReplyCode: View {
    let text: String
    let language: String?
    var copyAction = "Copy"
    var body: some View {
        #if os(macOS)
        MacCode(text: text, language: language, copyAction: copyAction)
        #else
        CodeBlockView(code: text, language: language, copyAction: copyAction)
        #endif
    }
}

extension ChatModel {
    /// A live turn can contain a balanced fence and still receive corrections.
    /// Do not present a table total as final while that reply is in progress.
    func isComplete(_ turn: JSONValue) -> Bool {
        !runtime.active || turn["turn_id"] != runtime.run["turn_id"]
    }
}

import Foundation
import HighlightSwift

struct MarkdownSegment: Equatable {
    let text: String
    let language: String?
    let isCode: Bool

    /// Keep incomplete fences readable while a reply is streaming. A shorter fence
    /// inside a code block is content, not its closing delimiter.
    static func parse(_ markdown: String) -> [MarkdownSegment] {
        var result: [MarkdownSegment] = []
        parse(markdown) { part, _, _ in result.append(part) }
        return result
    }

    /// Only a matching closing fence can mark a segment complete. Keep the full
    /// info string available without changing the language token used by callers.
    fileprivate static func parse(_ markdown: String, emit: (MarkdownSegment, Bool, String?) -> Void) {
        var buffer = ""
        var fence: Character?
        var fenceLength = 0
        var info: String?
        var opener = ""
        func flush(code: Bool, complete: Bool = false) {
            guard !buffer.isEmpty else { return }
            let language = info?.split(maxSplits: 1, whereSeparator: \.isWhitespace).first.map(String.init)
            emit(Self(text: buffer, language: code ? language : nil, isCode: code), complete, info)
            buffer = ""
        }
        let lines = markdown.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let indent = line.prefix(while: { $0 == " " }).count
            let trimmed = line.dropFirst(indent)
            let marker = trimmed.first
            let count = trimmed.prefix(while: { $0 == marker }).count
            let remainder = trimmed.dropFirst(count).trimmingCharacters(in: .whitespacesAndNewlines)
            if let delimiter = fence {
                if indent <= 3, marker == delimiter, count >= fenceLength, remainder.isEmpty {
                    // The newline immediately before a closing fence is structural.
                    if buffer.hasSuffix("\n") { buffer.removeLast() }
                    flush(code: true, complete: true)
                    info = nil
                    fenceLength = 0
                } else { buffer += line + (index < lines.count - 1 ? "\n" : "") }
            } else if indent <= 3, (marker == "`" || marker == "~"), count >= 3,
                      !(marker == "`" && remainder.contains("`")) {
                flush(code: false)
                fence = marker; fenceLength = count
                info = remainder
                opener = line + (index < lines.count - 1 ? "\n" : "")
            } else { buffer += line + (index < lines.count - 1 ? "\n" : "") }
            if fenceLength == 0 { fence = nil }
        }
        // A stream may stop immediately after its opener. Show the exact source
        // until real content arrives, without exposing a `spec` language label.
        if fence != nil, buffer.allSatisfy(\.isWhitespace) {
            buffer = opener + buffer
            info = "plaintext"
        }
        flush(code: fence != nil)
    }
}

private struct ChatLimitExceeded: Error {}

/// Block structure only. Inline Markdown stays in the strings for the native text renderer.
enum ChatBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case bullet(String)
    case ordered(marker: String, text: String)
    case quote(String)
    case divider
    case code(text: String, language: String?, complete: Bool)
    case table(ChatTable)

    /// Reserve the maximum expanded cost of a completed spec, not its JSON length.
    static let specCellLimit = 1_024

    private struct Reply {
        var blocks: [ChatBlock] = []
        var cellsLeft = 2_048

        mutating func append(_ block: ChatBlock) throws {
            guard blocks.count < 512 else { throw ChatLimitExceeded() }
            switch block {
            case .table(let table):
                let width = table.rows.reduce(table.header.count) { max($0, $1.count) }
                let cells = (table.rows.count + 1) * width
                guard cells <= cellsLeft else { throw ChatLimitExceeded() }
                cellsLeft -= cells
                blocks.append(.table(table.padded(to: width)))
            case .code(_, let language, true) where language == "spec":
                guard ChatBlock.specCellLimit <= cellsLeft else { throw ChatLimitExceeded() }
                cellsLeft -= ChatBlock.specCellLimit
                blocks.append(block)
            default:
                blocks.append(block)
            }
        }
    }

    static func parse(_ text: String) -> [ChatBlock] {
        // One budget spans every prose segment, table and fence in this reply.
        // The plaintext code path preserves copy and bypasses inline Markdown.
        let literal = ChatBlock.code(text: text, language: "plaintext", complete: false)
        guard text.utf8.count <= 256 * 1024 else { return [literal] }
        var reply = Reply()
        var exhausted = false
        MarkdownSegment.parse(text) { part, complete, info in
            guard !exhausted else { return }
            do {
                if part.isCode {
                    // Only a lone `spec` label is eligible for special handling.
                    let language = part.language == "spec" ? info : part.language
                    try reply.append(.code(text: part.text, language: language, complete: complete))
                } else {
                    try parseProse(part.text, into: &reply)
                }
            } catch {
                exhausted = true
            }
        }
        return exhausted ? [literal] : reply.blocks
    }

    private static func parseProse(_ text: String, into reply: inout Reply) throws {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var paragraphStart = 0
        func flushParagraph(before end: Int) throws {
            guard paragraphStart < end else { return }
            try reply.append(.paragraph(String(text[lines[paragraphStart].startIndex..<lines[end - 1].endIndex])))
        }

        var index = 0
        while index < lines.count {
            let start = index
            let line = lines[start]
            index += 1
            let block: ChatBlock?
            if line.allSatisfy(\.isWhitespace) {
                block = nil
            } else if let marked = markedLine(line) {
                if case .quote(let first) = marked {
                    var quote = [first]
                    while index < lines.count, case .quote(let next) = markedLine(lines[index]) {
                        quote.append(next)
                        index += 1
                    }
                    block = .quote(quote.joined(separator: "\n"))
                } else {
                    block = marked
                }
            } else if let table = try ChatTable.read(lines, start: start, end: &index) {
                block = .table(table)
            } else {
                continue
            }
            try flushParagraph(before: start)
            if let block { try reply.append(block) }
            paragraphStart = index
        }
        try flushParagraph(before: lines.count)
    }

    fileprivate static func markedLine(_ raw: Substring) -> ChatBlock? {
        guard !raw.hasPrefix("    ") else { return nil }
        let line = raw.drop(while: { $0 == " " })
        guard let first = line.first else { return nil }
        if first == ">" { return .quote(String(line.dropFirst().drop(while: \.isWhitespace))) }
        if first == "-" || first == "*" || first == "_" {
            let marks = line.filter { !$0.isWhitespace }
            if marks.count >= 3, marks.allSatisfy({ $0 == first }) { return .divider }
        }
        // ATX headings, unordered markers or up to nine digits followed by '.' or ')'.
        let marker = line.prefix(10).prefix(while: { !$0.isWhitespace })
        let rest = line[marker.endIndex...]
        guard rest.first?.isWhitespace == true else { return nil }
        let body = rest.drop(while: \.isWhitespace)
        guard !body.isEmpty, body.first != "|" else { return nil }
        if marker == "-" || marker == "*" || marker == "+" { return .bullet(String(body)) }
        if first == "#", marker.count <= 6, marker.allSatisfy({ $0 == "#" }) {
            return .heading(level: marker.count, text: String(body))
        }
        if marker.count >= 2, marker.last == "." || marker.last == ")",
           marker.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) {
            return .ordered(marker: String(marker), text: String(body))
        }
        return nil
    }
}

struct ChatTable: Equatable {
    enum Alignment: Equatable { case leading, center, trailing }
    let header: [String]
    let alignments: [Alignment]
    let rows: [[String]]
    let source: String

    /// Return compact rows until the reply budget accepts the full rectangle.
    fileprivate static func read(_ lines: [Substring], start: Int, end: inout Int) throws -> ChatTable? {
        guard end < lines.count, lines[start].contains("|"), lines[end].contains("-"),
              let separators = try row(lines[end]), let header = try row(lines[start]),
              header.count == separators.count, header.contains(where: { !$0.isEmpty }) else { return nil }
        let alignments = separators.compactMap(alignment)
        guard alignments.count == header.count else { return nil }
        end += 1
        var rows: [[String]] = []
        var width = header.count
        while end < lines.count, lines[end].contains("|"), ChatBlock.markedLine(lines[end]) == nil,
              let cells = try row(lines[end]) {
            end += 1
            width = max(width, cells.count)
            guard (rows.count + 2) * width <= 1_024, rows.count < 256 else { throw ChatLimitExceeded() }
            rows.append(cells)
        }
        let range = lines[start].startIndex..<lines[end - 1].endIndex
        return ChatTable(header: header, alignments: alignments, rows: rows, source: String(lines[start].base[range]))
    }

    fileprivate func padded(to width: Int) -> ChatTable {
        var header = self.header
        var alignments = self.alignments
        var rows = self.rows
        header += Array(repeating: "", count: width - header.count)
        alignments += Array(repeating: .leading, count: width - alignments.count)
        for index in rows.indices where rows[index].count < width {
            rows[index] += Array(repeating: "", count: width - rows[index].count)
        }
        return ChatTable(header: header, alignments: alignments, rows: rows, source: source)
    }

    private static func alignment(_ separator: String) -> Alignment? {
        let left = separator.first == ":"
        let right = separator.last == ":"
        let dashes = separator.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0)
        guard dashes.count >= 3, dashes.allSatisfy({ $0 == "-" }) else { return nil }
        return right ? (left ? .center : .trailing) : .leading
    }

    private static let maxColumns = 32

    /// Only structural pipes count. Preserve Markdown escapes except the table's
    /// own \| escape, and match runs of backticks without searching ahead.
    private static func row(_ raw: Substring) throws -> [String]? {
        guard !raw.hasPrefix("    "), !raw.hasPrefix("\t"), raw.contains("|") else { return nil }
        let line = raw.trimmingCharacters(in: .whitespaces)
        var cells: [String] = []
        var cell = ""
        var ticks = 0
        var hasPipe = false
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            let next = line.index(after: index)
            if character == "\\", next < line.endIndex, ticks == 0 || line[next] == "|" {
                if line[next] != "|" { cell.append(character) }
                cell.append(line[next])
                index = line.index(after: next)
                continue
            }
            if character == "`" {
                let run = line[index...].prefix(while: { $0 == "`" })
                if ticks == 0 { ticks = run.count }
                else if ticks == run.count { ticks = 0 }
                cell.append(contentsOf: run)
                index = run.endIndex
                continue
            }
            if character == "|", ticks == 0 {
                hasPipe = true
                if index != line.startIndex {
                    cells.append(cell.trimmingCharacters(in: .whitespaces))
                    if cells.count > maxColumns { throw ChatLimitExceeded() }
                    cell = ""
                }
            } else {
                cell.append(character)
            }
            index = next
        }
        guard hasPipe, ticks == 0 else { return nil }
        if !cell.isEmpty { cells.append(cell.trimmingCharacters(in: .whitespaces)) }
        guard cells.count <= maxColumns else { throw ChatLimitExceeded() }
        return cells.isEmpty ? nil : cells
    }
}

struct ToolCodeContent: Equatable {
    let text: String
    let language: String
    init(_ value: JSONValue, language: String = "plaintext") {
        if case .string(let raw) = value {
            if let json = try? JSONValue.parse(raw), case .object = json {
                text = json.pretty; self.language = "json"
            } else if let json = try? JSONValue.parse(raw), case .array = json {
                text = json.pretty; self.language = "json"
            } else { text = raw; self.language = language }
        } else { text = value.pretty; self.language = "json" }
    }
}

/// HighlightSwift runs highlight.js locally. Preserve the original whitespace,
/// including indentation that its HTML conversion normally trims away.
enum CodeHighlighting {
    private static let highlighter = Highlight()
    static func render(_ code: String, language: String?, dark: Bool) async -> AttributedString {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, code.utf8.count <= 32_000,
              let range = code.range(of: trimmed), language != "plaintext", language != "text" else {
            return AttributedString(code)
        }
        do {
            let mode: HighlightMode = language.map { .languageAliasIgnoreIllegal($0.lowercased()) } ?? .automatic
            let result = try await highlighter.request(trimmed, mode: mode, colors: dark ? .dark(.github) : .light(.github))
            // Never let HTML normalization alter a command or its copied content.
            guard String(result.attributedText.characters) == trimmed else { return AttributedString(code) }
            return AttributedString(String(code[..<range.lowerBound])) + result.attributedText + AttributedString(String(code[range.upperBound...]))
        } catch { return AttributedString(code) }
    }
}

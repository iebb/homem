import Foundation

/// A read-only projection of Memoh v1.0.3's `spec` format. The caller owns the
/// original fence and must only opt in for a completed assistant reply.
struct MemohComparison: Equatable {
    let title: String?
    let summary: [String]?
    let table: ChatTable
    let footnote: String?
    let precedingText: [String]
    let followingText: [String]

    static func parse(_ source: String) -> [MemohComparison]? {
        guard source.utf8.count <= 65_536 else { return nil }
        var reader = PatchReader(bytes: Array(source.utf8))
        return try? read(&reader)
    }

    private static func read(_ reader: inout PatchReader) throws -> [MemohComparison] {
        // Only accept the guide's append-only subset, not a general JSON Patch
        // interpreter. Never salvage a prefix when a later patch is ambiguous.
        var root: String?
        var elements: [String: SpecElement] = [:]
        while let patch = try reader.next() {
            guard elements.count < 127, patch.only("op", "path", "value"), patch["op"]?.string == "add",
                  let path = patch["path"]?.string, let value = patch["value"] else { throw Invalid.spec }
            if root == nil {
                guard path == "/root", let key = value.string, isID(key) else { throw Invalid.spec }
                root = key
            } else {
                guard path.hasPrefix("/elements/") else { throw Invalid.spec }
                let key = String(path.dropFirst("/elements/".count))
                guard isID(key), elements[key] == nil else { throw Invalid.spec }
                elements[key] = try SpecElement(value)
            }
        }
        guard let root else { throw Invalid.spec }

        // Consume the tree once, in visual rather than patch order. A cycle,
        // repeated reference or missing child invalidates the entire comparison.
        var tables: [(props: SpecObject, notes: [String])] = []
        func visit(_ id: String, depth: Int, notes: inout [String], insideCard: Bool = false) throws {
            guard depth <= 16, let element = elements.removeValue(forKey: id) else { throw Invalid.spec }
            switch element {
            case .group(let children):
                for child in children { try visit(child, depth: depth + 1, notes: &notes, insideCard: insideCard) }
            case .card(let heading, let children):
                // The whole recommendation is one note. A nested card or table
                // would split its scope, so leave such a spec entirely literal.
                guard !insideCard else { throw Invalid.spec }
                var card = [heading]
                for child in children { try visit(child, depth: depth + 1, notes: &card, insideCard: true) }
                notes.append(card.joined(separator: "\n"))
            case .text(let text): notes.append(text)
            case .table(let props):
                guard !insideCard, tables.count < 8 else { throw Invalid.spec }
                tables.append((props, notes))
                notes = []
            case .separator: break
            }
        }
        var notes: [String] = []
        try visit(root, depth: 1, notes: &notes)
        guard !tables.isEmpty else { throw Invalid.spec }
        var cellsLeft = ChatBlock.specCellLimit
        // A detached literal leaf cannot affect the displayed tree. Don't guess
        // at a second root, or ignore unresolved or malformed table data.
        for element in elements.values {
            switch element {
            case .group, .card: throw Invalid.spec
            case .table(let props): _ = try comparison(props, before: [], after: [], cellsLeft: &cellsLeft)
            default: break
            }
        }
        return try tables.enumerated().map { index, item in
            try comparison(item.props, before: item.notes, after: index == tables.count - 1 ? notes : [], cellsLeft: &cellsLeft)
        }
    }

    private static func comparison(_ props: SpecObject, before: [String], after: [String], cellsLeft: inout Int) throws -> MemohComparison {
        guard props.only("title", "columns", "rows", "summary", "footnote"),
              case .array(let columns)? = props["columns"], (1...32).contains(columns.count),
              case .array(let records)? = props["rows"], (1...256).contains(records.count) else { throw Invalid.spec }
        cellsLeft -= columns.count * (1 + records.count + (props["summary"] == nil ? 0 : 1))
        guard cellsLeft >= 0 else { throw Invalid.spec }

        var keys: [String] = []
        var header: [String] = []
        var alignments: [ChatTable.Alignment] = []
        for item in columns {
            guard case .object(let column) = item, column.only("key", "label", "align"),
                  let key = column["key"]?.string, isLiteralKey(key), !keys.contains(key),
                  let label = column["label"]?.string, !label.trimmingCharacters(in: .whitespaces).isEmpty else { throw Invalid.spec }
            keys.append(key)
            header.append(label)
            switch try column.optionalString("align") {
            case nil, "left": alignments.append(.leading)
            case "center": alignments.append(.center)
            case "right": alignments.append(.trailing)
            default: throw Invalid.spec
            }
        }

        // Swift's String equality folds canonically equivalent spellings. JSON
        // record lookup must agree byte-for-byte with the declared column keys.
        let exactKeys = Set(keys.map { Array($0.utf8) })
        func row(_ value: SpecValue, summary: Bool) throws -> [String] {
            guard case .object(let fields) = value, !fields.isEmpty,
                  fields.keys.allSatisfy({ exactKeys.contains(Array($0.utf8)) }) else { throw Invalid.spec }
            return try keys.map { key in
                switch fields[key] {
                case .string(let text)?, .number(let text)?: return text
                case .bool(let flag)?: return flag ? "true" : "false"
                case .null?, nil: return summary ? "" : "—" // Memoh's empty-cell conventions
                default: throw Invalid.spec
                }
            }
        }
        let rows = try records.map { try row($0, summary: false) }
        let summary = try props["summary"].map { try row($0, summary: true) }
        var lines = [header] + rows
        if let summary { lines.append(summary) }
        let tsv = lines.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        let table = ChatTable(header: header, alignments: alignments, rows: rows, source: tsv)
        return try MemohComparison(title: props.optionalString("title"), summary: summary, table: table,
                                   footnote: props.optionalString("footnote"), precedingText: before, followingText: after)
    }
}

private enum Invalid: Error { case spec }

private func isLiteralKey(_ key: String) -> Bool {
    (1...128).contains(key.utf8.count) && key.utf8.first != UInt8(ascii: "$")
        && !["__proto__", "prototype", "constructor"].contains(key)
        && !key.trimmingCharacters(in: .whitespaces).isEmpty
}

private func isID(_ key: String) -> Bool {
    isLiteralKey(key)
        && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
}

/// Only unconditional containers have traversable children. Preserve literal
/// recommendations and caveats without implementing a widget runtime.
private enum SpecElement {
    case group([String]), card(String, [String]), text(String), table(SpecObject), separator

    private static func marked(_ text: String, tone: String?) -> String {
        switch tone {
        case "warning", "warn", "destructive", "error": return "⚠︎ " + text
        case "ok", "success": return "✓ " + text
        default: return text
        }
    }

    init(_ value: SpecValue) throws {
        guard case .object(let item) = value, item.only("type", "props", "children", "slots"),
              let type = item["type"]?.string, case .object(let props)? = item["props"],
              case .array(var children)? = item["children"] else { throw Invalid.spec }
        if let slots = item["slots"] {
            guard type == "Card", case .object(let names) = slots, names.only("footer"),
                  case .array(let footer)? = names["footer"] else { throw Invalid.spec }
            children += footer
        }
        if ["Stack", "Grid", "Card"].contains(type) {
            let ids = try children.map { child in
                guard let id = child.string, isID(id) else { throw Invalid.spec }
                return id
            }
            switch type {
            case "Stack":
                try props.validate(flags: ["wrap"], choices: ["gap": ["sm", "md", "lg"], "direction": ["vertical", "horizontal"],
                    "align": ["start", "center", "end", "stretch"], "justify": ["start", "center", "end", "between"]])
            case "Grid": try props.validate(choices: ["columns": ["1", "2", "3", "4"]])
            default: // Card
                try props.validate(strings: ["title", "description", "badge"], flags: ["bordered"],
                                   choices: ["badgeTone": ["neutral", "success", "warning", "info", "destructive"]])
                guard var heading = props["title"]?.string, !heading.trimmingCharacters(in: .whitespaces).isEmpty else { throw Invalid.spec }
                if let badge = props["badge"]?.string {
                    heading += " · " + Self.marked(badge, tone: props["badgeTone"]?.string)
                }
                if let description = props["description"]?.string { heading += "\n" + description }
                self = .card(heading, ids)
                return
            }
            self = .group(ids)
            return
        }
        guard children.isEmpty else { throw Invalid.spec }
        switch type {
        case "Table": self = .table(props)
        case "Text":
            guard let text = props["text"]?.readout else { throw Invalid.spec }
            try props.validate(readouts: ["text"], flags: ["muted"], choices: ["variant": ["heading", "subheading", "body", "caption", "mono"]])
            self = .text(text)
        case "Badge":
            guard let label = props["label"]?.string else { throw Invalid.spec }
            try props.validate(strings: ["label"], choices: ["variant": ["default", "secondary", "success", "warning", "info", "outline", "destructive"]])
            self = .text(Self.marked(label, tone: props["variant"]?.string))
        case "Metric":
            guard let label = props["label"]?.string, let value = props["value"]?.readout else { throw Invalid.spec }
            try props.validate(strings: ["label", "sub"], readouts: ["value"], choices: ["status": ["ok", "warn", "error"]])
            var line = label + ": " + Self.marked(value, tone: props["status"]?.string)
            if let sub = props["sub"]?.string { line += " · " + sub }
            self = .text(line)
        case "Callout":
            try props.validate(strings: ["title", "description"], flags: ["bare"], choices: ["tone": ["neutral", "warning", "destructive"]])
            let line = [props["title"]?.string, props["description"]?.string].compactMap { $0 }.joined(separator: ": ")
            guard !line.isEmpty else { throw Invalid.spec }
            self = .text(Self.marked(line, tone: props["tone"]?.string))
        case "Separator":
            try props.validate(choices: ["orientation": ["horizontal", "vertical"]])
            self = .separator
        case "Accordion":
            guard props.only("items"), case .array(let items)? = props["items"], !items.isEmpty else { throw Invalid.spec }
            let sections = try items.map { entry -> String in
                guard case .object(let section) = entry, section["value"] != nil, let title = section["title"]?.string else { throw Invalid.spec }
                try section.validate(strings: ["value", "title", "content"])
                if let content = section["content"]?.string { return title + ": " + content }
                return title
            }
            self = .text(sections.joined(separator: "\n"))
        default: throw Invalid.spec
        }
    }
}

private typealias SpecObject = [String: SpecValue]

private enum SpecValue {
    case object(SpecObject), array([SpecValue]), string(String), number(String), bool(Bool), null

    var string: String? { if case .string(let text) = self { return text }; return nil }
    var readout: String? { if case .number(let number) = self { return number }; return string }
}

private extension Dictionary where Key == String, Value == SpecValue {
    func only(_ names: String...) -> Bool { keys.allSatisfy { names.contains($0) } }

    func optionalString(_ key: String) throws -> String? {
        guard let value = self[key] else { return nil }
        guard let text = value.string else { throw Invalid.spec }
        return text
    }

    func validate(strings: [String] = [], readouts: [String] = [], flags: [String] = [], choices: [String: [String]] = [:]) throws {
        for (key, value) in self {
            if flags.contains(key), case .bool = value { continue }
            if readouts.contains(key), value.readout != nil { continue }
            guard let text = value.string, strings.contains(key) || choices[key]?.contains(text) == true else { throw Invalid.spec }
        }
    }
}

/// JSONDecoder alone would collapse duplicate keys and lose number spelling.
/// Read one strict JSON value per line, delegating string escapes to Foundation.
private struct PatchReader {
    let bytes: [UInt8]
    var index = 0
    var remainingValues = 4_096
    private var byte: UInt8 { index < bytes.count ? bytes[index] : 0 }

    mutating func next() throws -> SpecObject? {
        spaces()
        while take("\n") { spaces() }
        if index == bytes.count { return nil }
        guard case .object(let patch) = try value(depth: 0) else { throw Invalid.spec }
        spaces()
        guard index == bytes.count || byte == UInt8(ascii: "\n") else { throw Invalid.spec }
        return patch
    }

    private mutating func value(depth: Int) throws -> SpecValue {
        guard depth < 12, remainingValues > 0 else { throw Invalid.spec }
        remainingValues -= 1
        spaces()
        if take("{") {
            var fields: SpecObject = [:]
            spaces()
            if take("}") { return .object(fields) }
            repeat {
                spaces()
                let key = try string()
                spaces()
                guard isLiteralKey(key), fields[key] == nil, take(":") else { throw Invalid.spec }
                fields[key] = try value(depth: depth + 1)
                spaces()
            } while take(",")
            guard take("}") else { throw Invalid.spec }
            return .object(fields)
        }
        if take("[") {
            var items: [SpecValue] = []
            spaces()
            if take("]") { return .array(items) }
            repeat {
                items.append(try value(depth: depth + 1))
                spaces()
            } while take(",")
            guard take("]") else { throw Invalid.spec }
            return .array(items)
        }
        if byte == UInt8(ascii: "\"") { return .string(try string()) }
        if bytes[index...].starts(with: "true".utf8) { index += 4; return .bool(true) }
        if bytes[index...].starts(with: "false".utf8) { index += 5; return .bool(false) }
        if bytes[index...].starts(with: "null".utf8) { index += 4; return .null }
        let start = index
        _ = take("-")
        if !take("0") { try digits() }
        if take(".") { try digits() }
        if take("E") || take("e") {
            _ = take("+") || take("-")
            try digits()
        }
        guard index - start <= 256 else { throw Invalid.spec }
        return .number(String(decoding: bytes[start..<index], as: UTF8.self))
    }

    private mutating func digits() throws {
        guard (48...57).contains(byte) else { throw Invalid.spec }
        while (48...57).contains(byte) { index += 1 }
    }

    private mutating func string() throws -> String {
        let start = index
        guard take("\"") else { throw Invalid.spec }
        var escaped = false
        while !take("\"") {
            if take("\\") { escaped = true }
            guard byte >= 32 else { throw Invalid.spec }
            index += 1
        }
        let text: String
        if escaped {
            text = try JSONDecoder().decode(String.self, from: Data(bytes[start..<index]))
        } else {
            text = String(decoding: bytes[(start + 1)..<(index - 1)], as: UTF8.self)
        }
        // A tab or line break would change the TSV's shape. Fall back rather
        // than trim, quote or replace any of the user's visible characters.
        guard text.utf8.count <= 4_096, !text.unicodeScalars.contains(where: { $0.value < 32 || CharacterSet.newlines.contains($0) }) else { throw Invalid.spec }
        return text
    }

    private mutating func spaces() {
        while byte == 32 || byte == 9 || byte == 13 { index += 1 }
    }

    private mutating func take(_ expected: Unicode.Scalar) -> Bool {
        guard byte == UInt8(ascii: expected) else { return false }
        index += 1
        return true
    }
}

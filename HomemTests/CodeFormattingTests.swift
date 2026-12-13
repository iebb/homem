import XCTest
@testable import Homem

final class CodeFormattingTests: XCTestCase {
    @MainActor
    func testChatInlineComparisonsSafeLinksAndLiteralFallback() {
        let text = ChatInline.render("If x < 5, see [docs](https://example.org) or `a < b`.")
        XCTAssertEqual(String(text.characters), "If x < 5, see docs or a < b.")
        XCTAssertEqual(text.runs.compactMap(\.link).first?.host, "example.org")
        for source in ["<b>HTML</b> **bold**", "[Open](file:///private/example)", "![image](https://example.org/img)"] {
            let result = ChatInline.render(source)
            XCTAssertEqual(String(result.characters), source)
            XCTAssertNil(result.runs.compactMap(\.link).first)
        }
    }

    func testFencesPreserveIndentationAndExcludeLanguage() {
        let parts = MarkdownSegment.parse("Before `inline`\n```swift\n    let name = \"猫\"\n    print(name)\n```\nAfter")
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts[1], MarkdownSegment(text: "    let name = \"猫\"\n    print(name)", language: "swift", isCode: true))
        XCTAssertEqual(parts[2].text, "After")
        XCTAssertFalse(MarkdownSegment.parse("Use ``` inside a sentence")[0].isCode)
    }
    func testStreamingAndNestedFences() {
        let streaming = MarkdownSegment.parse("~~~python\n  print('hello')\n")
        XCTAssertEqual(streaming, [MarkdownSegment(text: "  print('hello')\n", language: "python", isCode: true)])
        let nested = MarkdownSegment.parse("````markdown\n```swift\nlet a = 1\n```\n````")
        XCTAssertEqual(nested.first?.text, "```swift\nlet a = 1\n```")
        XCTAssertEqual(nested.count, 1)
    }

    func testChatBlocksKeepInlineMarkdownAndSoftBreaks() {
        let reply = """
        ## **Plan**
        First line
        [Next](https://example.org)

        - Open `src`
        * Check
        + Finish
        03. Keep this number
        4) Done
        > One
        > Two
        ---
        #tag, 1.23 and **bold** are inline.
        """
        XCTAssertEqual(ChatBlock.parse(reply), [
            .heading(level: 2, text: "**Plan**"), .paragraph("First line\n[Next](https://example.org)"),
            .bullet("Open `src`"), .bullet("Check"), .bullet("Finish"),
            .ordered(marker: "03.", text: "Keep this number"), .ordered(marker: "4)", text: "Done"),
            .quote("One\nTwo"), .divider, .paragraph("#tag, 1.23 and **bold** are inline.")
        ])
    }

    func testComparisonKeepsOriginalTableSourceAndStopsAtProse() {
        let source = [
            "| Workspace | Region | Memory | Free space | Cost | Notes |",
            "| :--- | :---: | ---: | ---: | ---: | --- |",
            "| **Studio** | 東京 | 16 GB | 1,024 GB | **$18** | Use `src` for A\\|B |",
            "| Local | 台北 | 0 | | $0 |  |"
        ].joined(separator: "\r\n")
        let table = ChatTable(
            header: ["Workspace", "Region", "Memory", "Free space", "Cost", "Notes"],
            alignments: [.leading, .center, .trailing, .trailing, .trailing, .leading],
            rows: [["**Studio**", "東京", "16 GB", "1,024 GB", "**$18**", "Use `src` for A|B"],
                   ["Local", "台北", "0", "", "$0", ""]], source: source
        )
        XCTAssertEqual(ChatBlock.parse("Compare\r\n" + source + "\r\nSee `a|b` below.\r\n> Note"), [
            .paragraph("Compare"), .table(table), .paragraph("See `a|b` below."), .quote("Note")
        ])
    }

    func testOptionalOuterPipesRaggedRowsAndInlineCode() {
        let source = """
        A | B | C
        --- | ---: | :---:
        `a|b` | `` c`|d `` | e\\|
        | short |
        x || z | extra
        """
        XCTAssertEqual(ChatBlock.parse(source + "\n- Next | instruction"), [
            .table(ChatTable(header: ["A", "B", "C", ""], alignments: [.leading, .trailing, .center, .leading],
                             rows: [["`a|b`", "`` c`|d ``", "e|", ""], ["short", "", "", ""],
                                    ["x", "", "z", "extra"]], source: source)),
            .bullet("Next | instruction")
        ])
    }

    func testStreamingTableRequiresCompleteSeparator() {
        let header = "| Name | Value |"
        let partial = header + "\n| --- | :-"
        let ready = partial + "--: |"
        XCTAssertEqual(ChatBlock.parse(header), [.paragraph(header)])
        XCTAssertEqual(ChatBlock.parse(partial), [.paragraph(partial)])
        for (suffix, rows) in [("", [[String]]()), ("\n| A", [["A", ""]]), ("\n| A | 0 |", [["A", "0"]])] {
            let input = ready + suffix
            XCTAssertEqual(ChatBlock.parse(input), [
                .table(ChatTable(header: ["Name", "Value"], alignments: [.leading, .center], rows: rows, source: input))
            ])
        }
    }

    func testOrdinaryPipesAndMalformedTablesStayReadable() {
        for text in ["Old server reply\nMore text", "ls | grep foo\necho a | cat", "<b>literal</b>",
                     "A | B\n--- | --- | ---\nx | y", "A | B\n--- | --x\nx | y", "A | B\n--- | :--:",
                     "a \\| b\n--- | ---", "`a | b`\n--- | ---", "A | `unfinished\n--- | ---"] {
            XCTAssertEqual(ChatBlock.parse(text), [.paragraph(text)])
        }
    }

    func testTableLimitsFallBackWithoutDroppingSourceOrExpandingSparseRows() {
        let prefix = "A | B\n--- | ---\n"
        let wide = Array(repeating: "x", count: 32).joined(separator: "|")
        for text in [prefix + wide + "|overflow", prefix + String(repeating: "| row |\n", count: 40) + wide,
                     prefix + String(repeating: "| row |\n", count: 257) + "last | value",
                     prefix + String(repeating: "猫", count: 90_000) + " | last"] {
            assertLiteralFallback(text)
        }
    }

    private func assertLiteralFallback(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(ChatBlock.parse(source) == [.code(text: source, language: "plaintext", complete: false)],
                      "Expected one unmodified, non-Markdown source block", file: file, line: line)
    }

    func testCellBudgetCountsPaddedRectanglesAcrossSegmentsAndSpecFences() {
        // Each short source expands to 32 columns x 32 rows, including the header.
        let sparse = "a|b\n---|---\n" + String(repeating: "|", count: 33) + "\n"
            + String(repeating: "||\n", count: 30) + "\n"
        let code = "```text\nplain\n```\n"
        let spec = "```spec\n{}\n```\n"
        let small = "a|b\n---|---"
        XCTAssertEqual(ChatBlock.parse(sparse + code + sparse).count, 3)
        XCTAssertEqual(ChatBlock.parse(sparse + spec).count, 2)
        XCTAssertEqual(ChatBlock.parse(sparse + sparse + "```spec\n{}").count, 3)
        assertLiteralFallback(String(repeating: sparse, count: 512))
        assertLiteralFallback(sparse + code + sparse + small)
        assertLiteralFallback(sparse + spec + small)
        assertLiteralFallback(spec + spec + spec)
    }

    func testBlockBudgetCountsEveryParagraphAndFenceInTheReply() {
        let pair = "Text\n~~~swift\nlet x = 1\n~~~\n"
        let full = String(repeating: pair, count: 256)
        XCTAssertEqual(ChatBlock.parse(full).count, 512)
        assertLiteralFallback(full + "More prose")
        assertLiteralFallback(full + "```\nmore code\n```")
    }

    func testStreamingOpenerWithoutContentKeepsRawSourceUntilBodyArrives() {
        for opener in ["```spec", "```spec\n", "  ~~~~swift  \n", "```\n\n"] {
            assertLiteralFallback(opener)
            XCTAssertEqual(ChatBlock.parse("Before\n" + opener), [
                .paragraph("Before"), .code(text: opener, language: "plaintext", complete: false)
            ])
        }
        XCTAssertEqual(ChatBlock.parse("```spec\n{"), [.code(text: "{", language: "spec", complete: false)])
    }

    func testOnlyMatchingClosedFencesCompleteAndSpecNeedsExactLabel() {
        let example = "| A | B |\n| --- | --- |\n| 1 | 2 |"
        let open = "````spec\n  {}\n```"
        XCTAssertEqual(ChatBlock.parse(open), [.code(text: "  {}\n```", language: "spec", complete: false)])
        XCTAssertEqual(ChatBlock.parse(open + "\n````"), [.code(text: "  {}\n```", language: "spec", complete: true)])
        XCTAssertEqual(ChatBlock.parse("Before\n~~~text file\n" + example + "\n~~~\nAfter"), [
            .paragraph("Before"), .code(text: example, language: "text", complete: true), .paragraph("After")
        ])
        for label in ["spec", "spec-trailing", "spec extra", "Spec"] {
            let fenced = "```\(label)\n  {}\n```"
            XCTAssertEqual(ChatBlock.parse(fenced), [.code(text: "  {}", language: label, complete: true)])
            XCTAssertEqual(MarkdownSegment.parse(fenced).first?.language, label.split(separator: " ").first.map(String.init))
        }
        XCTAssertEqual(ChatBlock.parse("```spec\n{}\n"), [.code(text: "{}\n", language: "spec", complete: false)])
    }

    func testToolPayloadFormatsStructuredDataAndPreservesText() {
        let json = ToolCodeContent(.string("{\"ok\":true,\"count\":2}"))
        XCTAssertEqual(json.language, "json")
        XCTAssertTrue(json.text.contains("\n"))
        XCTAssertEqual(try JSONValue.parse(json.text), ["ok": true, "count": 2])
        let output = ToolCodeContent("  first line\n    second line\n")
        XCTAssertEqual(output.text, "  first line\n    second line\n")
        XCTAssertEqual(output.language, "plaintext")
    }
    func testHighlightPreservesUnicodeAndWhitespaceInBothThemes() async {
        let source = "\n    let name = \"猫 🌱\"\n    print(name)\n\n"
        for dark in [false, true] {
            let highlighted = await CodeHighlighting.render(source, language: "swift", dark: dark)
            XCTAssertEqual(String(highlighted.characters), source)
            XCTAssertGreaterThan(highlighted.runs.count, 1, "Expected syntax colors")
        }
        let unsupported = await CodeHighlighting.render(source, language: "not-a-language", dark: false)
        XCTAssertEqual(String(unsupported.characters), source)
        let empty = await CodeHighlighting.render(" \n", language: "swift", dark: false)
        XCTAssertEqual(String(empty.characters), " \n")
    }
}

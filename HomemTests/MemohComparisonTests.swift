import XCTest
@testable import Homem

final class MemohComparisonTests: XCTestCase {
    // Completed spec body from the shared comparison-sample.md fixture.
    private let plan = #"""
    {"op":"add","path":"/root","value":"plan"}
    {"op":"add","path":"/elements/plan","value":{"type":"Stack","props":{"gap":"md"},"children":["lead","hours"]}}
    {"op":"add","path":"/elements/lead","value":{"type":"Text","props":{"text":"Keep the last hour free for review."},"children":[]}}
    {"op":"add","path":"/elements/hours","value":{"type":"Table","props":{"title":"Hours by activity","columns":[{"key":"task","label":"Activity"},{"key":"mon","label":"Mon","align":"right"},{"key":"tue","label":"Tue","align":"right"}],"rows":[{"tue":2,"task":"Design","mon":3},{"task":"Build","mon":4,"tue":5},{"task":"Travel","mon":0,"tue":0}],"summary":{"task":"Total","mon":7,"tue":7},"footnote":"Hours exclude review time."},"children":[]}}
    """#

    func testAcceptancePlanUsesDeclaredOrderAndCopiesTotalExactlyOnce() throws {
        let comparisons = try XCTUnwrap(MemohComparison.parse(plan))
        XCTAssertEqual(comparisons.count, 1)
        let item = try XCTUnwrap(comparisons.first)
        XCTAssertEqual(item.precedingText, ["Keep the last hour free for review."])
        XCTAssertEqual(item.followingText, [])
        XCTAssertEqual(item.title, "Hours by activity")
        XCTAssertEqual(item.footnote, "Hours exclude review time.")
        XCTAssertEqual(item.table.header, ["Activity", "Mon", "Tue"])
        XCTAssertEqual(item.table.alignments, [.leading, .trailing, .trailing])
        XCTAssertEqual(item.table.rows, [["Design", "3", "2"], ["Build", "4", "5"], ["Travel", "0", "0"]])
        XCTAssertEqual(item.summary, ["Total", "7", "7"])
        XCTAssertEqual(item.table.source, "Activity\tMon\tTue\nDesign\t3\t2\nBuild\t4\t5\nTravel\t0\t0\nTotal\t7\t7")
        XCTAssertEqual(MemohComparison.parse(plan.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"), comparisons)
    }

    // Static adaptation of felinics/Memoh v1.0.3 generative_ui.md example 2.
    // No footer actions; a grid of recommendations precedes the reference matrix.
    func testMixedScannerComparison() throws {
        let source = #"""
        {"op":"add","path":"/root","value":"page"}
        {"op":"add","path":"/elements/page","value":{"type":"Stack","props":{"gap":"lg"},"children":["criteria","picks","matrix","caveats","end"]}}
        {"op":"add","path":"/elements/criteria","value":{"type":"Stack","props":{"direction":"horizontal","gap":"sm","wrap":true},"children":["c1"]}}
        {"op":"add","path":"/elements/c1","value":{"type":"Badge","props":{"label":"Duplex ADF","variant":"info"},"children":[]}}
        {"op":"add","path":"/elements/picks","value":{"type":"Grid","props":{"columns":"2"},"children":["pick-a","pick-b"]}}
        {"op":"add","path":"/elements/pick-a","value":{"type":"Card","props":{"title":"ScanPro D40","badge":"Best Overall","badgeTone":"success"},"children":["m-a","txt-a"]}}
        {"op":"add","path":"/elements/m-a","value":{"type":"Metric","props":{"label":"Price · Duplex Speed","value":"$380 · 40 ppm"},"children":[]}}
        {"op":"add","path":"/elements/txt-a","value":{"type":"Text","props":{"text":"Handles mixed receipts."},"children":[]}}
        {"op":"add","path":"/elements/pick-b","value":{"type":"Card","props":{"title":"FoldScan M25"},"children":["cal-b"]}}
        {"op":"add","path":"/elements/cal-b","value":{"type":"Callout","props":{"tone":"warning","title":"Trade-off","description":"No jam detection."},"children":[]}}
        {"op":"add","path":"/elements/matrix","value":{"type":"Table","props":{"title":"Scanners","columns":[{"key":"model","label":"Model"},{"key":"price","label":"Price","align":"right"}],"rows":[{"model":"ScanPro D40","price":"$380"},{"model":"FoldScan M25","price":"$290"}],"footnote":"Street prices before tax."},"children":[]}}
        {"op":"add","path":"/elements/caveats","value":{"type":"Accordion","props":{"items":[{"value":"sane","title":"Linux driver verification","content":"Prefer eSCL."}]},"children":[]}}
        {"op":"add","path":"/elements/end","value":{"type":"Text","props":{"text":"Check shipping."},"children":[]}}
        """#
        let item = try XCTUnwrap(MemohComparison.parse(source)?.first)
        XCTAssertEqual(item.precedingText, [
            "Duplex ADF",
            "ScanPro D40 · ✓ Best Overall\nPrice · Duplex Speed: $380 · 40 ppm\nHandles mixed receipts.",
            "FoldScan M25\n⚠︎ Trade-off: No jam detection."
        ])
        XCTAssertEqual(item.table.source, "Model\tPrice\nScanPro D40\t$380\nFoldScan M25\t$290")
        XCTAssertNil(item.summary)
        XCTAssertEqual(item.followingText, ["Linux driver verification: Prefer eSCL.", "Check shipping."])
    }

    func testNestedAdviceAndFooterStayWithTheirProductOrFallBack() throws {
        let source = #"""
        {"op":"add","path":"/root","value":"root"}
        {"op":"add","path":"/elements/root","value":{"type":"Stack","props":{},"children":["matrix","card","global"]}}
        {"op":"add","path":"/elements/card","value":{"type":"Card","props":{"title":"Studio","description":"16 GB"},"slots":{"footer":["warning"]},"children":["details"]}}
        {"op":"add","path":"/elements/details","value":{"type":"Stack","props":{},"children":["metric","advice"]}}
        {"op":"add","path":"/elements/advice","value":{"type":"Text","props":{"text":"Use for builds."},"children":[]}}
        {"op":"add","path":"/elements/metric","value":{"type":"Metric","props":{"label":"Monthly cost","value":18.00,"sub":"USD"},"children":[]}}
        {"op":"add","path":"/elements/warning","value":{"type":"Callout","props":{"tone":"warning","description":"Backups not included."},"children":[]}}
        {"op":"add","path":"/elements/global","value":{"type":"Text","props":{"text":"Compare both options."},"children":[]}}
        {"op":"add","path":"/elements/matrix","value":{"type":"Table","props":{"columns":[{"key":"v","label":"Workspace"}],"rows":[{"v":"Studio"},{"v":"Local"}]},"children":[]}}
        """#
        let item = try XCTUnwrap(MemohComparison.parse(source)?.first)
        XCTAssertEqual(item.followingText, [
            "Studio\n16 GB\nMonthly cost: 18.00 · USD\nUse for builds.\n⚠︎ Backups not included.",
            "Compare both options."
        ])
        XCTAssertNil(MemohComparison.parse(source.replacingOccurrences(of: #""title":"Studio","#, with: "")))
        let split = source.replacingOccurrences(of: #"["matrix","card","global"]"#, with: #"["card","global"]"#)
            .replacingOccurrences(of: #"["metric","advice"]"#, with: #"["metric","matrix","advice"]"#)
        XCTAssertNil(MemohComparison.parse(split))
    }

    func testVisualOrderAndUnreachableLeaf() throws {
        let source = #"""
        {"op":"add","path":"/root","value":"root"}
        {"op":"add","path":"/elements/root","value":{"type":"Stack","props":{},"children":["b","a"]}}
        {"op":"add","path":"/elements/a","value":{"type":"Table","props":{"columns":[{"key":"v","label":"A"}],"rows":[{"v":1}]},"children":[]}}
        {"op":"add","path":"/elements/orphan","value":{"type":"Table","props":{"columns":[{"key":"v","label":"Hidden"}],"rows":[{"v":0}]},"children":[]}}
        {"op":"add","path":"/elements/b","value":{"type":"Table","props":{"columns":[{"key":"v","label":"B"}],"rows":[{"v":2}]},"children":[]}}
        """#
        let tables = try XCTUnwrap(MemohComparison.parse(source))
        XCTAssertEqual(tables.map(\.table.source), ["B\n2", "A\n1"])
        XCTAssertNil(MemohComparison.parse(source.replacingOccurrences(of: #""v":1"#, with: #""v":{"$state":"/q"}"#)))
        XCTAssertNil(MemohComparison.parse(source.replacingOccurrences(of: #"["b","a"]"#, with: "[]")))
    }

    func testLiteralSpellingUnicodeAndSparseFooter() throws {
        let source = #"""
        {"op":"add","path":"/root","value":"t"}
        {"op":"add","path":"/elements/t","value":{"type":"Table","props":{"columns":[{"key":"地域","label":"地域","align":"left"},{"key":"x","label":"#","align":"center"}],"rows":[{"地域":" 東京 | 台北 \ud83d\udc31 ","x":90071992547409931234567890},{"地域":"$1,024.00","x":-0.01000E+12},{"地域":"","x":0.1234567890123456789012345678901234567890},{"地域":"e\u0301\"\\","x":true},{"地域":null,"x":false}],"summary":{"x":-0}},"children":[]}}
        """#
        let item = try XCTUnwrap(MemohComparison.parse(source)?.first)
        XCTAssertEqual(item.table.alignments, [.leading, .center])
        XCTAssertEqual(item.summary, ["", "-0"])
        let tsv = "地域\t#\n 東京 | 台北 🐱 \t90071992547409931234567890\n$1,024.00\t-0.01000E+12\n\t0.1234567890123456789012345678901234567890\ne\u{301}\"\\\ttrue\n—\tfalse\n\t-0"
        XCTAssertEqual(Array(item.table.source.utf8), Array(tsv.utf8))
    }

    func testRefusesPartialOverwrittenOrNonPatchInput() {
        let lines = plan.split(separator: "\n")
        let incomplete = lines.dropLast().joined(separator: "\n")
        let duplicate = plan + "\n" + String(lines.last ?? "")
        let sources: [String] = ["", "{}", "[" + plan + "]", "```spec\n" + plan + "\n```", String(plan.dropLast()),
                       incomplete, duplicate, plan + "\njunk", plan + "\n" + plan,
                       plan + "\n" + #"{"op":"remove","path":"/root"}"#,
                       plan + "\n" + #"{"op":"replace","path":"/elements/hours/props/summary/mon","value":8}"#,
                       plan + "\n" + #"{"op":"add","path":"/state/rate","value":1}"#]
        for source in sources { XCTAssertNil(MemohComparison.parse(source)) }
    }

    func testRejectsAmbiguousOrInteractiveTrees() {
        reject(#"["lead","hours"]"#, [#"["lead","missing","hours"]"#, #"["hours","hours"]"#, #"["plan","hours"]"#])
        reject(#""type":"Stack""#, [#""type":"Tabs""#, #""type":"Stack","visible":false"#, #""type":"Stack","visible":{"$state":"/v"}"#])
        reject(#""type":"Text""#, [#""type":"Slider""#, #""type":"Svg""#, #""type":"Button","on":{"press":{"action":"openUrl","params":{"url":"https://example.org"}}}"#])
        reject(#""type":"Table""#, [#""type":"Table","on":{}"#, #""type":"Table","watch":{}"#, #""type":"Table","slots":{"hidden":["lead"]}"#])
        reject("/elements/lead", ["/elements/__proto__", "/elements/lead/props", "/elements/a~1b"])
    }

    func testRejectsBadRecordsAndExpressionsWithoutPartialTotals() {
        reject(#""mon":3"#, [#""mon":{"$math":"add","a":1,"b":2}"#, #""mon":[]"#, #""mon":3,"extra":4"#, #""mon":1,"\u006don":3"#, #""mon":3,"#])
        reject(#""mon":7"#, [#""mon":{"$state":"/total"}"#, #""mon":7,"extra":0"#])
        reject(#""key":"mon""#, [#""key":"task""#, #""key":"""#, #""key":7"#, #""key":"$state""#])
        reject(#""align":"right""#, [#""align":"top""#, #""align":null"#])
        reject(#""Design""#, ["01", "1.", "1e+", "NaN", "+1", "--1", #""a\tb""#, #""a\nb""#, #""\uD800""#, #""\x41""#])
    }

    func testRejectsExcessiveInputAndWork() {
        XCTAssertNil(MemohComparison.parse(plan + String(repeating: " ", count: 65_536)))
        reject(#""Design""#, ["\"" + String(repeating: "猫", count: 1_400) + "\"", String(repeating: "[", count: 200) + String(repeating: "]", count: 200)])
        let row = #"{"tue":2,"task":"Design","mon":3}"#
        reject(row, [Array(repeating: row, count: 257).joined(separator: ",")])
        let extras = (0..<130).map { #"{"op":"add","path":"/elements/x\#($0)","value":{"type":"Text","props":{"text":"x"},"children":[]}}"# }
        XCTAssertNil(MemohComparison.parse(([plan] + extras).joined(separator: "\n")))
    }

    func testRejectsDeepElementTreesAndExcessiveExpandedCells() {
        let tree = plan.replacingOccurrences(of: #"["lead","hours"]"#, with: #"["g0","hours"]"#)
        let groups = (0..<16).map { index in
            let child = index == 15 ? "lead" : "g\(index + 1)"
            return #"{"op":"add","path":"/elements/g\#(index)","value":{"type":"Stack","props":{},"children":["\#(child)"]}}"#
        }
        XCTAssertNil(MemohComparison.parse(([tree] + groups).joined(separator: "\n")))

        let columns = (0..<32).map { #"{"key":"k\#($0)","label":"Column"}"# }.joined(separator: ",")
        let rows = Array(repeating: #"{"k0":1}"#, count: 32).joined(separator: ",")
        let wide = #"""
        {"op":"add","path":"/root","value":"t"}
        {"op":"add","path":"/elements/t","value":{"type":"Table","props":{"columns":[\#(columns)],"rows":[\#(rows)]},"children":[]}}
        """#
        XCTAssertNil(MemohComparison.parse(wide))
    }

    private func reject(_ token: String, _ replacements: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(plan.contains(token), file: file, line: line)
        for replacement in replacements {
            let source = plan.replacingOccurrences(of: token, with: replacement)
            XCTAssertNil(MemohComparison.parse(source), "Unexpected acceptance: \(replacement.prefix(100))", file: file, line: line)
        }
    }
}

import AppKit
import XCTest
@testable import DocDazi

/// Two versions of a file in one page (ComparedPage.swift).
@MainActor
final class ComparedPageTests: XCTestCase {
    private let renderer = MarkdownRenderer(size: 16, accent: .controlAccentColor, language: "en")

    private func page(_ old: String?, _ new: String?, _ name: String = "note.md", bySource: Bool = false, changes: [LineChange]? = nil) -> ComparedPage {
        ComparedPage(old: old, new: new, changes: changes, kind: FileTypes.kind(of: URL(fileURLWithPath: "/" + name))!, bySource: bySource, renderer: renderer)
    }

    /// The page with what went as [-…-], what is new as [+…+] and what is marked otherwise as [~…~].
    private func marked(_ page: ComparedPage) -> String {
        let all = NSRange(location: 0, length: page.text.length), text = page.text.string as NSString
        var out = "", last = "", marks = Array(repeating: "", count: page.text.length)
        page.text.enumerateAttribute(.backgroundColor, in: all) { color, range, _ in
            let mark = color as? NSColor == MDColors.new ? "+" : color as? NSColor == MDColors.gone ? "-" : ""
            for index in range.location..<NSMaxRange(range) { marks[index] = mark }
        }
        for band in page.bands { for index in band.range.location..<NSMaxRange(band.range) { marks[index] = band.kind == .new ? "+" : band.kind == .gone ? "-" : "~" } }
        for (index, mark) in marks.enumerated() {
            // Line breaks stand outside.
            let character = text.substring(with: NSRange(location: index, length: 1)), mark = character == "\n" ? "" : mark
            if mark != last { out += (last.isEmpty ? "" : last + "]") + (mark.isEmpty ? "" : "[" + mark); last = mark }
            out += character
        }
        return (out + (last.isEmpty ? "" : last + "]")).replacingOccurrences(of: "\u{2028}", with: "/").trimmingCharacters(in: .newlines)
    }

    private func places(_ page: ComparedPage) -> [String] { page.places.map { (page.text.string as NSString).substring(with: $0).trimmingCharacters(in: .whitespacesAndNewlines) } }

    func testWordsInAParagraph() {
        let page = page("# Plan\n\nDone in the middle of June, shown before July.\n\nSame.\n", "# Plan\n\nDone on the third of June, shown before August.\n\nSame.\n")
        let text = marked(page)
        XCTAssertTrue(text.hasPrefix("Plan\n"), text)
        XCTAssertTrue(text.contains("[-July-][+August+]."), text)
        XCTAssertTrue(text.hasSuffix("Same."), text)
        XCTAssertEqual(page.places.count, 1, "a paragraph is one place")
        // What went is struck through, what came is not.
        let whole = page.text.string as NSString
        XCTAssertNotNil(page.text.attribute(.strikethroughStyle, at: whole.range(of: "July").location, effectiveRange: nil))
        XCTAssertNil(page.text.attribute(.strikethroughStyle, at: whole.range(of: "August").location, effectiveRange: nil))
    }

    func testALineThatOnlyGrewKeepsItsWords() {
        XCTAssertTrue(marked(page("- 重写\n- 导出支持表格\n- 更快\n", "- 重写\n- 导出支持表格，先做合并单元格，不做公式\n- 更快\n")).contains("导出支持表格[+，先做合并单元格，不做公式+]\n"))
    }

    func testBlocksThatWentAndCame() {
        let page = page("# A\n\n- one\n- open big files faster\n- three\n", "# A\n\n- one\n- anything under 5 MB in a second\n- three\n")
        let text = marked(page)
        XCTAssertTrue(text.contains("open big files faster-]"), text)
        XCTAssertTrue(text.contains("anything under 5 MB in a second+]"), text)
        XCTAssertLessThan(text.range(of: "faster")!.lowerBound, text.range(of: "anything")!.lowerBound, "the old one stands first")
        XCTAssertEqual(page.places.count, 1, "one that stands for the other is one place")
    }

    func testASideThatIsNotThere() {
        XCTAssertEqual(marked(page(nil, "# New\n\ntext\n")), "[+New+]\n[+text+]")
        XCTAssertEqual(marked(page("# Old\n\ntext\n", nil)), "[-Old-]\n[-text-]")
        XCTAssertEqual(page(nil, "# New\n\ntext\n").places.count, 1)
        XCTAssertEqual(page("same\n", "same\n").places, [])
    }

    func testCodeInABoxGoesByLines() {
        let page = page("```js\nlet a = 1\nlet b = 2\n```\n", "```js\nlet a = 1\nlet b = 3\n```\n")
        XCTAssertEqual(marked(page), "let a = 1\n[-let b = 2-]\n[+let b = 3+]")
        XCTAssertEqual(page.bands.map(\.sign), ["−", "+"])
    }

    func testCellsOfATable() {
        let old = "area,oct,goal\neast,331,400\nsouth,287,350\nwest,1,2\n", new = "area,oct,nov,goal\neast,331,378,400\nsouth,278,322,350\nnorth,5,96,120\n"
        let page = page(old, new, "sales.csv")
        XCTAssertEqual(marked(page).split(separator: "\n").map(String.init), ["area", "oct", "[+nov+]", "goal", "east", "331", "[+378+]", "400", "south", "[~287/278~]", "[+322+]", "350",
                                                                            "[-west-]", "[-1-]", "[- -]", "[-2-]", "[+north+]", "[+5+]", "[+96+]", "[+120+]"])
        XCTAssertEqual(places(page).count, 3, "the column, the cell, the rows: \(places(page))")
        // The cells lie in one table with all columns.
        let style = page.text.attribute(.paragraphStyle, at: page.text.length - 2, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual((style?.textBlocks.last as? NSTextTableBlock)?.table.numberOfColumns, 4)
    }

    /// The cases the Windows app keeps to as well. Each row as it reads: `a→b` a changed cell, `+x` and `-x` in what came or went.
    func testTablesWithRowsOfUnequalLength() throws {
        struct Case: Decodable { let why: String, old: String, new: String, rows: [String] }
        let table = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../desktop/tests/table-cases.json")
        for one in try JSONDecoder().decode([Case].self, from: Data(contentsOf: table)) {
            let page = page(one.old, one.new, "a.csv"), text = page.text.string as NSString
            let rows = PageChanges.cells(of: page.text, in: NSRange(location: 0, length: page.text.length)).map { row in
                row.map { cell -> String in
                    let says = text.substring(with: cell).trimmingCharacters(in: .newlines)
                    let kind = page.bands.first { NSIntersectionRange($0.range, cell).length > 0 }?.kind, parts = says.components(separatedBy: "\u{2028}").map { $0.trimmingCharacters(in: .whitespaces) }
                    if kind == .changed { return (parts.count == 2 ? parts[0] : "") + "→" + parts[parts.count - 1] }
                    XCTAssertEqual(parts.count, 1, one.why)
                    return parts[0].isEmpty ? "" : (kind == .new ? "+" : kind == .gone ? "-" : "") + parts[0]
                }.joined(separator: "|").replacingOccurrences(of: #"\|+$"#, with: "", options: .regularExpression)
            }
            XCTAssertEqual(rows, one.rows, one.why)
            XCTAssertFalse(places(page).contains(""), one.why)
        }
    }

    /// Every cell that came or went has its colour behind it when the page is drawn, the last one too.
    func testTheLastCellIsColouredToo() throws {
        let small = "a,b\n1,2\n", marks = "| a | b |\n|---|---|\n| 1 | 2 |\n"
        let cases: [(why: String, page: ComparedPage, rows: [String])] = [
            ("new", page(nil, small, "a.csv"), ["++", "++"]),
            ("gone", page(small, nil, "a.csv"), ["--", "--"]),
            ("new, the last cell empty", page(nil, "a,b\n1,\n", "a.csv"), ["++", "++"]),
            ("gone, the last row empty but for its start", page("a,b,c\n1,,\n", nil, "a.csv"), ["---", "---"]),
            ("new in Markdown", page(nil, marks), ["++", "++"]),
            ("gone in Markdown", page(marks, nil), ["--", "--"]),
            ("new in Markdown, with text after it", page("end\n", marks + "\nend\n"), ["++", "++"]),
            ("a new last row", page(small, small + "3,4\n", "a.csv"), ["  ", "  ", "++"]),
            ("a last row that went", page(small + "3,4\n", small, "a.csv"), ["  ", "  ", "--"]),
            ("a new last column", page(small, "a,b,c\n1,2,3\n", "a.csv"), ["  +", "  +"]),
            ("a last column that went", page("a,b,c\n1,2,3\n", small, "a.csv"), ["  -", "  -"]),
        ]
        for one in cases {
            let view = MDTextView.make(), shown = NSRect(x: 0, y: 0, width: 600, height: 400)
            view.textStorage!.setAttributedString(one.page.text)
            view.bands = one.page.bands
            let layout = view.layoutManager!
            layout.ensureLayout(for: view.textContainer!)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: shown))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            view.drawBackground(in: shown)
            NSGraphicsContext.restoreGraphicsState()
            let scale = CGFloat(bitmap.pixelsWide) / shown.width
            let rows = try PageChanges.cells(of: one.page.text, in: NSRange(location: 0, length: one.page.text.length)).map { row in
                try row.map { cell -> String in
                    let style = one.page.text.attribute(.paragraphStyle, at: cell.location, effectiveRange: nil) as? NSParagraphStyle
                    let block = try XCTUnwrap(style?.textBlocks.last)
                    let area = layout.boundsRect(for: block, glyphRange: layout.glyphRange(forCharacterRange: cell, actualCharacterRange: nil)).offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
                    // The bitmap context is not flipped, so rows count from the bottom.
                    let color = try XCTUnwrap(bitmap.colorAt(x: Int(area.midX * scale), y: Int((shown.height - area.midY) * scale)))
                    return color.alphaComponent < 0.02 ? " " : color.greenComponent > color.redComponent ? "+" : "-"
                }.joined()
            }
            XCTAssertEqual(rows, one.rows, one.why)
        }
    }

    func testATableInMarkdown() {
        let text = marked(page("| a | b |\n|---|---|\n| 1 | 2 |\n", "| a | b |\n|---|---|\n| 1 | 3 |\n"))
        XCTAssertTrue(text.contains("[~2/3~]"), text)
    }

    func testLines() {
        let page = page("a\nb\nc\n", "a\nB\nc\nd\n", "x.js", changes: [LineChange(lines: 1..<2, old: 1..<2), LineChange(lines: 3..<4, old: 3..<3)])
        XCTAssertEqual(marked(page), "a\n[-b-]\n[+B+]\nc\n[+d+]")
        XCTAssertEqual(page.bands.map(\.sign), ["−", "+", "+"])
        XCTAssertEqual(places(page), ["b\nB", "d"])
        // The source of a page is shown the same way.
        XCTAssertEqual(marked(self.page("# a\n", "# b\n", bySource: true, changes: [LineChange(lines: 0..<1, old: 0..<1)])), "[-# a-]\n[+# b+]")
        XCTAssertFalse(ComparedPage.isLaidOut(.code(language: nil)))
        XCTAssertTrue(ComparedPage.isLaidOut(.markdown))
    }

    /// Links lead to files as they are now, and a box would write to one.
    func testNothingInItActs() {
        let page = page("[a](b.md)\n\n- [ ] task\n", "[a](c.md)\n\n- [x] task\n"), all = NSRange(location: 0, length: page.text.length)
        for key in [NSAttributedString.Key.link, .mdTask] {
            page.text.enumerateAttribute(key, in: all) { value, _, _ in XCTAssertNil(value) }
        }
        XCTAssertEqual(page.places.count, 2, "another address, and a box that was ticked")
    }

    func testALongPageIsQuick() {
        let lines = (0..<4000).map { "Paragraph number \($0) says something of its own." }
        var other = lines
        for index in stride(from: 5, to: 4000, by: 400) { other[index] = "Paragraph number \(index) says something else now." }
        let (old, new) = (lines.joined(separator: "\n\n"), other.joined(separator: "\n\n"))
        let drawing = quickest(of: 3) { _ = renderer.render(new) }
        let took = quickest(of: 3) { XCTAssertEqual(page(old, new).places.count, 10) }
        XCTAssertLessThan(took, drawing * 8 + 0.2, "drawing one takes \(drawing) s")
    }
}

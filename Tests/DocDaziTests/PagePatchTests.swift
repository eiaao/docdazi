import XCTest
@testable import DocDazi

/// A page put together from the one before is the page that rendering all of the text gives.
@MainActor
final class PagePatchTests: XCTestCase {
    private func describe(_ page: RenderedDocument) -> [String] {
        var said: [String] = []
        page.text.enumerateAttributes(in: NSRange(location: 0, length: page.text.length)) { attributes, range, _ in
            var words = attributes.filter { $0.key != .mdBlocks && $0.key != .attachment && $0.key != .paragraphStyle }.map { "\($0.key.rawValue)=\($0.value)" }.sorted()
            if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
                let blocks = style.textBlocks.compactMap { $0 as? NSTextTableBlock }.map { "\($0.startingRow),\($0.startingColumn)" }
                words.append("\(style.paragraphSpacingBefore) \(style.paragraphSpacing) \(style.headIndent) \(style.firstLineHeadIndent) \(style.alignment.rawValue) \(style.tabStops.count) \(blocks)")
            }
            for box in (attributes[.mdBlocks] as? MDBlockStack)?.items ?? [] { words.append("\(box.kind) \(box.range) \(box.indent) \(box.code ?? "-") \(box.label ?? "-")") }
            said.append("\(range) \((page.text.string as NSString).substring(with: range)) \(words)")
        }
        said += page.blocks.map { "\($0.source) \($0.rendered)" }
        said += page.outline.map { "\($0.id) \($0.title) \($0.level) \($0.range) \($0.source) \($0.anchor)" }
        said += page.tops.map { "\($0.source) \($0.rendered)" }
        return said
    }

    /// True when it was put together, not rendered anew.
    @discardableResult
    private func check(_ old: String, _ new: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let page = MarkdownRenderer().render(old), storage = NSMutableAttributedString(attributedString: page.text)
        guard let (joined, patch) = MarkdownRenderer().render(new, from: page) else { return false }
        let whole = MarkdownRenderer().render(new)
        let (a, b) = (describe(joined), describe(whole))
        if a != b {
            let at = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }
            XCTFail("\(old.debugDescription) → \(new.debugDescription): \(at.map { "\($0.element)" } ?? "\(a.count) \(b.count)")", file: file, line: line)
        }
        patch.apply(to: storage)
        XCTAssertTrue(storage.isEqual(to: joined.text), file: file, line: line)
        return true
    }

    private static let pieces = [
        "# Heading", "## Same", "## Same", "Setext\n---", "A paragraph\nof two lines", "Another **one** with `code`", "- one\n- two", "- one\n\n- loose", "1. first\n2. second",
        "- [ ] task\n- [x] done", "> quote\n> more", "> [!NOTE]\n> Inside\n\n> plain", "| a | b |\n| --- | --- |\n| 1 | 2 |", "```swift\nlet a = 1\n\nlet b = 2\n```", "```sh\nls\n```", "    indented",
        "---", "***", "<div>\n\ninside\n\n</div>", "<p align=\"center\">centred</p>", "<!-- nothing -->", "Text\n- list right after", "Text\n\n\n\n\nfar", "  continued", "```\nnever closed", "$x$ and [[Note]]",
        "中文段落，有**重点**。", "👍 emoji", "* * *", "+ plus", "10) ten", "<details>\n<summary>S</summary>"
    ]

    func testAPageFromTheOneBefore() {
        var generator = Steady(seed: 7), together = 0, all = 0
        for _ in 0..<1500 {
            var parts = (0..<Int.random(in: 1...9, using: &generator)).map { _ in Self.pieces.randomElement(using: &generator)! }
            func text() -> String { parts.joined(separator: "\n\n") + (parts.count % 3 == 0 ? "" : "\n") }
            let old = text(), at = Int.random(in: 0..<parts.count, using: &generator)
            switch Int.random(in: 0..<5, using: &generator) {
            case 0: parts.remove(at: at)
            case 1: parts.insert(Self.pieces.randomElement(using: &generator)!, at: at)
            case 2: parts[at] += " more"
            case 3: parts[at] = Self.pieces.randomElement(using: &generator)! + "\n" + parts[at]
            default: parts[at] = Self.pieces.randomElement(using: &generator)!
            }
            guard text() != old else { continue }
            all += 1
            if check(old, text()) { together += 1 }
        }
        XCTAssertGreaterThan(together, all / 3, "\(together) of \(all)")
    }

    func testWhatIsAboutAllOfTheDocumentIsRenderedAnew() {
        XCTAssertFalse(check("[a]\n\nb\n\nc\n", "[a]\n\n[a]: http://x.y\n\nc\n"))
        XCTAssertFalse(check("---\na: 1\n---\n\nb\n", "---\na: 2\n---\n\nb\n"))
        XCTAssertFalse(check("a\n\nb\n\nc\n", "a\n\n```\n\nc\n"), "all that follows is code now")
        XCTAssertTrue(check("a\n\nb\n\nc\n\nd\n", "a\n\nB\n\nc\n\nd\n"))
    }

    func testPlainTextAndLongCodeFromTheOneBefore() {
        let code = (0..<30_000).map { "let value\($0) = 1\n" }.joined(), text = "one\n\ntwo\nthree"
        func check(_ old: String, _ new: String, _ kind: DocumentKind, line: UInt = #line) -> Bool {
            let page = MarkdownRenderer().render(file: old, kind: kind), storage = NSMutableAttributedString(attributedString: page.text)
            guard let (joined, patch) = MarkdownRenderer().render(file: new, kind: kind, from: page) else { return false }
            XCTAssertTrue(describe(joined) == describe(MarkdownRenderer().render(file: new, kind: kind)), line: line)
            patch.apply(to: storage)
            XCTAssertTrue(storage.isEqual(to: joined.text), line: line)
            return true
        }
        let swift = DocumentKind.code(language: "swift")
        XCTAssertTrue(check(code, code.replacingOccurrences(of: "value500 = 1", with: "value500 = 27"), swift))
        XCTAssertTrue(check(code, code.replacingOccurrences(of: "let value500 = 1\n", with: ""), swift))
        XCTAssertTrue(check(code, code.replacingOccurrences(of: "let value500 = 1\n", with: "a\nb\n"), swift))
        // The room of the box is above the first line and below the last; a short file has colours.
        XCTAssertFalse(check(code, "first\n" + code, swift))
        XCTAssertFalse(check(code, code + "last\n", swift))
        XCTAssertFalse(check("let a = 1\nlet b = 2\nlet c = 3\n", "let a = 1\nlet b = 3\nlet c = 3\n", swift))
        let table = DocumentKind.table(separator: ","), rows = "k,v,w\na,1,x\nb,2,\"y\nz\"\nc,3,\n"
        for new in ["k,v,w\na,10,x\nb,2,\"y\nz\"\nc,3,\n", "k,v,w\na,1,x\nb,2,\"y\n\nzz\"\nc,,q\n", "k,V,w\na,1,x\nb,2,\"y\nz\"\nc,3,\n"] { XCTAssertTrue(check(rows, new, table), new) }
        for new in ["k,v,w\na,1,x\nc,3,\n", "k,v,w,n\na,1,x\nb,2,\"y\nz\"\nc,3,\n", rows + "d,4,\n", ""] { XCTAssertFalse(check(rows, new, table), new) }
        for new in ["", "one", "one\n\n2\nthree", "0\none\n\ntwo\nthree\n4"] { XCTAssertTrue(check(text, new, .text), new) }
    }

    func testTheLinesInWhichTwoTextsDiffer() {
        func differ(_ a: String, _ b: String) -> [String]? {
            a.stretch(differingFrom: b).map { [(a as NSString).substring(with: $0.own), (b as NSString).substring(with: $0.other)] }
        }
        XCTAssertNil(differ("a\nb\n", "a\nb\n"))
        XCTAssertEqual(differ("a\nb\nc\n", "a\nB\nc\n"), ["b\n", "B\n"])
        XCTAssertEqual(differ("a\nb", "a\nb\n"), ["b", "b\n"])
        XCTAssertEqual(differ("a\na\n", "a\na\na\n"), ["", "a\n"])
        XCTAssertEqual(differ("", "一\n"), ["", "一\n"])
        XCTAssertEqual(differ("👍一\n二\n三", "👍一\n三"), ["二\n", ""])
        XCTAssertEqual(differ("xb\n", "b\n"), ["xb\n", "b\n"])
    }
}

/// The same numbers every time.
struct Steady: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

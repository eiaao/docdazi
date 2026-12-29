import Markdown
import XCTest
@testable import DocDazi

@MainActor
final class TakeBackSpeedTests: XCTestCase {
    static func long(_ bytes: Int = 1_000_000, changed: Bool) -> String {
        var text = "# Long\n\n", n = 0
        let every = max(2, bytes / 175 / 500)
        while text.utf8.count < bytes {
            n += 1
            if n % 40 == 0 { text += "## Section \(n)\n\n" }
            text += "Paragraph \(n) has **some** words in it, `code` and a [link](https://example.com/\(n)), \(changed && n % every == 0 ? "and now it says something else" : "as it has always said") and it goes on for a while longer.\n\n"
        }
        return text
    }

    func testPhases() throws {
        guard ProcessInfo.processInfo.environment["TAKE_BACK_SPEED"] != nil else { throw XCTSkip("Only when TAKE_BACK_SPEED is set") }
        let old = Self.long(changed: false), now = Self.long(changed: true)
        func time(_ what: String, _ work: () -> Void) { for _ in 0..<3 { let s = Date(); autoreleasepool { work() }; print(what, Int(Date().timeIntervalSince(s) * 1000), "ms") } }
        var page: RenderedDocument!
        time("render") { page = MarkdownRenderer().render(now) }
        let a = old.components(separatedBy: "\n"), b = now.components(separatedBy: "\n")
        let changes = zip(a, b).enumerated().filter { $0.element.0 != $0.element.1 }.map { LineChange(lines: $0.offset..<$0.offset + 1, old: $0.offset..<$0.offset + 1) }
        print("bytes", now.utf8.count, "changes", changes.count, "blocks", page.blocks.count)
        let result = LineResult(textVersion: 0, reads: 0, state: .changed, old: old, changes: changes)
        time("places") { _ = PageChanges(result, on: page, kind: .markdown) }
        let store = ReaderStore()
        store.controller.container.frame.size = NSSize(width: 800, height: 700)
        time("show") { store.controller.show(page.text) }
        time("layout top") { store.controller.reader.scrollCharacterToTop(0); _ = store.controller.reader.characters(in: store.controller.reader.visibleRect) }
        time("show+scroll middle") { store.controller.show(page.text); store.controller.reader.scrollCharacterToTop(page.text.length / 2) }
        time("lines") { _ = TextLines(now) }
        time("lineCount") { _ = now.utf8.reduce(into: 1) { if $1 == UInt8(ascii: "\n") { $0 += 1 } } }
        time("decode") { _ = FileTypes.decode(Data(now.utf8)) }
        time("parse only") { _ = Document(parsing: now, options: [.disableSmartOpts]).childCount }
        let usual = Self.long(40_000, changed: true)
        time("usual render") { _ = MarkdownRenderer().render(usual) }
        let code = (0..<40_000).map { "let value\($0) = \($0) // and" }.joined(separator: "\n")
        time("code 1 MB render \(code.utf8.count)") { _ = MarkdownRenderer().render(file: code, kind: .code(language: "swift")) }
        let less = String(code.prefix(390_000)), small = String(code.prefix(40_000))
        time("code 390 KB render") { _ = MarkdownRenderer().render(file: less, kind: .code(language: "swift")) }
        time("code 40 KB render") { _ = MarkdownRenderer().render(file: small, kind: .code(language: "swift")) }
        let csv = "a,b,c,d\n" + (0..<40_000).map { "row \($0),1,2,some words" }.joined(separator: "\n")
        time("csv 1 MB render") { _ = MarkdownRenderer().render(file: csv, kind: .table(separator: ",")) }
        time("csv rows") { _ = FileTypes.delimitedRows(csv, separator: ",") }
        time("text render") { _ = MarkdownRenderer().render(file: now, kind: .text) }
    }
}

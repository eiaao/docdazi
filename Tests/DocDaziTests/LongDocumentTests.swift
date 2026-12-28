import XCTest
@testable import DocDazi

/// A document four times as long may take about four times as long, not sixteen. Comparing a size with another on the
/// same machine says so without depending on how fast the machine is.
@MainActor
final class LongDocumentTests: XCTestCase {
    /// How many times longer the work takes with four times the document.
    private func growth(_ size: Int, _ work: (Int) -> Void) -> Double {
        let short = quickest(of: 3) { autoreleasepool { work(size) } }
        return quickest(of: 3) { autoreleasepool { work(size * 4) } } / short
    }

    private func sections(_ count: Int) -> String {
        (0..<count).map { "## Section \($0)\n\nSome **bold** text and `code` for \($0).\n\n- one\n- two\n\n" }.joined()
    }

    func testStylingTheEditorKeepsUpWithTheLength() {
        let texts = [1500, 6000].reduce(into: [Int: String]()) { $0[$1] = sections($1) }
        let grown = growth(1500) { count in
            let styler = MarkdownStyler(size: 17, accent: .systemBlue, live: true, baseURL: nil)
            let storage = NSTextStorage(string: texts[count]!)
            styler.apply(styler.analyze(texts[count]!), to: storage, active: NSRange(location: 0, length: 0))
        }
        XCTAssertLessThan(grown, 9)
    }

    func testStylingInPagesIsTheSameAsAllAtOnce() {
        let text = sections(2000)
        let styler = MarkdownStyler(size: 17, accent: .systemBlue, live: true, baseURL: nil)
        let analysis = styler.analyze(text), active = NSRange(location: 31_000, length: 40)
        let paged = NSTextStorage(string: text), whole = NSTextStorage(string: text)
        styler.apply(analysis, to: paged, active: active)
        styler.apply(analysis, to: whole, active: active, range: NSRange(location: 0, length: whole.length))
        XCTAssertTrue(paged.isEqual(to: whole))
    }

    /// Each code block and quote has a decoration of its own.
    func testManyDecoratedBlocksKeepUpWithTheLength() {
        let texts = [1500, 6000].reduce(into: [Int: String]()) { texts, count in
            texts[count] = (0..<count).map { "> quote \($0)\n\n```\nplain \($0)\n```\n\n" }.joined()
        }
        XCTAssertLessThan(growth(1500) { _ = MarkdownRenderer().render(texts[$0]!) }, 9)
    }

    func testReplacingAPageKeepsUpWithTheLength() {
        let rendered = [1500, 6000].reduce(into: [Int: NSAttributedString]()) { $0[$1] = MarkdownRenderer().render(sections($1)).text }
        let store = ReaderStore()
        let storage = store.controller.reader.textStorage!
        let grown = growth(1500) { count in
            store.controller.show(rendered[count]!)
            store.controller.show(rendered[count]!)
            XCTAssertEqual(storage.length, rendered[count]!.length)
        }
        XCTAssertLessThan(grown, 9)
    }

    func testPicturesOnThePageAreKeptPastTheLimit() {
        let cache = PictureCache<NSImage>(limit: 10)
        var page = (0..<50).map { _ in NSImage(size: NSSize(width: 1, height: 1)) }
        for (index, image) in page.enumerated() { cache.keep(image, for: "\(index)") { $0 } }
        cache.trim()
        XCTAssertEqual((0..<50).filter { cache["\($0)"] != nil }.count, 50, "a picture that is shown would be drawn again and again")
        autoreleasepool { page = [] }
        cache.trim()
        XCTAssertEqual((0..<50).filter { cache["\($0)"] != nil }.count, 10)
    }

    /// Text without the characters of an address is not searched; every kind of address still has to be found.
    func testEveryKindOfAddressIsFound() {
        for address in ["www.a.com", "WWW.A.COM", "http://a.com", "HTTPS://a.com/x", "ftp://a.com", "me@a.com"] {
            XCTAssertEqual(GFM.autolinks(in: "see \(address) there").map(\.0), [NSRange(location: 4, length: (address as NSString).length)], address)
        }
        XCTAssertTrue(GFM.autolinks(in: "An ordinary sentence. And another: 1/2.").isEmpty)
    }

    func testRenderedTextIsTracedToItsSource() {
        let text = "# One\n\nTwo words\n\n> [!NOTE]\n> Inside\n\n| a |\n|---|\n| cell |\n"
        let document = MarkdownRenderer().render(text)
        func source(of word: String) -> Int { document.sourceOffset(forRendered: (document.text.string as NSString).range(of: word).location) }
        XCTAssertEqual(source(of: "One"), 0)
        XCTAssertEqual(source(of: "words"), 7)
        XCTAssertEqual(source(of: "Inside"), 20)
        XCTAssertEqual(source(of: "cell"), 38)
        let title = (document.text.string as NSString).range(of: "words\n").upperBound
        XCTAssertEqual(document.sourceOffset(forRendered: title), 18, "the title of an alert is the alert's")
        XCTAssertEqual(document.sourceOffset(forRendered: document.text.length), 38)
    }
}

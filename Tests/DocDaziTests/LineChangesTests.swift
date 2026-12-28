import Foundation
import XCTest
@testable import DocDazi

/// What the helper finds between the text seen last and the one there is now, over real files.
final class LineDiffTests: XCTestCase {
    private var folder: SeenFolder!
    override func setUpWithError() throws { folder = try SeenFolder() }
    override func tearDown() { folder?.remove() }

    private func compare(_ base: String, _ current: String) async throws -> [LineChange] { try await folder.compare(base, current).changes }

    func testMarksAddedModifiedAndDeletedLines() async throws {
        let mixed = try await compare("one\ntwo\nthree\nfour\nfive\nsix\n", "one\nnew\ntwo\nTHREE\nfour\nsix\n")
        XCTAssertEqual(mixed, [
            LineChange(lines: 1..<2, old: 1..<1),
            LineChange(lines: 3..<4, old: 2..<3),
            LineChange(lines: 5..<5, old: 4..<5),
        ])
        XCTAssertEqual(mixed.map(\.kind), [.added, .modified, .deleted])
        let first = try await compare("", "A")
        XCTAssertEqual(first, [LineChange(lines: 0..<1, old: 0..<0)])
        let same = try await compare("a\nb\n", "a\nb\n")
        XCTAssertEqual(same, [])
    }

    func testWhitespaceOnlyChangesAreLeftOut() async throws {
        for (base, current) in [("a\nb\n", "a  \nb\n"), ("a\nb\n", "a\r\nb\r\n"), ("a\r\nb\r\n", "a\nb\r\n"), ("a\nb\n", "a\nb"),
                                ("a\n\nb\n", "a\n\n\n\nb\n"), ("a\n\n\nb\n", "a\n\nb\n")] {
            let found = try await compare(base, current)
            XCTAssertEqual(found, [], "\(base.debugDescription) → \(current.debugDescription)")
        }
        let indented = try await compare("a\n  b\n", "a\n    b\n")
        XCTAssertEqual(indented, [LineChange(lines: 1..<2, old: 1..<2)], "white space at the start of a line means something in YAML or Python")
        let composed = try await compare("caf\u{E9}\n", "cafe\u{301}\n")
        XCTAssertEqual(composed, [LineChange(lines: 0..<1, old: 0..<1)], "the same to look at, but other bytes")
        let zero = try await folder.compare("a\0b\nc\n", "a\0b\nC\n")
        XCTAssertEqual([zero.state == .changed, zero.why == .binary], [true, true], "with a NUL byte it is no text: that it changed is still said")
        let crossed = try await compare("a\r\nb\r\nc\r\n", "a\nB\nc\n")
        XCTAssertEqual(crossed, [LineChange(lines: 1..<2, old: 1..<2)], "only the changed line, not every line ending")
    }

    /// Thousands of scattered edits in 100,000 lines: every one is found, in no more than a few times what git takes.
    func testManyScatteredEditsInALongFile() async throws {
        let base = (0..<100_000).map { "l\($0)" }
        var current = base
        for index in stride(from: 7, to: 100_000, by: 33) { current[index] += "x" }
        let old = base.joined(separator: "\n") + "\n", new = current.joined(separator: "\n") + "\n"
        let expected = stride(from: 7, to: 100_000, by: 33).map { LineChange(lines: $0..<($0 + 1), old: $0..<($0 + 1)) }
        let found = try await compare(old, new)
        XCTAssertEqual(found, expected)

        for (name, text) in [("old", old), ("new", new)] { try folder.write(text, to: name) }
        let git = try quickest {
            let task = Process(), ended = DispatchSemaphore(value: 0)
            task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            task.arguments = ["-C", folder.work.path, "diff", "--no-index", "-U0", "--ignore-space-at-eol", "--ignore-blank-lines", "--output=out", "old", "new"]
            task.terminationHandler = { _ in ended.signal() }
            try task.run()
            ended.wait()
            XCTAssertEqual(task.terminationStatus, 1)
        }
        let file = folder.work.appendingPathComponent("note.md"), name = try await folder.helper.hash(Data(new.utf8)).value
        var comparison = TimeInterval.infinity
        for _ in 0..<5 {
            let start = Date()
            _ = try await folder.helper.compare(file, in: folder.work, hash: name, text: nil)
            comparison = min(comparison, Date().timeIntervalSince(start))
        }
        XCTAssertLessThan(comparison, 3 * git, "git alone takes \(git)")
    }

    /// The state of the tree is read without starting programs that a repository names.
    func testGitStatusDoesNotStartTheFileSystemMonitor() throws {
        let repository = try SeenFolder(git: true)
        defer { repository.remove() }
        try repository.write("staged\n")
        // A monitor the repository names: plain git starts it, the app must not.
        let marker = repository.work.appendingPathComponent("monitor-ran")
        let monitor = try repository.write("#!/bin/sh\ntouch '\(marker.path)'\nexit 1\n", to: "monitor.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: monitor.path)
        _ = try GitStatus.run("/usr/bin/git", ["-C", repository.work.path, "config", "core.fsmonitor", monitor.path])
        XCTAssertNotNil(GitStatus.load(at: repository.work))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        _ = try GitStatus.run("/usr/bin/git", ["-C", repository.work.path, "status"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "the check above would have seen the monitor run")
    }

    func testTextLinesPlaceChangesInUTF16() {
        let lines = TextLines("😀a\nbc\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.characters(of: 0..<1), NSRange(location: 0, length: 3))
        XCTAssertEqual(lines.characters(of: 1..<2), NSRange(location: 4, length: 2))
        XCTAssertEqual(lines.characters(of: 2..<2), NSRange(location: 7, length: 0))
        XCTAssertEqual([0, 3, 4, 6, 7].map(lines.line(at:)), [0, 0, 1, 1, 2])
        // Each empty line is its newline, so two added blank lines are both covered.
        XCTAssertEqual(TextLines("A\n\n\nB\n").characters(of: 1..<3), NSRange(location: 2, length: 2))
        XCTAssertEqual(TextLines("").count, 0)
    }
}

/// Which part of the page each change belongs to.
final class PageChangesTests: XCTestCase {
    private var folder: SeenFolder!
    override func setUpWithError() throws { folder = try SeenFolder() }
    override func tearDown() { folder?.remove() }

    private func page(_ base: String, _ current: String, _ kind: DocumentKind = .markdown) async throws -> (changes: PageChanges, text: NSString) {
        let result = try await folder.compare(base, current)
        let renderer = MarkdownRenderer()
        let rendered = kind.isMarkdown ? renderer.render(current) : renderer.render(file: current, kind: kind)
        return (PageChanges(result, on: rendered, kind: kind), rendered.text.string as NSString)
    }

    private func shown(_ page: (changes: PageChanges, text: NSString)) -> [String] {
        page.changes.marks.map { mark in
            let text = mark.range.length == 0 ? String(page.text.substring(from: mark.range.location).prefix(4)) : page.text.substring(with: mark.range)
            return "\(mark.kind):" + text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func testAChangedLineMarksItsWholeParagraph() async throws {
        let found = try await page("# Title\n\nOne line\nsecond line\n\nOther\n", "# Title\n\nOne line\nsecond LINE\n\nOther\n")
        XCTAssertEqual(shown(found), ["modified:One line second LINE"])
        XCTAssertEqual(found.changes.groups[0].old, 2..<4, "the earlier text is that of the whole paragraph")
    }

    func testAddedAndDeletedParagraphs() async throws {
        let both = try await page("# Title\n\nGone\n\nKept\n", "# Title\n\nNew\n\nKept\n\nMore\n")
        XCTAssertEqual(shown(both), ["modified:New", "added:More"])
        let deleted = try await page("# Title\n\nGone\n\nKept\n", "# Title\n\nKept\n")
        XCTAssertEqual(shown(deleted), ["deleted:Kept"])
        let atEnd = try await page("Kept\n\nGone\n", "Kept\n")
        XCTAssertEqual(atEnd.changes.marks, [LineMark(kind: .deleted, range: NSRange(location: atEnd.text.length, length: 0))])
        let blank = try await page("A\n\n\nB\n", "A\n\nB\n")
        XCTAssertEqual(blank.changes.marks, [], "a removed blank line shows nothing")
    }

    func testListItemsCodeBlocksAndFrontMatter() async throws {
        // The second item changed and a line was taken out of the code block.
        let result = try await page("- one\n- two\n\n```\na\nb\n```\n", "- one\n- TWO\n\n```\na\n```\n")
        XCTAssertEqual(result.changes.marks.map(\.kind), [.modified, .modified])
        XCTAssertEqual(shown(result).first, "modified:•\tTWO", "an item is marked with its bullet")
        let front = try await page("---\ntitle: A\n---\n\n# Body\n", "---\ntitle: B\n---\n\n# Body\n")
        XCTAssertEqual(front.changes.marks.map(\.kind), [.modified])
        XCTAssertTrue(shown(front)[0].contains("title: B"))
        let hidden = try await page("A [link][l]\n\nB\n\n[l]: https://a.example\n", "A [link][l]\n\nB\n\n[l]: https://b.example\n")
        XCTAssertEqual(hidden.changes.marks.map(\.kind), [.hidden], "an address is not on the page")
    }

    /// One pass over the blocks: 3000 changes over 100,000 blocks stay quick.
    func testManyChangesOverManyBlocks() throws {
        let source = (0..<100_000).map { "# Heading \($0)" }.joined(separator: "\n")
        let lines = TextLines(source)
        let blocks = (0..<100_000).map { RenderedBlock(source: lines.characters(of: $0..<$0 + 1), rendered: lines.characters(of: $0..<$0 + 1)) }
        let changes = stride(from: 5, to: 100_000, by: 33).map { LineChange(lines: $0..<$0 + 1, old: $0..<$0 + 1) }
        let page = RenderedDocument(text: NSAttributedString(string: source), outline: [], source: source, blocks: blocks)
        let start = Date()
        let found = PageChanges(LineResult(textVersion: 0, reads: 0, state: .changed, old: source, changes: changes), on: page, kind: .markdown)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(found.groups.count, changes.count)
    }

    func testTableCellsAndRows() async throws {
        let head = "| Name | Price |\n| --- | --- |\n"
        let found = try await page(head + "| Tea | 3 |\n| Milk | 2 |\n| Rice | 9 |\n", head + "| Tea | **4** |\n| Rice | 9 |\n| Salt | 1 |\n")
        XCTAssertEqual(found.changes.cells.map { [$0.was, $0.now, found.text.substring(with: $0.range)] }, [["3", "4", "4\n"]])
        XCTAssertEqual(found.changes.newRows.map(found.text.substring(with:)), ["Salt\n1\n"])
        XCTAssertEqual(found.changes.cuts.map(\.rows), [[["Milk", "2"]]])
        XCTAssertEqual(found.text.substring(from: found.changes.cuts[0].location).prefix(4), "Rice", "the row that went stood above this one")
        XCTAssertEqual(found.changes.marks.map(\.kind), [.modified])

        let other = try await page(head + "| Tea | 3 |\n", "| Name | Price | New |\n| --- | --- | --- |\n| Tea | 3 | |\n")
        XCTAssertEqual(other.changes.cells, [], "with other columns it is another table")
        XCTAssertTrue(other.changes.groups[0].hasWords)
    }

    func testCSVByCell() async throws {
        let found = try await page("a,b\n1,2\n\"x\ny\",4\n5,6\n", "a,b\n1,3\n\"x\ny\",4\n", .table(separator: ","))
        XCTAssertEqual(found.changes.cells.map { [$0.was, $0.now] }, [["2", "3"]])
        XCTAssertEqual(found.changes.cuts.map(\.rows), [[["5", "6"]]])
        XCTAssertFalse(found.changes.offPage)
        let columns = try await page("a,b\n1,2\n", "a,b,c\n1,2,3\n", .table(separator: ","))
        XCTAssertTrue(columns.changes.offPage)
    }

    func testCodeAndTextByLine() async throws {
        let code = try await page("let a = 1\nlet b = 2\n", "let a = 1\nlet b = 3\nlet c = 4\n", .code(language: "swift"))
        XCTAssertTrue(code.changes.byLine)
        XCTAssertEqual(shown(code), ["modified:let b = 3\nlet c = 4"])
        let text = try await page("one\ntwo\nthree\n", "one\nthree\n", .text)
        XCTAssertEqual(shown(text), ["deleted:thre"])
        let minified = "{" + (0..<60).map { "\"k\($0)\":\($0)" }.joined(separator: ",") + "}"
        let json = try await page(minified, minified.replacingOccurrences(of: ":59", with: ":60"), .code(language: "json"))
        XCTAssertTrue(json.changes.offPage, "laid out for reading it has other lines")
    }
}

final class WordDiffTests: XCTestCase {
    private func changed(_ old: String, _ now: String) throws -> (old: [String], now: [String]) {
        func text(_ source: String) -> NSAttributedString { MarkdownRenderer().render(source).text }
        let (before, after) = (text(old), text(now))
        let words = [before, after].map { WordDiff.words(in: $0, NSRange(location: 0, length: $0.length)) }
        let found = try XCTUnwrap(WordDiff.compare(words[0], words[1]))
        return (WordDiff.ranges(found.old, of: words[0]).map((before.string as NSString).substring), WordDiff.ranges(found.now, of: words[1]).map((after.string as NSString).substring))
    }

    func testWordsAndChineseCharacters() throws {
        let english = try changed("The quick brown fox jumps", "The slow brown fox leaps high")
        XCTAssertEqual(english.old, ["quick", "jumps"])
        XCTAssertEqual(english.now, ["slow", "leaps high"])
        let chinese = try changed("今天天气很好，适合出门。", "今天天气不好，适合出门。")
        XCTAssertEqual(chinese.old, ["很"])
        XCTAssertEqual(chinese.now, ["不"])
        // A comma that stayed between two changes is taken with them.
        XCTAssertEqual(try changed("a red, big cat sat", "a blue, tiny cat sat").now, ["blue, tiny"])
        XCTAssertEqual(try changed("version 1.2.3 is out", "version 1.2.4 is out").now, ["1.2.4"])
    }

    /// The number the page gives an item is not something that was written.
    func testListMarkersAreNoWords() throws {
        XCTAssertEqual(try changed("1. one\n1. two", "1. zero\n1. one\n1. two").now, ["zero"])
        XCTAssertEqual(try changed("- one two", "3. one two").now, [])
    }

    func testTextsWithNothingInCommonAreNotCompared() {
        func words(_ prefix: String) -> [WordDiff.Word] { (0..<4_000).map { WordDiff.Word(text: "\(prefix)\($0)", range: NSRange(location: $0, length: 1)) } }
        XCTAssertNil(WordDiff.compare(words("a"), words("b")))
    }
}

/// The marks in the text views, from the file on the disk on.
@MainActor
final class LineMarksTests: XCTestCase {
    private var folder: SeenFolder!
    private var bench: Workbench!

    override func setUpWithError() throws { folder = try SeenFolder() }
    override func tearDown() async throws {
        bench?.switchFolder(to: nil)
        folder?.remove()
        for key in ["showsLineChanges", "tracksChanges"] { UserDefaults.standard.removeObject(forKey: key) }
        AppPreferences.shared.showsLineChanges = true
        AppPreferences.shared.clearRecentFolders()
    }

    /// Opens a file that said `seen` when the folder was looked at first, and says `current` now.
    private func open(_ seen: String, _ current: String, name: String = "note.md") async throws -> ReaderStore {
        let file = try folder.write(seen, to: name)
        bench = Workbench(target: DocumentTarget(workspace: folder.work, reopensFolderTabs: false))
        await bench.changes.refresh()
        try folder.write(current, to: name)
        await bench.changes.refresh()
        bench.open(file)
        let store = bench.focusedStore
        store.lineChangesDelay = 0.05
        return store
    }

    /// From the file on disk to the marks: open, type, then turn the marks off.
    func testEditorMarksFollowWhatWasSeenWhileTyping() async throws {
        let store = try await open("# T\n\nkeep\n\nold\n\nmid\n\ngone\n", "# T\n\nkeep\n\nnew\n\nmid\n")
        let controller = store.controller
        store.setMode(.source)
        controller.container.frame.size = NSSize(width: 900, height: 600)
        controller.container.layoutSubtreeIfNeeded()
        try await waitUntil { store.lineChanges != nil }
        controller.sync()
        try await waitUntil { controller.editor.lineChanges.count == 2 }
        XCTAssertEqual(controller.editor.lineChanges, [LineMark(kind: .modified, range: NSRange(location: 11, length: 3)),
                                                     LineMark(kind: .deleted, range: NSRange(location: 20, length: 0))])

        controller.editor.setSelectedRange(NSRange(location: 0, length: 0))
        controller.editor.insertText("Intro\n", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { store.lineChanges?.textVersion == store.textVersion }
        controller.sync()
        try await waitUntil { controller.editor.lineChanges.first?.kind == .added }
        XCTAssertEqual(controller.editor.lineChanges.first, LineMark(kind: .added, range: NSRange(location: 0, length: 5)))

        store.prefs.showsLineChanges = false
        controller.sync()
        XCTAssertEqual(controller.editor.lineChanges, [])
        XCTAssertEqual(controller.reader.lineChanges, [])
        XCTAssertNotNil(store.lineChanges, "the footer still offers the switch")
    }

    /// While a render is pending the reading view shows the old text, so it keeps the marks for that text
    /// and takes the new ones only with the render that shows them.
    func testReadingViewIsMarkedForTheTextItShows() async throws {
        let store = try await open("A\n\nB\n", "A\n\nB changed\n")
        let controller = store.controller
        store.setMode(.split)
        try await waitUntil { store.lineChanges != nil }
        controller.sync()
        try await waitUntil { !controller.reader.lineChanges.isEmpty }
        let before = controller.reader.lineChanges
        XCTAssertEqual(before.map(\.kind), [.modified])

        // Typed, not yet rendered: the comparison for the new text arrives first, however long that takes.
        store.renderDelay = 60
        controller.editor.insertText("X\n\n", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { store.lineChanges?.textVersion == store.textVersion }
        XCTAssertNotEqual(store.renderedTextVersion, store.textVersion, "the render is still pending")
        controller.sync()
        try await waitUntil { controller.editor.lineChanges.first?.kind == .added }
        XCTAssertEqual(controller.reader.lineChanges, before)

        store.renderNow()
        controller.sync()
        try await waitUntil { controller.reader.lineChanges.count == 2 }
        XCTAssertEqual(controller.reader.lineChanges.map(\.kind), [.added, .modified])
    }

    /// Logs are written all the time: they are not followed, and a long one opens as before.
    func testLogsAreNotFollowed() async throws {
        let lines = (0..<120_000).map { String(format: "%06d entry with some padding\r", $0) }
        var edited = lines
        edited[119_990] = "119990 edited in the shown part\r"
        let store = try await open(lines.joined(separator: "\n") + "\n", edited.joined(separator: "\n") + "\n", name: "app.log")
        await store.refreshLineChanges()
        XCTAssertNil(store.lineChanges)
        XCTAssertEqual(bench.changes.files, [])
        XCTAssertTrue(store.showsOnlyLogEnd)
        let first = try XCTUnwrap(Int((store.source as NSString).substring(to: 6)))
        XCTAssertEqual(TextLines(store.source).count, 120_000 - first)
    }

    /// Text typed before the first comparison has come back is still compared once typing pauses.
    func testTypingBeforeTheFirstComparisonIsMarked() async throws {
        let store = try await open("A\n\nB\n", "A\n\nB2\n")
        XCTAssertNil(store.lineChanges)
        store.editorDidChange("A\n\nB changed\n")
        try await waitUntil { store.lineChanges?.textVersion == store.textVersion }
        XCTAssertEqual(store.lineChanges?.changes, [LineChange(lines: 2..<3, old: 2..<3)])
    }

    /// Restoring an earlier version replaces the text, so it is compared again.
    func testRestoringAVersionIsComparedAgain() async throws {
        let store = try await open("A\n\nB\n", "A\n\nB changed\n")
        try await waitUntil { store.lineChanges != nil }
        store.restoreVersion("A\n\nB\n\nC\n")
        try await waitUntil { store.lineChanges?.textVersion == store.textVersion }
        XCTAssertEqual(store.lineChanges?.changes, [LineChange(lines: 4..<5, old: 4..<4)])
    }

    /// With the setting off nothing is asked, and nothing stays marked.
    func testSwitchedOffNothingIsCompared() async throws {
        let store = try await open("A\n", "B\n")
        try await waitUntil { store.lineChanges != nil }
        store.prefs.tracksChanges = false
        defer { store.prefs.tracksChanges = true }
        await bench.changes.refresh()
        try await waitUntil { store.lineChanges == nil }
        XCTAssertEqual(bench.changes.files, [])
    }

    /// Edits made while a comparison runs are compared once typing pauses, not as soon as it finishes.
    func testEditsDuringAComparisonWaitForTypingToPause() async throws {
        let store = try await open("A\n", "B\n")
        try await waitUntil { store.lineChanges != nil }
        store.lineChangesDelay = 30
        store.editorDidChange("C\n")
        let comparing = Task { await store.refreshLineChanges() }
        for _ in 0..<5 { await Task.yield() }
        store.editorDidChange("D\n") // typing goes on
        await comparing.value
        try await Task.sleep(nanoseconds: 600_000_000) // less than a pause that saves
        XCTAssertNotEqual(store.lineChanges?.textVersion, store.textVersion)
    }

    /// Drawing the margin lays out only the visible lines, even when one change covers the whole text.
    @MainActor
    func testDrawingAVeryLongChangeLaysOutOnlyWhatIsShown() throws {
        let editor = MDTextView.make()
        let text = String(repeating: "a line of text\n", count: 100_000)
        editor.string = text
        editor.lineChanges = [LineMark(kind: .added, range: NSRange(location: 0, length: (text as NSString).length))]
        let shown = NSRect(x: 0, y: 0, width: 600, height: 400)
        let bitmap = try XCTUnwrap(editor.bitmapImageRepForCachingDisplay(in: shown))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        editor.drawBackground(in: shown)
        NSGraphicsContext.restoreGraphicsState()
        XCTAssertLessThan(editor.layoutManager!.firstUnlaidCharacterIndex(), 100_000)
        let scale = CGFloat(bitmap.pixelsWide) / shown.width
        let bar = try XCTUnwrap(bitmap.colorAt(x: Int((editor.textContainerOrigin.x - 5) * scale), y: Int(200 * scale)))
        XCTAssertGreaterThan(bar.greenComponent, 0.5, "the bar is drawn down the visible lines")
        XCTAssertGreaterThan(bar.alphaComponent, 0.5)
    }
    /// When the first visible line comes right after a changed line, that line gets no bar.
    @MainActor
    func testALineRightAfterAChangeIsNotMarked() throws {
        let editor = MDTextView.make()
        editor.string = String(repeating: "a line of text\n", count: 50)
        editor.lineChanges = [LineMark(kind: .modified, range: NSRange(location: 0, length: 15))]
        let layout = try XCTUnwrap(editor.layoutManager)
        let second = layout.lineFragmentRect(forGlyphAt: 15, effectiveRange: nil)
        let top = editor.textContainerOrigin.y + second.minY + 1
        let shown = NSRect(x: 0, y: top, width: 600, height: second.height * 3)
        let bitmap = try XCTUnwrap(editor.bitmapImageRepForCachingDisplay(in: editor.bounds))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        editor.drawBackground(in: shown)
        NSGraphicsContext.restoreGraphicsState()
        // The bitmap context is not flipped, so rows count from the bottom.
        let scale = CGFloat(bitmap.pixelsWide) / editor.bounds.width
        let pixel = try XCTUnwrap(bitmap.colorAt(x: Int((editor.textContainerOrigin.x - 5) * scale), y: Int((editor.bounds.height - top - second.height / 2) * scale)))
        XCTAssertLessThan(pixel.alphaComponent, 0.1, "the unchanged second line has no bar")
    }
}

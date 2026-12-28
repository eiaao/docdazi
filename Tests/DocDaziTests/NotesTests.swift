import SwiftUI
import XCTest
@testable import DocDazi

/// Which lines a selection on the page is about, and the marks where remarks belong.
final class NotesOnPageTests: XCTestCase {
    private static let source = """
    ---
    title: A
    ---

    # Prices

    The green and the green again,
    over two lines.

    1. first thing
    2. second **bold** thing

    ```swift
    let a = 1
    let b = 2
    ```

    | Name | Price |
    | --- | ---: |
    | Tea | 30 |
    | Rice | |

    ## Later

    <table><tr><td>one</td></tr></table>

    """

    private func page(_ text: String, _ kind: DocumentKind = .markdown) throws -> PageLines {
        let renderer = MarkdownRenderer()
        return try XCTUnwrap(PageLines(kind.isMarkdown ? renderer.render(text) : renderer.render(file: text, kind: kind), kind))
    }

    private func range(_ words: String, _ page: PageLines, last: Bool = false) -> NSRange {
        (page.page.text.string as NSString).range(of: words, options: last ? .backwards : [])
    }

    private func check(_ words: String, _ lines: Range<Int>, _ quote: String? = nil, nth: Int = 0, last: Bool = false, on page: PageLines, line: UInt = #line) throws {
        let selection = range(words, page, last: last)
        let place = try XCTUnwrap(page.place(of: selection), words, line: line)
        XCTAssertEqual(place.start..<place.end, lines, words, line: line)
        XCTAssertEqual(place.quote, quote ?? words, line: line)
        XCTAssertEqual(place.nth, nth, line: line)
        // And back: the same words are marked, and a number stands beside them.
        let note = Self.note(1, place)
        let found = FoundNote(standing: .same, start: place.start, end: place.end, quoted: true, was: "", now: "")
        let drawn = PageNotes([note], [1: found], on: page.page, page.kind)
        XCTAssertEqual(drawn.pins.count, 1, line: line)
        if place.cell == nil {
            XCTAssertEqual(drawn.words.first?.location, selection.location, words, line: line)
            XCTAssertEqual(drawn.words.last.map(NSMaxRange), NSMaxRange(selection), words, line: line)
        } else {
            XCTAssertEqual(drawn.cells.count, 1, line: line)
            XCTAssertTrue(NSIntersectionRange(drawn.cells[0], selection).length == selection.length, line: line)
        }
    }

    static func note(_ id: Int, _ place: NotePlace, _ state: Note.State = .draft, batch: String? = nil, at: Int = 0) -> Note {
        Note(id: id, file: "/w/a.md", place: place, base: "", secret: false, messages: [.init(ai: false, text: "x", at: 0, event: nil)], state: state, was: nil, round: 1,
             to: batch == nil ? nil : "s", toName: "Claude", batch: batch, at: at)
    }

    func testASelectionIsAboutItsLines() throws {
        let page = try page(Self.source)
        try check("title", 1..<2, on: page)
        try check("Prices", 4..<5, on: page)
        try check("the green", 6..<8, on: page)
        try check("green", 6..<8, nth: 1, last: true, on: page)
        try check("second bold", 10..<11, on: page)
        try check("let b", 14..<15, on: page)
        try check("one", 24..<25, on: page)
        XCTAssertEqual(page.place(of: range("one", page))?.heading, "Later")
        // Across items, without the numbers in front of them.
        let both = NSUnionRange(range("first", page), range("bold thing", page))
        let place = try XCTUnwrap(page.place(of: both))
        XCTAssertEqual([place.quote, "\(place.start) \(place.end)"], ["first thing\nsecond bold thing", "9 11"])
        XCTAssertNil(page.place(of: NSRange(location: range("Prices", page).location + 6, length: 1)), "a line end is nothing to write about")
    }

    func testACellIsItsRowAndColumn() throws {
        let markdown = try page(Self.source)
        try check("30", 19..<20, on: markdown)
        XCTAssertEqual(markdown.place(of: range("30", markdown))?.cell, .init(column: 1, name: "Price", row: "Tea"))
        try check("Name", 17..<18, on: markdown)
        let empty = try XCTUnwrap(markdown.place(ofCellAt: NSMaxRange(range("Rice", markdown)) + 1))
        XCTAssertEqual([empty.quote, "\(empty.start)", empty.cell?.name], ["", "20", "Price"])
        // Several cells are a passage.
        let row = try XCTUnwrap(markdown.place(of: NSUnionRange(range("Tea", markdown), range("30", markdown))))
        XCTAssertEqual([row.quote, "\(row.start) \(row.end)", "\(row.cell == nil)"], ["Tea\n30", "19 20", "true"])
        XCTAssertNil(markdown.place(ofCellAt: range("one", markdown).location), "a table written in HTML")

        // A row of a CSV file may take several lines.
        let csv = try page("Name,Text\nA,\"two\nlines\"\nB,last\n", .table(separator: ","))
        XCTAssertEqual(csv.place(of: range("two", csv)).map { [$0.start, $0.end] }, [1, 3])
        try check("last", 3..<4, on: csv)
        XCTAssertEqual(csv.place(of: range("last", csv))?.cell, .init(column: 1, name: "Text", row: "B"))
    }

    func testLinesOfCodeAndTheSource() throws {
        let code = "let a = 1\n\nlet b = 1\nlet c = 1\n"
        let page = try page(code, .code(language: "swift"))
        try check("let b = 1\nlet", 2..<4, on: page)
        try check("1", 3..<4, last: true, on: page)
        try check("one", 1..<2, on: try self.page("zero\none\n", .text))
        XCTAssertNil(PageLines(MarkdownRenderer().render(file: #"{"a":""# + String(repeating: "x", count: 300) + #""}"#, kind: .code(language: "json")), .code(language: "json")), "laid out anew it has other lines")

        let text = "a b a\r\nb a\r\n"
        let place = try XCTUnwrap(PageLines.place(of: NSRange(location: 4, length: 4), inSource: text, []))
        XCTAssertEqual([place.quote, "\(place.start) \(place.end) \(place.nth)"], ["a\nb", "0 2 0"])
        XCTAssertEqual(PageLines.place(of: NSRange(location: 4, length: 1), inSource: text, [])?.nth, 1)
        XCTAssertEqual(PageLines.place(of: NSRange(location: 0, length: 7), inSource: text, []).map { $0.end }, 1, "its line end is not the next line")
    }

    func testWhatIsNotThereHasNoMark() throws {
        let page = try page(Self.source)
        let place = NotePlace(start: 6, end: 8, quote: "coffee")
        func drawn(_ standing: FoundNote.Standing) -> PageNotes {
            PageNotes([Self.note(1, place)], [1: FoundNote(standing: standing, start: 6, end: 8, quoted: false, was: "", now: "")], on: page.page, .markdown)
        }
        XCTAssertEqual(drawn(.changed).words, [])
        XCTAssertEqual(drawn(.changed).pins.count, 1, "its lines are known")
        for standing in [FoundNote.Standing.gone, .lost] { XCTAssertEqual(drawn(standing), PageNotes(), "\(standing)") }
    }
}

/// What is said of remarks that were handed on.
final class NoteProgressTests: XCTestCase {
    private func progress(_ states: [Note.State], _ presence: AISession.Presence?, rest: Int = 0, untaken: Bool = false, now: Int) -> NoteProgress.Kind? {
        let notes = states.enumerated().map { NotesOnPageTests.note($0.offset + 1, NotePlace(start: 0, end: 1, quote: ""), $0.element, batch: "b", at: 1_000) }
        let sessions = presence.map { [AISession(key: "s", name: "Claude", cwd: "/w", presence: $0, at: rest, since: 0)] } ?? []
        return NoteProgress(notes, sessions, untaken: untaken ? ["b"] : [], now: now)?.kind
    }

    func testReceivedIsOnlyWhatTheAISaid() {
        XCTAssertNil(progress([.replied, .draft], .waiting, now: 2_000))
        XCTAssertEqual(progress([.sent], .waiting, untaken: true, now: 2_000), .sending)
        XCTAssertEqual(progress([.sent], .waiting, untaken: true, now: 32_000), .missed)
        XCTAssertEqual(progress([.sent], .busy, untaken: true, now: 900_000), .queued)
        XCTAssertEqual(progress([.sent], .away, untaken: true, now: 2_000), .missed)
        XCTAssertEqual(progress([.sent], nil, untaken: true, now: 2_000), .missed)
        XCTAssertEqual(progress([.sent], .unknown, now: 2_000), .looking)
        // Taken is not received.
        XCTAssertEqual(progress([.sent], .busy, now: 2_000), .taken)
        XCTAssertEqual(progress([.sent], .busy, now: 182_000), .unconfirmed)
        XCTAssertEqual(progress([.sent], .away, now: 2_000), .unconfirmed)
        XCTAssertEqual(progress([.got, .replied], .busy, now: 2_000), .working)
        XCTAssertEqual(progress([.got], .busy, now: 602_000), .quiet)
        XCTAssertEqual(progress([.got], .away, now: 2_000), .stopped)
        XCTAssertEqual(progress([.got], .waiting, rest: 5_000, now: 6_000), .working, "just come to rest")
        XCTAssertEqual(progress([.got], .waiting, rest: 5_000, now: 16_000), .stopped)
    }

    @MainActor
    func testWhoGetsThem() {
        func session(_ key: String, _ cwd: String, _ presence: AISession.Presence = .waiting) -> AISession { AISession(key: key, name: key, cwd: cwd, presence: presence, at: 0, since: 0) }
        let here = session("a", "/w/sub"), other = session("b", "/w"), far = session("c", "/work")
        XCTAssertEqual(Notes.target([here], chosen: nil, folder: "/w"), here)
        XCTAssertNil(Notes.target([far], chosen: nil, folder: "/w"), "the only one works somewhere else")
        XCTAssertNil(Notes.target([here, other], chosen: nil, folder: "/w"), "the user chooses")
        XCTAssertEqual(Notes.target([here, other], chosen: "b", folder: "/w"), other)
        XCTAssertEqual(Notes.target([here, session("b", "/w", .away)], chosen: "b", folder: "/w"), here)
    }
}

/// Writing remarks in a window and handing them on, over the real helper and its command line.
@MainActor
final class NotesTests: XCTestCase {
    private var folder: SeenFolder!
    private var shared: SeenHelper!
    private var bench: Workbench!
    private var window: NSWindow?
    private var started: [Process] = []
    private var notes: Notes { bench.notes }
    private var store: ReaderStore { bench.focusedStore }
    private var reader: MDTextView { store.controller.reader }
    private var data: URL { folder.root.appendingPathComponent("data") }
    private var file: URL { folder.work.appendingPathComponent("plan.md") }

    private static let text = "# Plan\n\nThe tea is cheap.\n\n| Name | Price |\n| --- | ---: |\n| Tea | 331 |\n| Rice | 55 |\n"

    override func setUp() async throws {
        folder = try SeenFolder()
        Notes.board = NSPasteboard(name: NSPasteboard.Name("DocDazi-tests-\(UUID().uuidString)"))
        shared = SeenHelper.shared
        SeenHelper.shared = folder.helper
        folder.helper.tell = DocumentRouter.heard
        try folder.write(Self.text, to: "plan.md")
        bench = Workbench.fresh(on: folder.work)
        DocumentRouter.shared.register(bench)
        bench.open(file)
        await notes.refresh()
    }

    override func tearDown() async throws {
        for process in started where process.isRunning { process.terminate(); process.waitUntilExit() }
        notes.compose?.close()
        window?.close()
        bench.switchFolder(to: nil)
        DocumentRouter.shared.unregister(bench)
        Notes.board.releaseGlobally()
        Notes.board = .general
        folder.remove()
        SeenHelper.shared = shared
        AppPreferences.shared.clearRecentFolders()
    }

    private func show() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = store.controller.container
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderBack(nil)
        self.window = window
        settle()
    }

    private func settle() {
        store.controller.sync()
        store.controller.container.layoutSubtreeIfNeeded()
        reader.layoutManager?.ensureLayout(for: reader.textContainer!)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        store.controller.sync()
    }

    private func select(_ words: String) { reader.setSelectedRange((reader.string as NSString).range(of: words)) }

    @discardableResult
    private func write(_ words: String, on what: String) async throws -> Note {
        store.controller.sync()
        select(what)
        let target = try XCTUnwrap(store.controller.noteTarget)
        await notes.write(on: store, target)
        XCTAssertNotNil(notes.book.draft)
        notes.type(words)
        await notes.add()
        return try XCTUnwrap(notes.book.notes.last)
    }

    private func run(_ arguments: String...) throws -> (process: Process, said: Pipe) {
        let process = Process(), said = Pipe()
        process.executableURL = SeenHelper.bundled
        process.arguments = arguments
        process.currentDirectoryURL = folder.work
        // No others: who runs the tests may be an AI itself, whose own would tell something about the caller.
        process.environment = ["DOCDAZI_DATA": data.path, "HOME": folder.root.path, "PATH": "/usr/bin:/bin"]
        process.standardOutput = said
        process.standardError = said
        try process.run()
        started.append(process)
        return (process, said)
    }

    private func answer(_ run: (process: Process, said: Pipe)) async throws -> String {
        try await waitUntil { !run.process.isRunning }
        // Reading would wait for as long as it runs.
        if run.process.isRunning { run.process.terminate() }
        return String(decoding: run.said.fileHandleForReading.availableData, as: UTF8.self)
    }

    /// Who never wrote a remark, has no AI and no changes meets nothing new.
    func testNothingShowsWithoutAnAI() async throws {
        show()
        XCTAssertFalse(notes.isEngaged)
        XCTAssertFalse(notes.any)
        XCTAssertNil(reader.onCell)
        select("tea")
        reader.onSelected?(NSPoint(x: 100, y: 100))
        XCTAssertFalse(reader.subviews.contains { $0 is NSButton })
        XCTAssertNotNil(reader.onWriteNote, "the menu has it")

        try await write("cheaper", on: "tea")
        select("cheap")
        reader.onSelected?(NSPoint(x: 100, y: 100))
        XCTAssertTrue(reader.subviews.contains { $0 is NSButton && !($0 is NotePin) })
        XCTAssertNotNil(reader.onCell)
        reader.onSelected?(nil)
        XCTAssertFalse(reader.subviews.contains { $0 is NSButton && !($0 is NotePin) })
    }

    func testWordsAreKeptWhileTheyAreWritten() async throws {
        show()
        select("tea")
        await notes.write()
        XCTAssertNotNil(notes.compose)
        notes.type("half a sen")
        // Something else is new meanwhile: older words do not come back.
        await notes.refresh()
        XCTAssertEqual(notes.book.draft?.words, "half a sen")
        notes.compose?.close()
        XCTAssertNil(notes.compose)
        await SeenHelper.shared.noted()
        await notes.refresh()
        XCTAssertEqual(notes.book.draft?.words, "half a sen", "closing keeps them")
        XCTAssertTrue(notes.any)

        // Another place waits until this one is done.
        select("Rice")
        await notes.write()
        XCTAssertEqual(notes.book.draft?.place.quote, "tea")
        XCTAssertNotNil(bench.notice)
        await notes.drop()
        XCTAssertNil(notes.book.draft)
        XCTAssertNil(notes.compose)

        // Closed without a word nothing is left.
        await notes.write()
        XCTAssertEqual(notes.book.draft?.place.cell?.row, "Rice")
        notes.compose?.close()
        try await waitUntil { self.notes.book.draft == nil }
        await notes.refresh()
        XCTAssertNil(notes.book.draft)
    }

    /// A look at the remarks that began before the words were kept may be read only after: a long book takes a while.
    func testALateLookDoesNotPutOlderWordsBack() async throws {
        show()
        let helper = SeenHelper.shared
        for place in ["tea", "cheap", "Plan"] { try await write(String(repeating: "long words ", count: 200_000), on: place) }
        select("Rice")
        await notes.write()
        for round in 1...5 {
            notes.type("half \(round)")
            notes.keep()
            await helper.noted()
            await notes.refresh()
            let look = Task { await notes.refresh() }
            // It has been asked for by now, and not been read.
            try await Task.sleep(nanoseconds: 3_000_000)
            notes.type("half \(round) a thought")
            notes.keep()
            await look.value
            XCTAssertEqual(notes.book.draft?.words, "half \(round) a thought")
        }
    }

    /// It is where its words are after others and the user went on writing, and nowhere when that cannot be told.
    func testItFollowsItsText() async throws {
        show()
        let first = try await write("say how cheap", on: "tea")
        let cell = try await write("really?", on: "331")
        XCTAssertEqual(cell.place.cell, .init(column: 1, name: "Price", row: "Tea"))
        try await waitUntil { self.reader.pageNotes.pins.count == 2 }
        XCTAssertEqual(reader.pageNotes.words.map { (self.reader.string as NSString).substring(with: $0) }, ["tea"])
        XCTAssertEqual(reader.subviews.compactMap { ($0 as? NotePin)?.id }.sorted(), [first.id, cell.id])

        store.editorDidChange("New line\n\n" + Self.text.replacingOccurrences(of: "331", with: "313"))
        try await waitUntil { if case .found(let found) = self.notes.whereabouts(of: cell) { found.standing == .changed } else { false } }
        guard case .found(let found) = notes.whereabouts(of: cell) else { return XCTFail() }
        XCTAssertEqual([found.was, found.now, "\(found.start)"], ["331", "313", "8"])
        XCTAssertTrue(store.save())

        // Another program writes all of it anew.
        try folder.write((1...40).map { "Something else \($0)\n" }.joined(), to: "plan.md")
        try await waitUntil { if case .found(let found) = self.notes.whereabouts(of: cell) { found.standing == .lost } else { false } }
        settle()
        try await waitUntil { self.reader.pageNotes.pins.map(\.id) == [first.id] }
        XCTAssertEqual(reader.pageNotes.words, [], "other words stand there")

        // The file is gone while no tab has it.
        bench.close(store)
        try FileManager.default.removeItem(at: file)
        await notes.locate()
        XCTAssertEqual(notes.whereabouts(of: first), .missing)
    }

    func testSolvedAndDeletedCanBeTakenBack() async throws {
        let note = try await write("cheaper", on: "tea")
        await notes.edit(note.id, "much cheaper")
        XCTAssertEqual(notes.mine[0].messages.map(\.text), ["much cheaper"])
        await notes.copy()
        await notes.solve(note.id)
        XCTAssertEqual([notes.count, notes.mine.count], [0, 1])
        bench.notice?.action?.run()
        try await waitUntil { self.notes.count == 1 }
        let whole = notes.mine[0]
        await notes.remove(note.id)
        XCTAssertTrue(notes.mine.isEmpty)
        bench.notice?.action?.run()
        try await waitUntil { self.notes.count == 1 }
        XCTAssertEqual(notes.mine, [whole])
    }

    /// Without an AI that waits they go to the clipboard; what was typed is in the file by then.
    func testTheyAreCopied() async throws {
        store.editorDidChange(Self.text + "\nmore\n")
        store.renderNow()
        try await write("cheaper", on: "tea")
        try await write("in euros", on: "331")
        await notes.send()
        let text = try XCTUnwrap(Notes.board.string(forType: .string))
        XCTAssertTrue(text.contains("cheaper") && text.contains("in euros") && text.contains("plan.md"), text)
        XCTAssertFalse(store.isDirty)
        XCTAssertEqual(notes.mine.map(\.state), [.copied, .copied])
        XCTAssertTrue(notes.isOpen)
    }

    /// From the remark to the answer: to an AI that waits, which the command line stands for.
    func testAnAITakesThem() async throws {
        let waits = try run("wait")
        try await waitUntil({ self.notes.target?.presence == .waiting }, "it waits")
        try await write("cheaper", on: "tea")
        try await write("in euros", on: "331")
        await notes.send()
        let said = try await answer(waits)
        XCTAssertTrue(said.contains(#""user_comment":"cheaper""#), said)
        try await waitUntil { self.notes.progress?.kind == .taken }
        XCTAssertEqual(notes.mine.map(\.state), [.sent, .sent], "taken is not received")
        // Nothing goes out twice while it is under way.
        await notes.send()
        XCTAssertEqual(Set(notes.mine.compactMap(\.batch)).count, 1)

        let ids = notes.mine.map { String($0.id) }
        _ = try await answer(run("comments", "--got", ids[0], ids[1]))
        try await waitUntil { self.notes.progress?.kind == .working }
        try folder.write(Self.text.replacingOccurrences(of: "331", with: "€313"), to: "plan.md")
        for id in ids { for _ in 0..<2 { _ = try await answer(run("reply", id, "done <b>now</b> %@")) } }
        try await waitUntil { self.notes.answered == 2 }
        XCTAssertEqual(notes.mine[1].messages.map(\.text), ["in euros", "done <b>now</b> %@"], "said twice it counts once")
        try await waitUntil { if case .found(let found) = self.notes.whereabouts(of: self.notes.mine[1]) { found.now == "€313" } else { false } }
        await notes.askAgain(notes.mine[1].id, "no, dollars")
        XCTAssertEqual(notes.drafts.map(\.id), [notes.mine[1].id])
    }

    /// `docdazi open` puts the file in the window of its folder; who works in it stays where they are.
    func testAnAIOpensAFile() async throws {
        try folder.write("# Other\n", to: "sub/Other.md")
        let inside = try await answer(run("open", "sub/Other.md"))
        XCTAssertTrue(inside.contains("Other.md"), inside)
        XCTAssertEqual(store.title, "Other")
        try folder.write("# Third\n", to: "third.md")
        notes.openForAI(folder.work.appendingPathComponent("third.md"), inFront: true)
        XCTAssertEqual(store.title, "Other", "it is behind")
        XCTAssertEqual(bench.allStores.map(\.title), ["plan", "Other", "third"])
        bench.notice?.action?.run()
        XCTAssertEqual(store.title, "third")
        // In another case it is the same file.
        _ = try await answer(run("open", "SUB/other.md"))
        XCTAssertEqual(bench.allStores.count, 3)
        let outside = try await answer(run("open", "../data"))
        XCTAssertFalse(outside.contains("Opened"), outside)
        XCTAssertEqual(bench.allStores.count, 3)
    }

    /// A key file: the lines, and none of its text.
    func testAFileWithKeys() async throws {
        let keys = try folder.write("A=1\nTOKEN=hush\n", to: ".env")
        bench.open(keys)
        let note = try await write("rotate it", on: "hush")
        XCTAssertTrue(note.secret)
        XCTAssertEqual([note.place.quote, "\(note.place.start)"], ["", "1"])
        await notes.copy()
        XCTAssertFalse(try XCTUnwrap(Notes.board.string(forType: .string)).contains("hush"))
        for file in try FileManager.default.subpathsOfDirectory(atPath: data.appendingPathComponent("inbox").path) {
            let url = data.appendingPathComponent("inbox/\(file)")
            if let kept = try? Data(contentsOf: url) { XCTAssertNil(kept.range(of: Data("hush".utf8)), file) }
        }
    }

    // MARK: Real events

    private func click(_ point: NSPoint, to end: NSPoint? = nil, in view: NSView) throws {
        let window = try XCTUnwrap(self.window)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        if let end { NSApp.postEvent(try event(.leftMouseDragged, end), atStart: false) }
        NSApp.postEvent(try event(.leftMouseUp, end ?? point), atStart: false)
        window.sendEvent(try event(.leftMouseDown, point))
        while NSApp.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantPast, inMode: .default, dequeue: true) != nil {}
    }

    private func middle(of words: String) -> NSPoint {
        let area = reader.shown(of: (reader.string as NSString).range(of: words))
        return NSPoint(x: area.midX, y: area.midY)
    }

    func testCellsNumbersAndSelectionsAreClicked() async throws {
        show()
        try click(middle(of: "331"), in: reader)
        XCTAssertFalse(NSApp.windows.contains { $0.isVisible && $0.className.contains("Popover") }, "nothing for who has no AI")
        let note = try await write("cheaper", on: "tea")
        try await waitUntil { self.reader.pageNotes.pins.count == 1 }
        settle()
        notes.isOpen = false
        // The window it was written in takes a moment to go, and takes the clicks until then.
        try await Task.sleep(for: .seconds(0.6))
        let pin = try XCTUnwrap(reader.subviews.compactMap { $0 as? NotePin }.first)
        XCTAssertEqual(pin.frame.midY, middle(of: "tea").y, accuracy: 14)
        try click(NSPoint(x: pin.bounds.midX, y: pin.bounds.midY), in: pin)
        XCTAssertEqual([notes.isOpen ? 1 : 0, notes.current], [1, note.id])

        try click(middle(of: "331"), in: reader)
        XCTAssertTrue(NSApp.windows.contains { $0.isVisible && $0.className.contains("Popover") }, "the way to write about a cell")

        let from = reader.shown(of: (reader.string as NSString).range(of: "The tea is cheap"))
        try click(NSPoint(x: from.minX + 1, y: from.midY), to: NSPoint(x: from.maxX - 1, y: from.midY), in: reader)
        XCTAssertGreaterThan(reader.selectedRange().length, 10)
        let offer = try XCTUnwrap(reader.subviews.compactMap { $0 as? NSButton }.first { !($0 is NotePin) })
        offer.performClick(nil)
        try await waitUntil { self.notes.compose != nil }
        XCTAssertTrue(notes.book.draft?.place.quote.contains("tea is cheap") == true)
    }

    func testKeysInTheField() async throws {
        var typed = "", added = 0, left = 0
        let view = NSHostingView(rootView: NoteField(words: "", placeholder: "?", label: "Note", onType: { typed = $0 }, onAdd: { added += 1 }, onEscape: { left += 1 }))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 90), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        window.orderBack(nil)
        func find(_ view: NSView) -> NoteField.Field? { view as? NoteField.Field ?? view.subviews.lazy.compactMap(find).first }
        try await waitUntil { find(view).map { window.firstResponder === $0 } ?? false }
        let field = try XCTUnwrap(find(view))
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                       characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            if !window.performKeyEquivalent(with: event) { field.keyDown(with: event) }
        }
        try key("a", 0)
        try key("\r", 36)
        XCTAssertEqual(typed, "a\n")
        try key("\r", 36, .command)
        XCTAssertEqual([added, left], [1, 0])
        try key("\u{1B}", 53)
        XCTAssertEqual([added, left], [1, 1])
        XCTAssertEqual(field.string, "a\n")
    }

    /// The last words are kept before the app is gone, and there when it opens again.
    func testQuittingKeepsTheDraft() async throws {
        let helper = SeenHelper(program: SeenHelper.bundled, data: folder.root.appendingPathComponent("own"))
        try await helper.beginNote(file.path, Self.text, NotePlace(start: 2, end: 3, quote: "tea"))
        _ = helper.keepDraft("the last words")
        helper.finish()
        let again = SeenHelper(program: SeenHelper.bundled, data: folder.root.appendingPathComponent("own"))
        defer { again.finish() }
        let book = try await again.notes(lang: "en")
        XCTAssertEqual(book.draft?.words, "the last words")
    }
}

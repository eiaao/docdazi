import XCTest
@testable import DocDazi

/// The earlier text shown on the reading page has room there, and is no part of its text.
@MainActor
final class EarlierTextTests: XCTestCase {
    private var folder: SeenFolder!
    private var bench: Workbench!
    private var reader: MDTextView { bench.focusedStore.controller.reader }

    override func setUpWithError() throws { folder = try SeenFolder() }
    override func tearDown() async throws {
        bench?.switchFolder(to: nil)
        folder?.remove()
        AppPreferences.shared.clearRecentFolders()
    }

    private static let before = """
    First words here.

    | Name | Price |
    | --- | ---: |
    | Tea | 30 |
    | Milk | 8 |
    | Rice | 55 |

    - [ ] Write it down
    - [ ] Tell oldword everybody

    The quick brown fox.

    ```swift
    let greeting = "Hello"
    let name = "x"
    ```

    WENTAWAY entirely.

    Stays.

    LASTONE goes.

    """
    private static let after = """
    First text here.

    | Name | Price |
    | --- | ---: |
    | Tea | 36 |
    | Rice | 55 |

    - [ ] Write it down
    - [ ] Tell everybody

    The quick red fox.

    ```swift
    let greeting = "Welcome"
    let name = "x"
    ```

    Stays.

    """

    /// The page as a window shows it, with the marks of what changed since it said `seen`.
    private func open(_ seen: String, _ current: String, name: String = "note.md", height: CGFloat = 4000) async throws -> ReaderStore {
        let file = try folder.write(seen, to: name)
        bench = Workbench.fresh(on: folder.work)
        await bench.changes.refresh()
        try folder.write(current, to: name)
        await bench.changes.refresh()
        bench.open(file)
        let store = bench.focusedStore
        store.lineChangesDelay = 0.05
        store.setMode(.read)
        store.controller.container.frame.size = NSSize(width: 800, height: height)
        store.controller.container.layoutSubtreeIfNeeded()
        try await waitUntil { store.lineChanges != nil }
        store.controller.sync()
        try await waitUntil { !self.reader.pageChanges.groups.isEmpty }
        settle(store)
        return store
    }

    private func showAll(_ store: ReaderStore) {
        if !store.showsOriginals { store.toggleOriginals() }
        settle(store)
    }
    private func settle(_ store: ReaderStore) {
        store.controller.sync()
        store.controller.container.layoutSubtreeIfNeeded()
        reader.layoutManager!.ensureLayout(for: reader.textContainer!)
        reader.showEarlier()
    }

    private var shown: [EarlierView] { reader.subviews.compactMap { $0 as? EarlierView } }

    /// Where the letters of each line are.
    private func lines() -> [NSRect] {
        let layout = reader.layoutManager!, origin = reader.textContainerOrigin, text = reader.string as NSString
        var found: [NSRect] = []
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, container, glyphs, _ in
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            guard !text.substring(with: characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let glyph = layout.glyphIndexForCharacter(at: characters.location)
            let place = layout.location(forGlyphAt: glyph), rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            // From the height of an x to the baseline: what is surely ink.
            found.append(NSRect(x: rect.minX + origin.x, y: rect.minY + place.y + origin.y - 6, width: rect.width, height: 6))
        }
        return found
    }

    private func checkRoom(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let views = shown
        XCTAssertEqual(views.count, reader.earlier.count, message, file: file, line: line)
        let lines = lines()
        for view in views {
            XCTAssertGreaterThan(view.frame.height, 10, message, file: file, line: line)
            XCTAssertGreaterThanOrEqual(view.frame.minY, 0, message, file: file, line: line)
            for text in lines where text.intersects(view.frame) {
                XCTFail("\(message): \(view.accessibilityValue() ?? "") at \(view.frame) is over the text at \(text)", file: file, line: line)
            }
            for other in views where other !== view && other.frame.insetBy(dx: 1, dy: 1).intersects(view.frame.insetBy(dx: 1, dy: 1)) {
                XCTFail("\(message): \(other.frame) is over \(view.frame)", file: file, line: line)
            }
        }
        XCTAssertLessThanOrEqual(views.map(\.frame.maxY).max() ?? 0, reader.frame.height, message, file: file, line: line)
    }

    /// All that works on the text of the page finds the same with and without the earlier text shown.
    func testItIsNoPartOfThePage() async throws {
        let store = try await open(Self.before, Self.after)
        let page = NSAttributedString(attributedString: reader.textStorage!)
        func state() -> [String] {
            let storage = reader.textStorage!, all = NSRange(location: 0, length: storage.length)
            var tasks: [Int] = [], codes: [String] = []
            storage.enumerateAttribute(.mdTask, in: all) { value, _, _ in if let value = value as? Int { tasks.append(value) } }
            storage.enumerateAttribute(.mdBlocks, in: all) { value, _, _ in codes += (value as? MDBlockStack)?.items.compactMap(\.code) ?? [] }
            let board = NSPasteboard(name: .init("docdazi-test-\(UUID().uuidString)"))
            defer { board.releaseGlobally() }
            reader.setSelectedRange(all)
            XCTAssertTrue(reader.writeSelection(to: board, types: reader.writablePasteboardTypes))
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            let document = store.rendered
            let offsets = stride(from: 0, to: storage.length, by: 7).map { "\(document.sourceOffset(forRendered: $0)) \(document.renderedOffset(forSource: $0))" }
            return [reader.string, board.string(forType: .string) ?? "", "\(tasks)", codes.joined(), offsets.joined(separator: ","), store.source]
        }
        let plain = state()
        let height = reader.layoutManager!.usedRect(for: reader.textContainer!).height
        showAll(store)
        XCTAssertGreaterThan(reader.layoutManager!.usedRect(for: reader.textContainer!).height, height + 100, "it is there")
        XCTAssertEqual(state(), plain)
        XCTAssertTrue(reader.textStorage!.isEqual(to: page), "nor any of its attributes")
        for word in ["WENTAWAY", "LASTONE", "Milk", "brown", "oldword", "Hello"] {
            XCTAssertTrue(shown.contains { $0.accessibilityValue().map { "\($0)".contains(word) } == true }, "\(word) is shown")
            XCTAssertFalse(reader.string.contains(word), "\(word) is not found")
        }
        // A task is ticked where it is in the file.
        let second = (store.source as NSString).range(of: "[ ] Tell").location
        XCTAssertTrue(plain[2].contains("\(second)"))
        store.toggleTask(at: second)
        XCTAssertEqual(store.source, Self.after.replacingOccurrences(of: "[ ] Tell", with: "[x] Tell"))
    }

    /// Above the first paragraph, in cells, between rows and lists, above boxes and after the end.
    func testItHasRoomOfItsOwn() async throws {
        let store = try await open(Self.before, Self.after)
        checkRoom("lines to open")
        XCTAssertEqual(shown.count, 3, "a row, a paragraph and the end")
        showAll(store)
        checkRoom("all opened")
        // In reading order, each right above what it is about.
        let order = shown.sorted { $0.frame.minY < $1.frame.minY }.map { "\($0.accessibilityValue() ?? "")" }
        let words = ["First words", "30", "Milk", "Tell oldword", "brown", "Hello", "WENTAWAY", "LASTONE"]
        let found = words.compactMap { word in order.firstIndex { $0.contains(word) } }
        XCTAssertEqual(found.count, words.count)
        XCTAssertEqual(found, found.sorted())

        // Narrower, larger: it is measured again.
        store.controller.container.frame.size.width = 420
        settle(store)
        checkRoom("narrow")
        store.toggleOriginals()
        settle(store)
        checkRoom("closed again")
        XCTAssertEqual(shown.count, 3)
    }

    func testItHasRoomInCode() async throws {
        let code = (1...40).map { "let value\($0) = \($0)" }
        var changed = code
        changed[0] = "let first = 1"
        changed.remove(at: 10)
        changed.removeLast(2)
        let store = try await open(code.joined(separator: "\n") + "\n", changed.joined(separator: "\n") + "\n", name: "a.swift")
        showAll(store)
        checkRoom("code")
        XCTAssertEqual(shown.count, 3)
        XCTAssertTrue(shown.contains { "\($0.accessibilityValue() ?? "")" == "let value39 = 39\nlet value40 = 40" })
    }

    func testItHasRoomInTableFiles() async throws {
        let store = try await open("a,b\n1,2\n3,4\n5,6\n", "a,b\n1,22\n5,6\n", name: "t.csv")
        showAll(store)
        checkRoom("CSV")
        XCTAssertEqual(shown.count, 2)
    }

    /// Formulas and diagrams as they are written, without what marks them as such.
    func testFormulasAndDiagramsComeWhole() async throws {
        let store = try await open("A\n\n$$E = mc^2$$\n\n```mermaid\ngraph LR\nA-->B\n```\n", "A\n\n$$E = mc^3$$\n\n```mermaid\ngraph LR\nA-->C\n```\n")
        showAll(store)
        XCTAssertEqual(reader.earlier.map(\.text.string), ["E = mc^2", "graph LR\nA-->B"])
        checkRoom("whole blocks")
    }

    /// One place opens and closes by its line and by Return; its button opens the others with it.
    func testOnePlaceAtATime() async throws {
        let store = try await open(Self.before, Self.after)
        // The one after the end of the text.
        let line = try XCTUnwrap(reader.earlier.last { $0.title != nil && $0.place == .above(reader.textStorage!.length) })
        XCTAssertFalse(line.isOpen)
        line.onToggle()
        settle(store)
        XCTAssertEqual(reader.earlier.filter(\.isOpen).map(\.key), [line.key])
        checkRoom("one")
        reader.earlier.first { $0.key == line.key }?.onToggle()
        settle(store)
        XCTAssertEqual(reader.earlier.filter(\.isOpen).count, 0)

        store.goToChange(0)
        store.controller.sync()
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                 characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        reader.keyDown(with: key)
        settle(store)
        XCTAssertEqual(reader.earlier.filter(\.isOpen).map(\.places), [[0]])
        reader.keyDown(with: key)
        settle(store)
        XCTAssertEqual(reader.earlier.filter(\.isOpen).count, 0)

        // All of them, and then one less.
        showAll(store)
        reader.earlier.first { $0.key == line.key }?.onToggle()
        settle(store)
        XCTAssertFalse(store.showsOriginals)
        XCTAssertFalse(store.isOpen(line.key))
        XCTAssertEqual(reader.earlier.filter { !$0.isOpen }.map(\.key), [line.key])
    }

    /// What is being read stays where it is on the screen when something opens above it.
    func testWhatIsReadStaysInPlace() async throws {
        let rest = (1...200).map { "Paragraph \($0) says little.\n" }.joined(separator: "\n")
        let store = try await open("Old one\n\nOld two\n\n" + rest, "New one\n\nNew two\n\n" + rest, height: 500)
        let at = (reader.string as NSString).range(of: "Paragraph 90 ")
        reader.scrollCharacterToTop(at.location, offset: 0)
        let before = reader.area(of: at).minY - reader.visibleRect.minY
        XCTAssertGreaterThan(reader.visibleRect.minY, 500)
        showAll(store)
        XCTAssertEqual(reader.area(of: at).minY - reader.visibleRect.minY, before, accuracy: 1)
        store.toggleOriginals()
        settle(store)
        XCTAssertEqual(reader.area(of: at).minY - reader.visibleRect.minY, before, accuracy: 1)
    }

    /// Nothing of it stays when the file was looked at, or when another one is shown.
    func testItGoesWithTheChanges() async throws {
        let store = try await open(Self.before, Self.after)
        let height = reader.layoutManager!.usedRect(for: reader.textContainer!).height
        showAll(store)
        XCTAssertGreaterThan(shown.count, 5)
        await bench.changes.see(store)
        try await waitUntil { store.lineChanges == nil }
        settle(store)
        XCTAssertEqual(shown.count, 0)
        XCTAssertEqual(reader.mdLayoutManager?.rooms.count, 0)
        XCTAssertLessThan(reader.layoutManager!.usedRect(for: reader.textContainer!).height, height)
        XCTAssertFalse(store.showsOriginals, "the next change starts closed")
    }
}

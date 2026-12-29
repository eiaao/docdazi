import XCTest
import os
@testable import DocDazi

/// What other programs changed goes back, and each step can be taken back: over real files, the real helper and a real window.
@MainActor
final class TakeBackTests: XCTestCase {
    private var folder: SeenFolder!
    private var bench: Workbench!
    private var window: NSWindow!
    private var trashed: [URL] = []
    private var store: ReaderStore { bench.focusedStore }
    private var changes: Changes { bench.changes }
    private var reader: MDTextView { store.controller.reader }
    private var editor: MDTextView { store.controller.editor }

    override func setUp() async throws { folder = try SeenFolder() }
    override func tearDown() async throws {
        for url in trashed where FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        window?.close()
        bench?.switchFolder(to: nil)
        if let bench { DocumentRouter.shared.unregister(bench) }
        _ = try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder.work.appendingPathComponent("note.md").path)
        folder?.remove()
        AppPreferences.shared.clearRecentFolders()
    }

    // MARK: Around the tests

    private func start() async {
        bench = Workbench.fresh(on: folder.work)
        DocumentRouter.shared.register(bench)
        // What a test leaves in the Trash is taken out again.
        let toTrash = changes.toTrash
        changes.toTrash = { [weak self] url in let bin = try toTrash(url); self?.trashed.append(bin); return bin }
        await changes.refresh()
    }

    private func at(_ path: String) -> URL { folder.work.appendingPathComponent(path) }
    private func bytes(_ path: String = "note.md") throws -> Data { try Data(contentsOf: at(path)) }
    private func text(_ path: String = "note.md") throws -> String { String(decoding: try bytes(path), as: UTF8.self) }
    private var list: [String] { changes.files.map { "\($0.url.lastPathComponent) \($0.state)" + ($0.count.map { " \($0)" } ?? "") } }
    private func said(_ key: String, _ name: String? = nil) -> String { let text = AppPreferences.shared.t(key); return name.map { String(format: text, $0) } ?? text }

    /// Files as they were seen, then as another program left them, and the first of the list open.
    private func open(_ old: [String: String], _ new: [String: String?], show: String? = nil) async throws {
        for (path, text) in old { try folder.write(text, to: path) }
        await start()
        for (path, text) in new { if let text { try folder.write(text, to: path) } else { try FileManager.default.removeItem(at: at(path)) } }
        await changes.refresh()
        let file = try XCTUnwrap(changes.files.first { show == nil || $0.url.lastPathComponent == show })
        await changes.open(file)
    }
    private func open(_ old: String, _ new: String) async throws { try await open(["note.md": old], ["note.md": new]) }

    /// In a window on the screen's edge, so that what is typed and pressed goes the way it does in the app.
    private func show(width: CGFloat = 800, height: CGFloat = 900) async throws {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = store.controller.container
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderBack(nil)
        bench.window = window
        try await onPage()
    }

    /// The page and its marks are of the text as it is now.
    private func onPage() async throws {
        try await waitUntil { self.store.lineChanges == nil || self.store.changesAreCurrent }
        store.controller.sync()
        try await waitUntil {
            let now = self.store.lineChanges?.changes ?? [], spots = self.reader.pageChanges.spots.map(\.change)
            return Set(spots.map(\.lines)) == Set(now.flatMap { $0.rows.isEmpty ? [$0] : $0.rows }.map(\.lines))
        }
        store.controller.container.layoutSubtreeIfNeeded()
        reader.back.place()
    }

    private func pass() async throws { try await Task.sleep(nanoseconds: 60_000_000) }
    private func putBack(_ place: Int = 0) throws { changes.putBack(try XCTUnwrap(store.lineChanges?.changes[place]), on: store) }
    private func undo() { bench.undoManager.undo() }
    private func type(_ text: String, at place: Int = 0) {
        editor.setSelectedRange(NSRange(location: place, length: 0))
        editor.insertText(text, replacementRange: NSRange(location: place, length: 0))
        editor.breakUndoCoalescing()
    }

    // MARK: The bytes

    private struct Case: Decodable {
        struct Place: Decodable { let back: String, rows: [String]? }
        let why: String, file: String, encoding: String?, old: String, new: String, places: [Place], whole: String?
    }

    /// The cases the Windows app passes too: what is in the file after a place, a row, or all of it went back, and again
    /// after that was taken back.
    func testTheSharedCases() async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../desktop/tests/restore-cases.json")
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(cases.count, 30)
        func data(_ text: String, _ one: Case) throws -> Data {
            let encoding = try XCTUnwrap(TextEncoding.allCases.first { $0.name == one.encoding ?? "utf-8" })
            return try XCTUnwrap(encoding.data(for: text))
        }
        for (at, one) in cases.enumerated() { try folder.write(one.old, to: "\(at)/\(one.file)") }
        await start()
        for (at, one) in cases.enumerated() { try data(one.new, one).write(to: self.at("\(at)/\(one.file)")) }
        await changes.refresh()
        var tried = 0
        for (at, one) in cases.enumerated() {
            let path = "\(at)/\(one.file)", new = try data(one.new, one)
            let file = try XCTUnwrap(changes.of(self.at(path)), one.why)
            await changes.open(file)
            let all = try XCTUnwrap(store.lineChanges?.changes, one.why)
            XCTAssertEqual(all.count, one.places.count, one.why)
            var steps: [(back: String, work: () -> Void)] = []
            for (change, place) in zip(all, one.places) {
                steps.append((place.back, { self.changes.putBack(change, on: self.store) }))
                XCTAssertEqual(change.rows.count, place.rows?.count ?? 0, one.why)
                for (row, back) in zip(change.rows, place.rows ?? []) { steps.append((back, { self.changes.putBack(row, on: self.store) })) }
            }
            if let whole = one.whole { steps.append((whole, { self.changes.putBack(file) })) }
            for step in steps {
                step.work()
                XCTAssertEqual(try bytes(path), try data(step.back, one), one.why)
                undo()
                XCTAssertEqual(try bytes(path), new, "\(one.why), taken back")
                XCTAssertTrue(FileTypes.decode(new)?.text == store.source, "\(one.why): on the screen")
                try await waitUntil { self.store.fileURL == self.at(path) && self.store.changesAreCurrent && self.store.lineChanges?.changes == all }
                // It is shown again too.
                try await Task.sleep(nanoseconds: 20_000_000)
                tried += 1
            }
        }
        XCTAssertGreaterThan(tried, 60)
        for (at, one) in cases.enumerated() { XCTAssertEqual(try bytes("\(at)/\(one.file)"), try data(one.new, one)) }
    }

    // MARK: Places

    private static let three = (old: "one\n\ntwo\n\nthree\n", new: "ONE\n\nTWO\n\nTHREE\n")

    /// Beside the source, after a place, all of the file, taking it back, and another program: typing goes on where it was.
    func testTheCaretStaysWhereItIsInTheText() async throws {
        func paragraphs(_ new: Set<Int>) -> String { (1...10).map { "Paragraph \($0) \(new.contains($0) ? "is new" : "as it was").\n" }.joined(separator: "\n") }
        let old = paragraphs([]), new = paragraphs([2, 8, 10])
        try await open(old, new)
        store.setMode(.split)
        try await show()
        func at() -> String {
            let text = editor.string as NSString, caret = editor.selectedRange()
            return text.substring(with: NSRange(location: text.lineRange(for: NSRange(location: caret.location, length: 0)).location, length: 0).union(caret)) + "|"
        }
        editor.setSelectedRange(NSRange(location: (new as NSString).range(of: "Paragraph 5").upperBound, length: 0))
        try putBack(1)
        try await onPage()
        XCTAssertEqual(try text(), paragraphs([2, 10]))
        XCTAssertEqual(at(), "Paragraph 5|")
        editor.moveRight(nil)
        undo()
        try await onPage()
        XCTAssertEqual(try text(), new)
        XCTAssertEqual(at(), "Paragraph 5 |", "where it is now, not where it was before the step")
        editor.moveLeft(nil)
        changes.putBack(try XCTUnwrap(changes.files.first))
        try await onPage()
        XCTAssertEqual(try text(), old)
        XCTAssertEqual(at(), "Paragraph 5|")
        let now = "# Title\n\n" + new + "\nThe end.\n"
        try folder.write(now, to: "note.md")
        store.reloadIfChanged()
        try await waitUntil { self.store.source == now }
        try await onPage()
        XCTAssertEqual(at(), "Paragraph 5|")
        editor.insertText(" typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(store.source, now.replacingOccurrences(of: "Paragraph 5", with: "Paragraph 5 typed"))
    }

    func testOnePlaceAfterTheOther() async throws {
        try await open(["note.md": Self.three.old, "other.md": "x\n"], ["note.md": Self.three.new, "other.md": "y\n"], show: "note.md")
        let other = try bytes("other.md")
        store.goToChange(1)
        try putBack(1)
        XCTAssertEqual(try text(), "ONE\n\ntwo\n\nTHREE\n")
        XCTAssertEqual(store.source, "ONE\n\ntwo\n\nTHREE\n")
        XCTAssertEqual(bench.notice?.text, said("Cambio restaurado"))
        XCTAssertEqual(store.lineChanges?.changes.map(\.old), [0..<1, 4..<5], "only what is left is marked")
        XCTAssertEqual(store.changeAt, 1, "the next place is the current one")
        XCTAssertEqual(list, ["note.md changed 2", "other.md changed 1"])
        await changes.refresh()
        XCTAssertEqual(list, ["note.md changed 2", "other.md changed 1"], "what the app puts back is no change")
        try putBack(1)
        XCTAssertEqual(store.changeAt, 0, "after the last the first")
        try putBack()
        XCTAssertEqual(try text(), Self.three.old)
        XCTAssertEqual(bench.notice?.text, said("%@ restaurado por completo", "note.md"))
        try await waitUntil { self.store.fileURL?.lastPathComponent == "other.md" }
        await changes.refresh()
        XCTAssertEqual(list, ["other.md changed 1"])
        XCTAssertEqual(try bytes("other.md"), other)

        // One after the other, the last first.
        undo()
        XCTAssertEqual(try text(), "ONE\n\ntwo\n\nthree\n")
        try await waitUntil { self.store.fileURL?.lastPathComponent == "note.md" && self.store.lineChanges?.changes.count == 1 }
        undo()
        XCTAssertEqual(try text(), "ONE\n\ntwo\n\nTHREE\n")
        undo()
        XCTAssertEqual(try text(), Self.three.new)
        await changes.refresh()
        XCTAssertEqual(list, ["note.md changed 3", "other.md changed 1"])
        XCTAssertFalse(bench.undoManager.canUndo)
        // And forward again.
        bench.undoManager.redo()
        XCTAssertEqual(try text(), "ONE\n\ntwo\n\nTHREE\n")
        bench.undoManager.redo()
        XCTAssertEqual(try text(), "ONE\n\ntwo\n\nthree\n")
        undo()
        XCTAssertEqual(try text(), "ONE\n\ntwo\n\nTHREE\n")
        XCTAssertEqual(try bytes("other.md"), other)
    }

    func testThePresentTextIsKeptAsAVersionFirst() async throws {
        try await open(Self.three.old, Self.three.new)
        func versions() throws -> Set<String> { Set(try History.versions(of: at("note.md")).map { try String(contentsOf: $0.url, encoding: .utf8) }) }
        try putBack()
        XCTAssertEqual(try versions(), [Self.three.new])
        try putBack()
        undo()
        XCTAssertEqual(try versions(), [Self.three.new, "one\n\nTWO\n\nTHREE\n", "one\n\ntwo\n\nTHREE\n"])
        changes.putBack(try XCTUnwrap(changes.files.first))
        XCTAssertEqual(try versions().count, 3, "the same is not kept twice in a row")
    }

    func testNothingIsWrittenWhenNoVersionCanBeKept() async throws {
        try await open(Self.three.old, Self.three.new)
        let place = History.folder(for: at("note.md"))
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: place)
        defer { try? FileManager.default.removeItem(at: place) }
        try putBack()
        XCTAssertEqual(try text(), Self.three.new)
        XCTAssertTrue(bench.notice?.text.hasPrefix(said("No se ha cambiado nada")) == true)
        XCTAssertFalse(bench.undoManager.canUndo)
    }

    // MARK: Another program goes on

    func testAFileThatWentOnIsLeftAsItIs() async throws {
        try await open(Self.three.old, Self.three.new)
        let place = try XCTUnwrap(store.lineChanges?.changes[0]), file = try XCTUnwrap(changes.files.first)
        for whole in [false, true] {
            let now = "ONE\n\nTWO\n\nTHREE\n\nand \(whole)\n"
            try folder.write(now)
            if whole { changes.putBack(file) } else { changes.putBack(place, on: store) }
            XCTAssertEqual(try text(), now)
            XCTAssertEqual(bench.notice?.text, said("El archivo acaba de cambiar otra vez, así que no se ha tocado. Vuelve a mirarlo."))
            XCTAssertNil(bench.notice?.action)
            XCTAssertFalse(bench.undoManager.canUndo)
            try await waitUntil { self.store.source == now && self.store.changesAreCurrent && self.store.lineChanges?.changes.count == 3 }
        }
    }

    func testNorIsItWhenAStepIsTakenBack() async throws {
        try await open(Self.three.old, Self.three.new)
        try putBack()
        let now = "one\n\nTWO\n\nTHREE\n\nmore\n"
        try folder.write(now)
        undo()
        XCTAssertEqual(try text(), now)
        XCTAssertEqual(bench.notice?.text, said("El archivo acaba de cambiar otra vez, así que no se ha tocado. Vuelve a mirarlo."))
        try await waitUntil { self.store.source == now && self.store.changesAreCurrent && self.store.lineChanges?.changes.count == 2 }
        XCTAssertFalse(bench.undoManager.canRedo)
    }

    func testALockedFileIsSaidAndCanBeTriedAgain() async throws {
        try await open(Self.three.old, Self.three.new)
        func lock(_ on: Bool) throws { try FileManager.default.setAttributes([.immutable: on], ofItemAtPath: at("note.md").path) }
        try lock(true)
        try putBack()
        XCTAssertEqual(try text(), Self.three.new)
        XCTAssertTrue(bench.notice?.text.hasPrefix(said("No se ha cambiado nada")) == true, bench.notice?.text ?? "-")
        XCTAssertEqual(store.lineChanges?.changes.count, 3)
        XCTAssertFalse(bench.undoManager.canUndo)
        try lock(false)
        try putBack()
        try lock(true)
        undo()
        XCTAssertEqual(try text(), "one\n\nTWO\n\nTHREE\n")
        try lock(false)
        try await waitUntil { self.bench.undoManager.canUndo }
        undo()
        XCTAssertEqual(try text(), Self.three.new, "the step was still there")
    }

    // MARK: With typing

    func testTypingAndStepsAreTakenBackInTheirOrder() async throws {
        try await open(Self.three.old, Self.three.new)
        try await show()
        store.setMode(.split)
        store.controller.sync()
        window.makeFirstResponder(editor)
        XCTAssertTrue(editor.undoManager === bench.undoManager)
        type("a")
        try await pass()
        store.setMode(.read)
        // At once: the marks are still those of before it was typed.
        XCTAssertNotEqual(store.lineChanges?.textVersion, store.textVersion)
        try putBack(1)
        try await waitUntil { self.bench.notice != nil }
        XCTAssertEqual(try text(), "aONE\n\ntwo\n\nTHREE\n", "what was typed was saved first")
        store.controller.sync()
        try await pass()
        type("b", at: (editor.string as NSString).length)
        XCTAssertNil(bench.notice, "typing was last now")
        try await pass()
        XCTAssertEqual(editor.string, "aONE\n\ntwo\n\nTHREE\nb")
        undo()
        XCTAssertEqual(editor.string, "aONE\n\ntwo\n\nTHREE\n")
        XCTAssertEqual(store.source, editor.string)
        try await pass()
        undo()
        store.controller.sync()
        XCTAssertEqual(try text(), "aONE\n\nTWO\n\nTHREE\n")
        XCTAssertEqual(editor.string, "aONE\n\nTWO\n\nTHREE\n")
        try await pass()
        undo()
        XCTAssertEqual(editor.string, Self.three.new)
        XCTAssertEqual(store.source, Self.three.new)
        for text in ["aONE\n\nTWO\n\nTHREE\n", "aONE\n\ntwo\n\nTHREE\n", "aONE\n\ntwo\n\nTHREE\nb"] {
            try await pass()
            bench.undoManager.redo()
            store.controller.sync()
            XCTAssertEqual(editor.string, text)
        }
    }

    func testWhatIsTypedIsNotLostWhenTheFileWentOn() async throws {
        try await open(Self.three.old, Self.three.new)
        store.editorDidChange("mine\n\nTWO\n\nTHREE\n")
        try folder.write("theirs\n")
        changes.putBack(try XCTUnwrap(changes.files.first))
        XCTAssertEqual(try text(), "theirs\n")
        XCTAssertEqual(store.source, "mine\n\nTWO\n\nTHREE\n")
        XCTAssertTrue(store.isDirty)
        XCTAssertFalse(bench.undoManager.canUndo)
    }

    // MARK: Whole files

    func testAWholeFileInEachOfItsStates() async throws {
        let bom = "\u{FEFF}# Gone\r\n\r\ntext"
        try await open(["a.md": Self.three.old, "sub/deep/gone.md": bom, "name.md": "# Named\n\nsome words that stay\n"],
                       ["a.md": Self.three.new, "sub/deep/gone.md": nil, "name.md": nil, "named.md": "# Named\n\nsome words that stay\n", "new.md": "new\n"], show: "a.md")
        try FileManager.default.removeItem(at: at("sub"))
        await changes.refresh()
        func states() -> Set<String> { Set(changes.files.map { "\($0.url.lastPathComponent) \($0.state)" }) }
        XCTAssertEqual(states(), ["a.md changed", "gone.md deleted", "named.md renamed", "new.md new"])
        func file(_ name: String) throws -> UnseenFile { try XCTUnwrap(changes.files.first { $0.url.lastPathComponent == name }) }

        changes.putBack(try file("a.md"))
        XCTAssertEqual(try text("a.md"), Self.three.old)
        XCTAssertEqual(bench.notice?.text, said("%@ restaurado", "a.md"))

        await changes.open(try file("gone.md"))
        XCTAssertNotNil(store.earlier)
        changes.putBack(try file("gone.md"))
        XCTAssertEqual(try text("sub/deep/gone.md"), bom, "with its folders, and to the byte")
        XCTAssertEqual(bench.notice?.text, said("%@ recuperado", "gone.md"))
        XCTAssertTrue(bench.allStores.contains { $0.fileURL == self.at("sub/deep/gone.md") && $0.earlier == nil }, "the tab shows the file now")

        await changes.open(try file("named.md"))
        let named = store
        changes.putBack(try file("named.md"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: at("name.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: at("named.md").path))
        XCTAssertEqual(named.fileURL, at("name.md"))
        XCTAssertEqual(bench.notice?.text, said("%@ vuelve a llamarse así", "name.md"))

        await changes.open(try file("new.md"))
        changes.putBack(try file("new.md"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: at("new.md").path))
        XCTAssertEqual(bench.notice?.text, said("%@ está en la Papelera", "new.md"))
        XCTAssertFalse(bench.allStores.contains { $0.fileURL == self.at("new.md") })
        XCTAssertTrue(changes.finished)
        await changes.refresh()
        XCTAssertEqual(list, [])

        undo()
        XCTAssertEqual(try text("new.md"), "new\n")
        undo()
        XCTAssertFalse(FileManager.default.fileExists(atPath: at("name.md").path))
        XCTAssertEqual(try text("named.md"), "# Named\n\nsome words that stay\n")
        XCTAssertEqual(named.fileURL, at("named.md"))
        undo()
        XCTAssertFalse(FileManager.default.fileExists(atPath: at("sub").path), "the folders made for it go too")
        undo()
        XCTAssertEqual(try text("a.md"), Self.three.new)
        try await pass()
        await changes.refresh()
        XCTAssertEqual(states(), ["a.md changed", "gone.md deleted", "named.md renamed", "new.md new"])
    }

    func testANewFileThatWentOnIsNotRemoved() async throws {
        try await open(["a.md": "a\n"], ["new.md": "new\n"])
        let file = try XCTUnwrap(changes.files.first)
        try folder.write("and more\n", to: "new.md")
        changes.putBack(file)
        XCTAssertEqual(try text("new.md"), "and more\n")
        XCTAssertFalse(bench.undoManager.canUndo)
        XCTAssertEqual(trashed, [], "it was not even moved")
        XCTAssertEqual(bench.notice?.text, said("El archivo acaba de cambiar otra vez, así que no se ha tocado. Vuelve a mirarlo."))
    }

    /// Written to in the very moment it is moved.
    func testANewFileThatWentOnMeanwhileComesOutOfTheTrash() async throws {
        try await open(["a.md": "a\n"], ["new.md": "new\n"])
        let toTrash = changes.toTrash
        changes.toTrash = { url in try Data("and more\n".utf8).write(to: url); return try toTrash(url) }
        changes.putBack(try XCTUnwrap(changes.files.first))
        XCTAssertEqual(trashed.count, 1)
        XCTAssertEqual(try text("new.md"), "and more\n")
        XCTAssertFalse(bench.undoManager.canUndo)
    }

    func testWhereThereIsNoTrashAFileIsNotDeleted() async throws {
        try await open(["a.md": "a\n"], ["new.md": "new\n"])
        changes.toTrash = { _ in throw CocoaError(.featureUnsupported) }
        changes.putBack(try XCTUnwrap(changes.files.first))
        XCTAssertEqual(try text("new.md"), "new\n")
        XCTAssertTrue(bench.notice?.text.contains(said("Aquí no hay Papelera, así que el archivo se queda donde está.")) == true, bench.notice?.text ?? "-")
        XCTAssertFalse(bench.undoManager.canUndo)
        XCTAssertEqual(list, ["new.md new"])
    }

    /// The name is taken by the time it goes back, forward or in return.
    func testANameThatIsTakenStaysAsItIs() async throws {
        try await open(["name.md": "# Named\n\nsome words that stay\n"], ["name.md": nil, "named.md": "# Named\n\nsome words that stay\n", "new.md": "new\n"], show: "named.md")
        let named = try XCTUnwrap(changes.files.first { $0.url.lastPathComponent == "named.md" }), new = try XCTUnwrap(changes.files.first { $0.url.lastPathComponent == "new.md" })
        try folder.write("another\n", to: "name.md")
        changes.putBack(named)
        XCTAssertEqual(try text("name.md"), "another\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: at("named.md").path))
        XCTAssertTrue(bench.notice?.text.contains(said("Ya hay otro archivo con ese nombre.")) == true, bench.notice?.text ?? "-")

        changes.putBack(new)
        XCTAssertFalse(FileManager.default.fileExists(atPath: at("new.md").path))
        try folder.write("yet another\n", to: "new.md")
        undo()
        XCTAssertEqual(try text("new.md"), "yet another\n")
        XCTAssertTrue(bench.notice?.text.contains(said("Ya hay otro archivo con ese nombre.")) == true, bench.notice?.text ?? "-")
        try FileManager.default.removeItem(at: at("new.md"))
        try await waitUntil { self.bench.undoManager.canUndo }
        undo()
        XCTAssertEqual(try text("new.md"), "new\n", "it was still in the Trash")
    }

    func testWhatWasNotKeptHasNoWayBackButANewFileHas() {
        for why in [Unshown.secret, .large, .full, .binary, .unread] {
            XCTAssertNil(WholeFile(.changed, why))
            XCTAssertNil(WholeFile(.deleted, why))
            XCTAssertEqual(WholeFile(.new, why), .remove)
            XCTAssertEqual(WholeFile(.renamed, why), .rename)
        }
        XCTAssertEqual(WholeFile(.changed, nil), .restore)
        XCTAssertEqual(WholeFile(.deleted, nil), .recreate)
    }

    // MARK: Others that show the file

    func testOtherWindowsFollow() async throws {
        try await open(Self.three.old, Self.three.new)
        let other = Workbench.fresh(on: folder.work)
        DocumentRouter.shared.register(other)
        defer { other.switchFolder(to: nil); DocumentRouter.shared.unregister(other) }
        other.focusedStore.open(at("note.md"))
        await other.changes.refresh()
        try putBack()
        XCTAssertEqual(other.focusedStore.source, "one\n\nTWO\n\nTHREE\n")
        XCTAssertEqual(other.focusedStore.lineChanges?.changes.count, 2)
        undo()
        XCTAssertEqual(other.focusedStore.source, Self.three.new)
        await other.changes.refresh()
        XCTAssertEqual(other.changes.files.first?.count, 3)
    }

    /// A remark stays with its words when a place above goes back, and with its file when that has its name back.
    func testRemarksStayWhereTheyBelong() async throws {
        let old = "gone one\n\ngone two\n\nabout this\n"
        try await open(["note.md": old, "name.md": "# Named\n\nsome words that stay\n"], ["note.md": "about this\n", "name.md": nil, "named.md": "# Named\n\nsome words that stay\n"], show: "note.md")
        let helper = SeenHelper.shared
        func remark(_ path: String, _ words: String) async throws -> Int {
            let text = try self.text(path), page = try XCTUnwrap(PageLines(MarkdownRenderer().render(text), .markdown))
            try await helper.beginNote(at(path).standardizedFileURL.path, text, try XCTUnwrap(page.place(of: (page.page.text.string as NSString).range(of: words))))
            return try await helper.addNote("why?").id
        }
        func line(_ id: Int, _ path: String) async throws -> Int? { try await helper.locateNotes(at(path).standardizedFileURL.path, in: try text(path))[id]?.start }
        let first = try await remark("note.md", "about this"), second = try await remark("named.md", "some words")
        try putBack()
        var there = try await line(first, "note.md")
        XCTAssertEqual(there, 4)
        undo()
        there = try await line(first, "note.md")
        XCTAssertEqual(there, 0)
        try await pass()
        changes.putBack(try XCTUnwrap(changes.files.first { $0.url.lastPathComponent == "named.md" }))
        there = try await line(second, "name.md")
        XCTAssertEqual(there, 2)
        undo()
        there = try await line(second, "named.md")
        XCTAssertEqual(there, 2)
        for id in [first, second] { _ = try await helper.removeNote(id) }
    }

    /// Only the file concerned is written, and beside the app's own data nothing else comes or goes.
    func testNothingElseIsWritten() async throws {
        var old = ["note.md": Self.three.old]
        for n in 0..<5 { old["dir\(n)/f.md"] = "text \(n)\n" }
        try await open(old, ["note.md": Self.three.new, "dir1/f.md": "changed\n"], show: "note.md")
        func state() throws -> [String: String] {
            var found: [String: String] = [:]
            for case let url as URL in FileManager.default.enumerator(at: folder.work, includingPropertiesForKeys: nil)! where !url.hasDirectoryPath && url.lastPathComponent != "note.md" {
                let kept = try FileManager.default.attributesOfItem(atPath: url.path)
                found[url.path] = "\(kept[.modificationDate]!) \(kept[.systemFileNumber]!) \(try Data(contentsOf: url).count)"
            }
            return found
        }
        let before = try state()
        let mode = try FileManager.default.attributesOfItem(atPath: at("note.md").path)[.posixPermissions] as? Int
        try putBack(); try putBack(); undo()
        changes.putBack(try XCTUnwrap(changes.files.first { $0.url.lastPathComponent == "note.md" }))
        undo()
        XCTAssertEqual(try state(), before)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: at("note.md").path)[.posixPermissions] as? Int, mode)
    }

    // MARK: On the page

    private static let page = (old: """
    # Plan

    The quick brown fox jumps over the lazy dog, and then it goes on for quite a while so that the line is long enough to be broken in two.

    | Name | Price |
    | --- | ---: |
    | Tea | 30 |
    | Milk | 8 |
    | Rice | 55 |

    - one
    - two

    Middle.

    WENTAWAY entirely.

    Stays.

    ```swift
    let a = 1
    let b = 2
    ```

    """, new: """
    # Plan

    The quick red fox jumps over the lazy dog, and then it goes on for quite a while so that the line is long enough to be broken in two.

    | Name | Price |
    | --- | ---: |
    | Tea | 36 |
    | Milk | 9 |
    | Rice | 55 |

    - one
    - 2

    Middle.

    Stays.

    ```swift
    let a = 5
    let b = 2
    ```

    """)

    private var buttons: [BackButton] { reader.subviews.compactMap { $0 as? BackButton }.sorted { $0.frame.minY < $1.frame.minY } }
    private func area(_ words: String) -> NSRect { reader.area(of: (reader.string as NSString).range(of: words)) }

    private func mouse(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: reader.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    private func point(at words: String) throws { let area = area(words); reader.back.mouseMoved(with: try mouse(.mouseMoved, NSPoint(x: area.midX, y: area.midY))) }
    private func click(_ button: BackButton) throws {
        let point = NSPoint(x: button.frame.midX, y: button.frame.midY)
        XCTAssertTrue(window.contentView!.hitTest(window.contentView!.superview!.convert(reader.convert(point, to: nil), from: nil)) === button)
        NSApp.postEvent(try mouse(.leftMouseUp, point), atStart: false)
        window.sendEvent(try mouse(.leftMouseDown, point))
        while NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) != nil {}
    }
    private func press(_ code: UInt16, _ characters: String) throws {
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                        context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
    }

    func testTheButtonIsBesideThePlaceGoneToAndTheOnePointedAt() async throws {
        try await open(Self.page.old, Self.page.new)
        try await show()
        try await pass()
        XCTAssertEqual(store.changeAt, 0)
        XCTAssertEqual(buttons.count, 1)
        let here = try XCTUnwrap(buttons.first), text = area("The quick red")
        XCTAssertEqual(here.title, said("Restaurar"))
        XCTAssertEqual(here.frame.midY, text.minY + reader.lineHeight / 2, accuracy: 8, "beside the first line")
        XCTAssertGreaterThanOrEqual(here.frame.minX, reader.textContainerOrigin.x + reader.textContainer!.size.width - reader.textContainer!.lineFragmentPadding, "over none of the text")

        for (words, there) in [("36", 2), ("9", 2), ("let a", 2), ("Rice", 1), ("Stays", 1), ("one", 1), ("The quick", 1)] {
            try point(at: words)
            XCTAssertEqual(buttons.count, there, words)
        }
        try point(at: "Tea")
        let row = area("Tea")
        XCTAssertEqual(buttons[1].frame.midY, row.midY, accuracy: 12)
        // On the way from the row to its button it stays.
        reader.back.mouseMoved(with: try mouse(.mouseMoved, NSPoint(x: buttons[1].frame.midX, y: buttons[1].frame.midY)))
        XCTAssertEqual(buttons.count, 2)
        try click(buttons[1])
        XCTAssertEqual(try self.text(), Self.page.new.replacingOccurrences(of: "| 36 |", with: "| 30 |"), "one row, though its neighbour changed too")
        try await onPage()
        reader.back.mouseExited(with: try mouse(.mouseMoved, .zero))
        XCTAssertEqual(buttons.count, 1)
    }

    /// Each place of the page by its own button, down to the last; and after each the page is the one a new render gives.
    func testEveryPlaceOfThePageGoesBack() async throws {
        try await open(Self.page.old, Self.page.new)
        try await show()
        XCTAssertEqual(reader.pageChanges.spots.count, 6)
        for left in (0..<6).reversed() {
            let spot = try XCTUnwrap(reader.back.here ?? reader.pageChanges.spots.first)
            reader.back.onBack(spot)
            try await onPage()
            try await pass()
            XCTAssertEqual(reader.pageChanges.spots.count, left)
            XCTAssertEqual(reader.back.here == nil, left == 0, "the next place is the current one")
            XCTAssertEqual(store.rendered.text.string, reader.string)
            store.renderNow()
            XCTAssertEqual(store.rendered.text.string, reader.string)
        }
        XCTAssertEqual(try text(), Self.page.old)
        XCTAssertEqual(buttons.count, 0)
        for _ in 0..<6 { undo(); try await pass() }
        XCTAssertEqual(try text(), Self.page.new)
        try await onPage()
        XCTAssertEqual(reader.pageChanges.spots.count, 6)
    }

    func testAllOfItByTheKeyboard() async throws {
        try await open(Self.page.old, Self.page.new)
        try await show()
        try await pass()
        window.makeFirstResponder(reader)
        await changes.step(1)
        store.controller.sync()
        try await pass()
        XCTAssertEqual(store.changeAt, 1)
        try press(48, "\t")
        let button = try XCTUnwrap(window.firstResponder as? BackButton)
        XCTAssertTrue(buttons.contains(button))
        try press(49, " ")
        XCTAssertFalse(try text().contains("| 36 |"))
        try await onPage()
        try await pass()
        XCTAssertTrue(window.firstResponder === button, "and the next can go back at once")
        try press(36, "\r")
        XCTAssertFalse(try text().contains("| 9 |"))
        try await onPage()
        XCTAssertTrue(window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) == true)
        XCTAssertTrue(try text().contains("| 9 |"))
        try await pass()
        window.makeFirstResponder(button)
        try press(53, "\u{1b}")
        XCTAssertTrue(window.firstResponder === reader)
    }

    func testTheMenuOfAPlace() async throws {
        try await open(Self.page.old, Self.page.new)
        try await show()
        func entry(_ words: String) throws -> NSMenuItem? {
            let area = area(words)
            return reader.menu(for: try mouse(.rightMouseDown, NSPoint(x: area.midX, y: area.midY)))?.items.first { $0.title == said("Restaurar este cambio") }
        }
        XCTAssertNil(try entry("Stays"))
        XCTAssertNil(try entry("Rice"))
        let item = try XCTUnwrap(entry("Milk"))
        NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
        XCTAssertEqual(try text(), Self.page.new.replacingOccurrences(of: "| 9 |", with: "| 8 |"))
    }

    func testInANarrowWindowItCoversNothing() async throws {
        try await open(Self.page.old, Self.page.new)
        try await show(width: 360)
        try await pass()
        for place in reader.pageChanges.spots.indices {
            store.goToChange(reader.pageChanges.spots[place].place)
            store.controller.sync()
            try await pass()
            let button = try XCTUnwrap(buttons.first)
            XCTAssertLessThanOrEqual(button.frame.maxX, reader.bounds.width)
            let ends = reader.textContainerOrigin.x + reader.textContainer!.size.width - reader.textContainer!.lineFragmentPadding
            XCTAssertGreaterThanOrEqual(button.frame.minX, ends)
        }
    }

    func testItIsNamedForScreenReaders() async throws {
        try await open(Self.page.old, Self.page.new)
        try await show()
        try await pass()
        let button = try XCTUnwrap(buttons.first)
        XCTAssertEqual(button.accessibilityLabel(), said("Restaurar este cambio"))
        XCTAssertEqual(button.accessibilityRole(), .button)
        XCTAssertTrue(button.isAccessibilityElement())
        XCTAssertTrue((reader.accessibilityChildren() ?? []).contains { ($0 as AnyObject) === button || ($0 as AnyObject) === button.cell }, "\(reader.accessibilityChildren() ?? [])")
        XCTAssertTrue(button.accessibilityPerformPress())
        XCTAssertTrue(try text().contains("brown"))
    }

    func testThereIsNoneWhereThePageShowsNoPlaces() async throws {
        try await open(Self.page.old, Self.page.new)
        try await show()
        store.setMode(.split)
        store.controller.sync()
        XCTAssertEqual(buttons.count, 0, "beside the source")
        store.setMode(.read)
        store.controller.sync()
        await changes.seeAll()
        store.controller.sync()
        XCTAssertEqual(buttons.count, 0)
        XCTAssertEqual(reader.back.room, 0)
    }

    /// Rows of a CSV, one of them over several lines.
    func testRowsOfACSV() async throws {
        let old = "k,v\na,\"one\ntwo\"\nb,2\nc,3\n", new = "k,v\na,\"one\n2\"\nb,20\nc,3\n"
        try await open(["t.csv": old], ["t.csv": new])
        try await show()
        XCTAssertEqual(reader.pageChanges.spots.count, 2)
        reader.back.onBack(reader.pageChanges.spots[1])
        XCTAssertEqual(try text("t.csv"), "k,v\na,\"one\n2\"\nb,2\nc,3\n")
        try await onPage()
        XCTAssertEqual(reader.pageChanges.spots.count, 1)
        reader.back.onBack(reader.pageChanges.spots[0])
        XCTAssertEqual(try text("t.csv"), old)
        XCTAssertEqual(list, [])
    }

    /// Only the beginning of a long table is on the page, and only that much of it is read for the marks.
    func testALongTable() async throws {
        var rows = (0..<1500).map { "row \($0),1" }
        let old = "k,v\n" + rows.joined(separator: "\n") + "\n"
        rows[1400] = "row 1400,2"; rows[900] = "row 900,2"; rows.remove(at: 500); rows[10] = "row 10,2"
        let new = "k,v\n" + rows.joined(separator: "\n") + "\n"
        try await open(["t.csv": old], ["t.csv": new])
        store.controller.sync()
        try await waitUntil { !self.reader.pageChanges.groups.isEmpty }
        let page = reader.pageChanges
        XCTAssertEqual(page.cells.map(\.was), ["1", "1"])
        XCTAssertEqual(page.cuts.map(\.rows), [[["row 500", "1"]]])
        XCTAssertEqual(page.spots.count, 3)
        XCTAssertEqual(store.lineChanges?.changes.count, 4)
        reader.back.onBack(page.spots[1])
        XCTAssertTrue(try text("t.csv").contains("row 499,1\nrow 500,1\nrow 501,1\n"))
    }

    // MARK: What other programs write meanwhile

    /// Typing goes on and is saved over it, as ever: then their text is in Version History, also right after another version.
    func testWhatAnotherProgramWroteBeforeASaveIsKept() async throws {
        try await open("one\n", "two\n")
        defer { try? FileManager.default.removeItem(at: History.folder(for: at("note.md"))) }
        store.editorDidChange("two, mine\n")
        XCTAssertTrue(store.save())
        try Data("theirs\n".utf8).write(to: at("note.md"))
        store.editorDidChange("two, mine again\n")
        XCTAssertTrue(store.save())
        XCTAssertEqual(try text(), "two, mine again\n")
        XCTAssertTrue(try History.versions(of: at("note.md")).map { try String(contentsOf: $0.url, encoding: .utf8) }.contains("theirs\n"))
        XCTAssertEqual(bench.notice?.text, said("Otro programa había cambiado %@. Lo que escribió está en el historial de versiones.", "note.md"))
        // Its own saves are nobody else's.
        let count = History.versions(of: at("note.md")).count
        store.editorDidChange("two, mine once more\n")
        XCTAssertTrue(store.save())
        XCTAssertEqual(History.versions(of: at("note.md")).count, count)
    }

    /// Its Finder tags, other extended attributes, quarantine mark, access list and creation date, after a save, a
    /// restore and taking that back.
    func testWhatElseAFileHasStaysWithIt() async throws {
        try await open(Self.three.old, Self.three.new)
        let file = at("note.md"), born = Date(timeIntervalSince1970: 1_500_000_000)
        defer { try? FileManager.default.removeItem(at: History.folder(for: file)) }
        func run(_ tool: String, _ arguments: String...) throws -> String {
            let process = Process(), out = Pipe()
            process.executableURL = URL(fileURLWithPath: tool); process.arguments = arguments; process.standardOutput = out
            try process.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "\(tool) \(arguments)")
            return text
        }
        try (file as NSURL).setResourceValue(["Important"], forKey: .tagNamesKey)
        _ = try run("/usr/bin/xattr", "-w", "user.mine", "theirs", file.path)
        _ = try run("/usr/bin/xattr", "-w", "com.apple.quarantine", "0081;5f000000;Safari;ABC", file.path)
        _ = try run("/bin/chmod", "+a", "everyone allow read", file.path)
        try FileManager.default.setAttributes([.creationDate: born], ofItemAtPath: file.path)
        func check(_ after: String) throws {
            let now = URL(fileURLWithPath: file.path)
            XCTAssertEqual(try now.resourceValues(forKeys: [.tagNamesKey]).tagNames, ["Important"], after)
            XCTAssertEqual(try run("/usr/bin/xattr", "-p", "user.mine", file.path), "theirs\n", after)
            XCTAssertEqual(try run("/usr/bin/xattr", "-p", "com.apple.quarantine", file.path), "0081;5f000000;Safari;ABC\n", after)
            XCTAssertTrue(try run("/bin/ls", "-le", file.path).contains("0: group:everyone allow read"), after)
            let dates = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual(dates[.creationDate] as? Date, born, after)
            XCTAssertEqual((dates[.modificationDate] as? Date)?.timeIntervalSinceNow ?? -100, 0, accuracy: 5, after)
        }
        store.reloadIfChanged()
        try putBack(1)
        XCTAssertEqual(try text(), "ONE\n\ntwo\n\nTHREE\n")
        try check("a restore")
        undo()
        XCTAssertEqual(try text(), Self.three.new)
        try check("taking it back")
        store.editorDidChange("mine\n")
        XCTAssertTrue(store.save())
        XCTAssertEqual(try text(), "mine\n")
        try check("a save")
        // One that has none gets none.
        _ = try run("/usr/bin/xattr", "-d", "com.apple.quarantine", file.path)
        store.editorDidChange("again\n")
        XCTAssertTrue(store.save())
        XCTAssertFalse(try run("/usr/bin/xattr", file.path).contains("quarantine"))
    }

    /// A program that keeps such files in one place moves an open one there and leaves a link: the file it leads to is
    /// written, also when that is gone, and the link stays.
    func testASaveThroughALinkWritesTheFileItLeadsTo() async throws {
        try await open("one\n", "two\n")
        let link = at("note.md"), real = at("other/real.md")
        defer { try? FileManager.default.removeItem(at: History.folder(for: link)) }
        try FileManager.default.createDirectory(at: at("other"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: link, to: real)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "other/real.md")
        for text in ["mine\n", "mine again\n", "made again\n"] {
            if text == "made again\n" { try FileManager.default.removeItem(at: real) }
            store.editorDidChange(text)
            XCTAssertTrue(store.save())
            XCTAssertEqual(try self.text("other/real.md"), text)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "other/real.md")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: at("other").path), ["real.md"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.work.path).sorted(), ["note.md", "other"])
    }

    /// The file is locked, its folder is, a folder has its name: nothing is moved, and no file is left behind.
    func testASaveThatCannotBeDoneLeavesAllAsItIs() async throws {
        try await open("one\n", "two\n")
        let file = at("note.md"), files = FileManager.default
        defer { try? files.removeItem(at: History.folder(for: file)) }
        try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        func fails(_ why: String) throws {
            store.error = nil
            store.editorDidChange("mine\n")
            XCTAssertFalse(store.save(), why)
            XCTAssertTrue(store.isDirty, why)
            XCTAssertTrue(store.error?.contains("note.md") == true, "\(why): \(store.error ?? "")")
            XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.work.path), ["note.md"], why)
        }
        try files.setAttributes([.immutable: true], ofItemAtPath: file.path)
        try fails("locked")
        XCTAssertEqual(try text(), "two\n")
        try files.setAttributes([.immutable: false], ofItemAtPath: file.path)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.work.path)
        try fails("its folder")
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.work.path)
        XCTAssertEqual(try text(), "two\n")
        XCTAssertTrue(store.save())
        XCTAssertEqual(try text(), "mine\n")
        XCTAssertEqual(try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o640)
        try files.removeItem(at: file)
        try files.createDirectory(at: file.appendingPathComponent("in it"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try replace(file, with: Data("mine\n".utf8)))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: file.path), ["in it"])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.work.path), ["note.md"])
        try files.removeItem(at: file)
        store.editorDidChange("again\n")
        XCTAssertTrue(store.save(), "one that is gone is made again")
        XCTAssertEqual(try text(), "again\n")
    }

    /// Saves beside a program that writes the whole file anew, a line longer, and renames it over the old one every
    /// `pause`, as many editors do: each of its lines is in the file or in Version History.
    private func saves(_ rounds: Int, every pause: TimeInterval) async throws {
        try await open("one\n", "two\n")
        let file = at("note.md"), temporary = at("theirs"), stop = OSAllocatedUnfairLock(initialState: false)
        defer { try? FileManager.default.removeItem(at: History.folder(for: file)) }
        let writer = Task.detached {
            var written: [String] = []
            while !stop.withLock({ $0 }) {
                usleep(UInt32(pause * 1_000_000))
                let line = "theirs \(written.count)\n"
                // On a disk without swapping there is no file for a moment.
                guard let there = try? String(contentsOf: file, encoding: .utf8) else { continue }
                try Data((there + line).utf8).write(to: temporary)
                XCTAssertEqual(rename(temporary.path, file.path), 0)
                written.append(line)
            }
            return written
        }
        var there: Set<Substring> = []
        for round in 0..<rounds {
            usleep(UInt32(pause * Double(round * 37 % 100) * 10_000))
            store.editorDidChange("mine \(round)\n")
            XCTAssertTrue(store.save())
            // Only the last 50 are kept.
            for version in History.versions(of: file).prefix(3) { there.formUnion(try String(contentsOf: version.url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: true)) }
        }
        stop.withLock { $0 = true }
        let written = try await writer.value
        there.formUnion(try text().split(separator: "\n"))
        let lost = written.filter { !there.contains($0.dropLast()) }
        print("\(written.count) lines, \(lost.count) lost in \(rounds) saves")
        XCTAssertEqual(lost, [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.work.path).filter { !$0.hasPrefix("._") }, ["note.md"])
    }

    func testSavesBesideAProgramThatRenamesANewFileOverTheOldOne() async throws { try await saves(200, every: 0.05) }
    func testSavesBesideAProgramThatRenamesAllTheTime() async throws { try await saves(200, every: 0.002) }

    /// A program that has the file open for writing would go on in a file nobody sees.
    func testAFileHeldOpenForWritingIsLeftAsItIs() async throws {
        try await open("one\n\nend\n", "two\n\nend\n")
        let held = try FileHandle(forWritingTo: at("note.md"))
        try held.seekToEnd()
        changes.putBack(try XCTUnwrap(store.lineChanges?.changes.first), on: store)
        XCTAssertEqual(try text(), "two\n\nend\n")
        XCTAssertTrue(bench.notice?.text.contains(said("Otro programa tiene %@ abierto y escribe en él. Vuelve a intentarlo cuando termine.", "note.md")) == true, bench.notice?.text ?? "")
        try held.write(contentsOf: Data("theirs\n".utf8))
        try held.close()
        XCTAssertEqual(try text(), "two\n\nend\ntheirs\n")
    }
}

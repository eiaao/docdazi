import XCTest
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
        try await waitUntil { self.reader.pageChanges.spots.isEmpty == (self.store.lineChanges?.changes.isEmpty ?? true) }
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
        XCTAssertEqual(bench.notice?.text, said("El archivo acaba de cambiar otra vez, así que no se ha tocado. Vuelve a mirarlo."))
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
}

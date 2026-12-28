import XCTest
@testable import DocDazi

/// What other programs change shows until it was looked at, over real folders and the real helper.
@MainActor
final class ChangesTests: XCTestCase {
    private var folder: SeenFolder!
    private var benches: [Workbench] = []

    override func setUp() async throws { folder = try SeenFolder(git: true) }
    override func tearDown() async throws {
        benches.forEach { $0.switchFolder(to: nil); DocumentRouter.shared.unregister($0) }
        benches = []
        folder?.remove()
        AppPreferences.shared.clearRecentFolders()
    }

    private func bench() async -> Workbench {
        let bench = Workbench.fresh(on: folder.work)
        // As a window on the screen is.
        DocumentRouter.shared.register(bench)
        benches.append(bench)
        await bench.changes.refresh()
        return bench
    }

    private func list(_ bench: Workbench) -> [String] {
        bench.changes.files.map { file in "\(file.url.lastPathComponent) \(file.state)" + (file.count.map { " \($0)" } ?? "") + (file.why.map { " \($0)" } ?? "") }
    }

    func testTheFirstTimeAllIsSeenAndThenWhatOthersChange() async throws {
        for name in ["a.md", "b.md", "sub/c.md", "d.md"] { try folder.write("# \(name)\n\none\n\ntwo\n", to: name) }
        let first = await bench()
        XCTAssertEqual(list(first), [])
        XCTAssertFalse(first.changes.finished, "nothing was looked at, so nothing is said")

        try folder.write("# a.md\n\nONE\n\ntwo\n\nthree\n", to: "a.md")
        try FileManager.default.moveItem(at: folder.work.appendingPathComponent("b.md"), to: folder.work.appendingPathComponent("moved.md"))
        try FileManager.default.removeItem(at: folder.work.appendingPathComponent("d.md"))
        try folder.write("new\n", to: "new.md")
        try folder.write("# sub/c.md  \n\none\n\n\ntwo\n", to: "sub/c.md")
        // Heard from the system, as in the app.
        try await waitUntil { first.changes.files.count == 5 }
        XCTAssertEqual(list(first), ["c.md changed 0", "a.md changed 2", "d.md deleted", "moved.md renamed", "new.md new"])

        // The app was closed meanwhile: the next look finds the same.
        first.switchFolder(to: nil)
        let second = await bench()
        XCTAssertEqual(second.changes.files.count, 5)
    }

    func testWhatTheAppSavesIsNoChange() async throws {
        let file = try folder.write("# T\n\none\n")
        let bench = await bench()
        bench.open(file)
        let store = bench.focusedStore
        for count in 0..<30 {
            store.editorDidChange("# T\n\none \(count)\n")
            XCTAssertTrue(store.save())
            await bench.changes.refresh()
            XCTAssertEqual(list(bench), [], "after save \(count)")
        }
        XCTAssertNil(store.lineChanges)

        // A copy, a note a link started and a picture are the app's own too.
        store.duplicateDocument()
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
        XCTAssertNotNil(store.saveImage(image))
        await bench.changes.refresh()
        XCTAssertEqual(list(bench), [])
    }

    /// Typed into a file with a change that was not looked at: both show until "seen" is said.
    func testTypingOverAnUnseenChangeShowsBoth() async throws {
        let file = try folder.write("one\n\ntwo\n\nthree\n")
        let bench = await bench()
        try folder.write("one\n\nTWO\n\nthree\n")
        await bench.changes.refresh()
        await bench.changes.open(bench.changes.files[0])
        let store = bench.focusedStore
        XCTAssertEqual(store.fileURL, file)
        XCTAssertEqual(store.lineChanges?.changes.count, 1)
        store.editorDidChange("one\n\nTWO\n\nTHREE\n")
        XCTAssertTrue(store.save())
        await bench.changes.refresh()
        await store.refreshLineChanges()
        XCTAssertEqual(store.lineChanges?.changes.count, 2)
        XCTAssertEqual(list(bench), ["note.md changed 2"])
        await bench.changes.see(store)
        XCTAssertEqual(list(bench), [])
        XCTAssertTrue(bench.changes.finished)
        XCTAssertNil(store.lineChanges)
    }

    /// "Seen" goes as far as the version on the screen. What another program wrote at that moment comes back.
    func testSeenIsWhatIsOnTheScreen() async throws {
        try folder.write("one\n\ntwo\n")
        let bench = await bench()
        try folder.write("ONE\n\ntwo\n")
        await bench.changes.refresh()
        await bench.changes.open(bench.changes.files[0])
        let store = bench.focusedStore
        XCTAssertEqual(store.source, "ONE\n\ntwo\n")
        // Not yet read again: the watch tells a moment later.
        try folder.write("ONE\n\nTWO\n")
        await bench.changes.see(store)
        await bench.changes.refresh()
        XCTAssertEqual(list(bench), ["note.md changed 1"])
        try await waitUntil { store.source == "ONE\n\nTWO\n" && store.lineChanges?.changes.count == 1 }
        XCTAssertEqual(store.lineChanges?.changes, [LineChange(lines: 2..<3, old: 2..<3)], "only what is new since")
        XCTAssertEqual(store.lineChanges?.old, "ONE\n\ntwo\n")
    }

    func testSeenCanBeTakenBack() async throws {
        for name in ["a.md", "b.md"] { try folder.write("one\n", to: name) }
        let bench = await bench()
        for name in ["a.md", "b.md"] { try folder.write("two\n", to: name) }
        await bench.changes.refresh()
        await bench.changes.open(bench.changes.files[0])
        await bench.changes.see(bench.focusedStore)
        XCTAssertEqual(list(bench), ["b.md changed 1"])
        XCTAssertEqual(bench.focusedStore.fileURL?.lastPathComponent, "b.md", "on to the next")
        let notice = try XCTUnwrap(bench.notice)
        XCTAssertTrue(notice.text.contains("a.md"))
        try XCTUnwrap(notice.action).run()
        try await waitUntil { bench.changes.files.count == 2 && bench.focusedStore.fileURL?.lastPathComponent == "a.md" }

        await bench.changes.seeAll()
        XCTAssertEqual(list(bench), [])
        try XCTUnwrap(bench.notice?.action).run()
        try await waitUntil { bench.changes.files.count == 2 }
    }

    func testStepsGoFromFileToFile() async throws {
        for name in ["a.md", "b.md"] { try folder.write("one\n\ntwo\n\nthree\n", to: name) }
        try folder.write("quiet\n", to: "quiet.md")
        let bench = await bench()
        await bench.changes.step(1)
        XCTAssertEqual(bench.notice?.text, AppPreferences.shared.t("No hay cambios sin ver"))
        for name in ["a.md", "b.md"] { try folder.write("ONE\n\ntwo\n\nTHREE\n", to: name) }
        await bench.changes.refresh()

        func place() -> String { "\(bench.focusedStore.fileURL?.lastPathComponent ?? "-") \(bench.focusedStore.changeAt.map(String.init) ?? "-")" }
        bench.open(folder.work.appendingPathComponent("quiet.md"))
        var places: [String] = []
        for _ in 0..<5 { await bench.changes.step(1); places.append(place()) }
        XCTAssertEqual(places, ["a.md 0", "a.md 1", "b.md 0", "b.md 1", "a.md 0"])
        places = []
        for _ in 0..<3 { await bench.changes.step(-1); places.append(place()) }
        XCTAssertEqual(places, ["b.md 1", "b.md 0", "a.md 1"])
        XCTAssertEqual(bench.allStores.filter { $0.fileURL?.lastPathComponent == "b.md" }.count, 1, "a file has one tab")
    }

    func testADeletedFileShowsWhatItWas() async throws {
        let file = try folder.write("# Gone\n\ntext\n")
        let bench = await bench()
        try FileManager.default.removeItem(at: file)
        await bench.changes.refresh()
        await bench.changes.open(bench.changes.files[0])
        let store = bench.focusedStore
        XCTAssertEqual(store.source, "# Gone\n\ntext\n")
        XCTAssertNil(store.fileURL)
        XCTAssertTrue(store.isReadOnly)
        XCTAssertEqual(store.lineChanges?.state, .deleted)
        XCTAssertNil(Session.state(of: bench).flatMap { $0.panes.first }, "it does not come back with the window")
        await bench.changes.see(store)
        await bench.changes.refresh()
        XCTAssertEqual(list(bench), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAnotherBranchIsSaid() async throws {
        func git(_ arguments: String...) throws {
            _ = try GitStatus.run("/usr/bin/git", ["-C", folder.work.path, "-c", "user.name=t", "-c", "user.email=t@example.com"] + arguments)
        }
        let file = try folder.write("main\n")
        try git("add", "."); try git("commit", "-qm", "one")
        try git("checkout", "-qb", "other")
        try folder.write("other\n"); try git("commit", "-qam", "two")
        let bench = await bench()
        try git("checkout", "-q", "-")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "main\n")
        await bench.changes.refresh()
        XCTAssertEqual(list(bench), ["note.md changed 1"])
        XCTAssertTrue(bench.changes.switched)
        await bench.changes.seeAll()
        await bench.changes.refresh()
        XCTAssertFalse(bench.changes.switched)
        // The letters of Git are a matter of their own.
        try folder.write("edited\n")
        await bench.changes.refresh()
        await bench.changes.seeAll()
        bench.refreshGitStatus()
        try await waitUntil { bench.gitStatus?.state(of: file) == .modified }
    }

    /// Of files that may hold keys, of large ones and of those that are no text only that they changed is said.
    func testWhatIsNotKept() async throws {
        let secret = "correct-horse-\(UUID().uuidString)", large = String(repeating: "a line of a large file\n", count: 60_000)
        try folder.write("KEY=\(secret)\n", to: ".env.local")
        try folder.write(large, to: "large.txt")
        try Data([0, 1, 2, 3]).write(to: folder.work.appendingPathComponent("picture.png"))
        let bench = await bench()
        try folder.write("KEY=other\n", to: ".env.local")
        try folder.write(large + "more\n", to: "large.txt")
        try Data([0, 1, 2, 4]).write(to: folder.work.appendingPathComponent("picture.png"))
        await bench.changes.refresh()
        XCTAssertEqual(list(bench).sorted(), [".env.local changed secret", "large.txt changed large", "picture.png changed binary"])
        let kept = AppData.folder.appendingPathComponent("seen")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: kept, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        XCTAssertFalse(files.isEmpty)
        for file in files where !file.hasDirectoryPath { XCTAssertNil(try Data(contentsOf: file).range(of: Data(secret.utf8)), file.path) }

        // A picture is seen like the others.
        await bench.changes.open(try XCTUnwrap(bench.changes.files.first { $0.why == .binary }))
        XCTAssertEqual(bench.focusedStore.lineChanges?.why, .binary)
        await bench.changes.see(bench.focusedStore)
        await bench.changes.refresh()
        XCTAssertFalse(list(bench).contains { $0.hasPrefix("picture") })
    }

    func testLineEndingsAndEncodingsAreNoChange() async throws {
        let text = "一\n二\n三\n"
        let file = try folder.write(text, to: "a.txt")
        let bench = await bench()
        for bytes in [Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8), try XCTUnwrap(TextEncoding.gbk.data(for: text)), Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)] {
            try bytes.write(to: file)
            await bench.changes.refresh()
            XCTAssertEqual(list(bench), [])
        }
    }

    func testDamagedNotesArePutAsideAndSaid() async throws {
        try folder.write("one\n")
        try await SeenHelper.shared.clear()
        let first = await bench()
        first.switchFolder(to: nil)
        // The app is closed, and the notes are damaged in the middle.
        kill(try XCTUnwrap(SeenHelper.shared.pid), SIGKILL)
        let seen = AppData.folder.appendingPathComponent("seen")
        let kept = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: seen, includingPropertiesForKeys: nil).first)
        let journal = kept.appendingPathComponent("journal")
        var lines = try String(contentsOf: journal, encoding: .utf8).components(separatedBy: "\n")
        lines[1] = "{ nothing"
        try lines.joined(separator: "\n").write(to: journal, atomically: true, encoding: .utf8)
        try folder.write("two\n")
        let second = await bench()
        XCTAssertTrue(second.notice?.text.hasPrefix(AppPreferences.shared.t("No se pudo leer lo que habías visto de esta carpeta. Se ha apartado y se empieza de nuevo desde ahora.")) == true, second.notice?.text ?? "-")
        XCTAssertEqual(list(second), [], "it starts from now")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: seen.path).count, 2, "nothing is thrown away")
    }

    /// The helper dies while a window is open: that is said there, and the list goes on.
    func testTheWindowSaysThatTheHelperStopped() async throws {
        try folder.write("one\n")
        let bench = await bench()
        SeenHelper.shared.tell = DocumentRouter.heard
        defer { SeenHelper.shared.tell = { _ in } }
        kill(try XCTUnwrap(SeenHelper.shared.pid), SIGKILL)
        try await waitUntil { bench.notice?.text == AppPreferences.shared.t("El programa que sigue los cambios se cerró solo y se ha vuelto a abrir.") }
        try folder.write("two\n")
        await bench.changes.refresh()
        XCTAssertEqual(list(bench), ["note.md changed 1"])
    }

    /// Nothing can be followed: that is said once, not with every save.
    func testThatNothingIsFollowedIsSaidOnce() async throws {
        let bench = await bench()
        bench.notify("before")
        for code in ["stopped", "closed"] { bench.changes.heard(.unwritten(SeenHelper.Failure(code: code, message: "x"))) }
        XCTAssertEqual(bench.notice?.text, "before", "that it stopped was said on its own")
        let locked = SeenHelper.News.unwritten(SeenHelper.Failure(code: "locked", message: "x"))
        bench.changes.heard(locked)
        XCTAssertTrue(bench.notice?.text.contains(AppPreferences.shared.t("Otra copia de DocDazi ya los está siguiendo.")) == true, bench.notice?.text ?? "-")
        bench.notify("after")
        bench.changes.heard(locked)
        XCTAssertEqual(bench.notice?.text, "after")
        await bench.changes.refresh()
        bench.changes.heard(locked)
        XCTAssertNotEqual(bench.notice?.text, "after", "it had worked again in between")
    }

    func testClearingStartsFromNow() async throws {
        try folder.write("one\n")
        let bench = await bench()
        try folder.write("two\n")
        await bench.changes.refresh()
        XCTAssertEqual(list(bench).count, 1)
        try await SeenHelper.shared.clear()
        await bench.changes.forgotten()
        XCTAssertEqual(list(bench), [])
        XCTAssertFalse(bench.changes.finished)
    }
}

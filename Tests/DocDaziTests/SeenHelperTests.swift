import XCTest
@testable import DocDazi

/// The helper as a program: it starts, answers, ends with the app, and is started again when it stops by itself.
final class SeenHelperTests: XCTestCase {
    private var folder: SeenFolder!
    private var helper: SeenHelper { folder.helper }
    private var news: [String] = []

    override func setUpWithError() throws {
        folder = try SeenFolder()
        // That there may be something new about remarks it says whenever it starts: these tests are about the program itself.
        helper.tell = { [unowned self] in if case .notesChanged = $0 { return }; self.news.append("\($0)") }
    }
    override func tearDown() { folder?.remove() }

    private func isRunning(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }
    private func unseen(_ helper: SeenHelper? = nil) async throws -> [String] {
        try await (helper ?? self.helper).unseenFiles(in: folder.work).files.map { "\($0.url.lastPathComponent) \($0.state)" }
    }
    /// The helper of the next start of the app, with the same data.
    private func next() -> SeenHelper {
        let next = SeenHelper(program: SeenHelper.bundled, data: folder.root.appendingPathComponent("data"))
        addTeardownBlock { next.finish() }
        return next
    }

    func testAnswersAndEndsWithTheApp() async throws {
        let size = try await helper.size()
        XCTAssertEqual(size, 0)
        let pid = try XCTUnwrap(helper.pid)
        XCTAssertTrue(isRunning(pid))
        helper.finish()
        XCTAssertFalse(isRunning(pid))
        do { _ = try await helper.size(); XCTFail("it is closed") } catch { XCTAssertEqual((error as? SeenHelper.Failure)?.code, "closed") }
        XCTAssertEqual(news, [], "an end that was asked for is no news")
    }

    @MainActor
    func testStoppedItIsStartedAgainAndTold() async throws {
        try folder.write("one\n")
        _ = try await unseen()
        try folder.write("two\n")
        let pid = try XCTUnwrap(helper.pid)
        kill(pid, SIGKILL)
        try await waitUntil { !self.news.isEmpty }
        XCTAssertEqual(news, ["stopped(again: true)"])
        let found = try await unseen()
        XCTAssertEqual(found, ["note.md changed"], "what was seen is still known")
        XCTAssertNotEqual(helper.pid, pid)
    }

    /// The document is saved every second: what keeps it from being noted is told once, and again only after it had worked.
    @MainActor
    func testWhatCannotBeNotedIsToldOnce() async throws {
        let file = try folder.write("one\n"), program = folder.root.appendingPathComponent("docdazi")
        let helper = SeenHelper(program: program, data: folder.root.appendingPathComponent("data"))
        addTeardownBlock { helper.finish() }
        var told = 0
        helper.tell = { if case .unwritten = $0 { told += 1 } }
        func save() async throws -> Bool {
            let text = Data("saved \(UUID())\n".utf8)
            try text.write(to: file)
            do { _ = try await helper.saved(text, at: file, based: nil).value; return true } catch { return false }
        }
        for round in 1...2 {
            for _ in 0..<4 { let noted = try await save(); XCTAssertFalse(noted, "there is no program") }
            try FileManager.default.createSymbolicLink(at: program, withDestinationURL: SeenHelper.bundled)
            let noted = try await save()
            XCTAssertTrue(noted)
            try await waitUntil { told >= round }
            XCTAssertEqual(told, round)
            try FileManager.default.removeItem(at: program)
            kill(try XCTUnwrap(helper.pid), SIGKILL)
            try await waitUntil { helper.pid == nil }
        }
    }

    @MainActor
    func testStoppingAgainAndAgainItIsLeftAlone() async throws {
        for count in 1...4 {
            _ = try await helper.size()
            kill(try XCTUnwrap(helper.pid), SIGKILL)
            try await waitUntil { self.news.count == count }
        }
        XCTAssertEqual(news.last, "stopped(again: false)")
        do { _ = try await helper.size(); XCTFail("it was given up") } catch { XCTAssertEqual((error as? SeenHelper.Failure)?.code, "stopped") }
        // Switching the setting on tries once more.
        try await helper.track(true)
        _ = try await helper.size()
    }

    func testSwitchedOffAndOnTheListComesBack() async throws {
        try folder.write("one\n")
        _ = try await unseen()
        try folder.write("two\n")
        try await helper.track(false)
        let off = try await unseen()
        XCTAssertEqual(off, [])
        try await helper.track(true)
        let on = try await unseen()
        XCTAssertEqual(on, ["note.md changed"])
        // What is kept can be deleted while it is off.
        try await helper.track(false)
        try await helper.clear()
        let size = try await helper.size()
        XCTAssertEqual(size, 0)
        try await helper.track(true)
        let anew = try await unseen()
        XCTAssertEqual(anew, [])
    }

    /// What cannot be started is said, for a save too: it was written, but not noted.
    @MainActor
    func testAMissingProgramIsSaid() async throws {
        let none = SeenHelper(program: folder.root.appendingPathComponent("nothing"), data: folder.root.appendingPathComponent("other"))
        none.tell = { self.news.append("\($0)") }
        do { _ = try await none.size(); XCTFail("there is none") } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        let file = try folder.write("one\n")
        let note = none.saved(Data("one\n".utf8), at: file, based: nil)
        let result = await note.result
        XCTAssertThrowsError(try result.get())
        try await waitUntil { !self.news.isEmpty }
        XCTAssertTrue(news[0].hasPrefix("unwritten"))
    }

    func testOnlyOneAppHasTheData() async throws {
        _ = try await helper.size()
        do { _ = try await next().size(); XCTFail("the first has it") } catch { XCTAssertEqual((error as? SeenHelper.Failure)?.code, "locked") }
    }

    // MARK: Writing first, noting after

    /// The helper dies while a save waits to be noted: it is noted once it is back.
    @MainActor
    func testASaveOutlivesTheHelper() async throws {
        let file = try folder.write("one\n")
        _ = try await unseen()
        let pid = try XCTUnwrap(helper.pid)
        kill(pid, SIGSTOP)
        let based = helper.hash(Data("one\n".utf8))
        try folder.write("mine\n")
        kill(pid, SIGCONT)
        _ = try await based.value
        kill(pid, SIGSTOP)
        let note = helper.saved(Data("mine\n".utf8), at: file, based: based)
        try await Task.sleep(nanoseconds: 100_000_000)
        kill(pid, SIGKILL)
        let name = try await note.value
        let same = try await helper.hash(Data("mine\n".utf8)).value
        XCTAssertEqual(name, same)
        let found = try await unseen()
        XCTAssertEqual(found, [])
        XCTAssertEqual(news, ["stopped(again: true)"])
    }

    /// The app ends right after a save: what was asked for by then is noted before it is gone.
    func testASaveOutlivesTheApp() async throws {
        let file = try folder.write("one\n")
        _ = try await unseen()
        var last = helper.hash(Data("one\n".utf8))
        for count in 0..<20 {
            let bytes = Data("mine \(count)\n".utf8)
            try bytes.write(to: file, options: .atomic)
            last = helper.saved(bytes, at: file, based: last)
        }
        helper.finish()
        let found = try await unseen(next())
        XCTAssertEqual(found, [])
    }

    /// The app dies between the write and the note. The file is as it was saved, and shows as a change: nothing is
    /// ever taken as seen that is not in the file.
    func testDyingBetweenTheWriteAndTheNoteLeavesAChange() async throws {
        let file = try folder.write("one\n")
        _ = try await unseen()
        try Data("mine\n".utf8).write(to: file, options: .atomic)
        kill(try XCTUnwrap(helper.pid), SIGKILL)
        helper.finish()
        let again = next()
        let found = try await unseen(again)
        XCTAssertEqual(found, ["note.md changed"])
        let compared = try await again.compare(file, in: folder.work, hash: again.hash(Data("mine\n".utf8)).value, text: nil)
        XCTAssertEqual(compared.old, "one\n")
    }

    /// A save on top of a change that was not looked at does not hide it.
    func testASaveOverAnUnseenChangeStaysToBeSeen() async throws {
        let file = try folder.write("one\ntwo\n")
        _ = try await unseen()
        let theirs = Data("one\nTWO\n".utf8), both = Data("ONE\nTWO\n".utf8)
        try theirs.write(to: file)
        let based = helper.hash(theirs)
        try both.write(to: file)
        let name = try await helper.saved(both, at: file, based: based).value
        let found = try await helper.unseenFiles(in: folder.work).files
        XCTAssertEqual(found.map(\.count), [1])
        let compared = try await helper.compare(file, in: folder.work, hash: name, text: nil)
        XCTAssertEqual(compared.old, "one\ntwo\n")
    }
}

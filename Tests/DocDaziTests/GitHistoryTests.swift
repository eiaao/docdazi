import AppKit
import SwiftUI
import XCTest
@testable import DocDazi

/// A repository made for a test, with the helper that reads it, and the tab in a window.
@MainActor
class GitHistoryCase: XCTestCase {
    var folder: SeenFolder!
    var bench: Workbench!
    var window: NSWindow?
    private var shared: SeenHelper!
    let today = Calendar.current.startOfDay(for: Date())

    override func setUp() async throws {
        shared = SeenHelper.shared
        folder = try SeenFolder()
        SeenHelper.shared = folder.helper
        AppPreferences.shared.language = "en"
    }

    override func tearDown() async throws {
        window?.contentView = nil
        window?.close()
        if let bench { bench.switchFolder(to: nil); DocumentRouter.shared.unregister(bench) }
        bench = nil
        AppPreferences.shared.language = "system"
        AppPreferences.shared.clearRecentFolders()
        folder.remove()
        SeenHelper.shared = shared
    }

    /// Whatever settings of Git this Mac has.
    @discardableResult
    func git(_ arguments: String..., at time: Date = Date(), by author: String = "t", input: Data? = nil, fails: Bool = false, in place: URL? = nil) throws -> String {
        let task = Process(), out = Pipe(), stdin = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = ["-C", (place ?? folder.work).path] + anyonesGit + arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": author, "GIT_COMMITTER_NAME": author,
                             "GIT_AUTHOR_DATE": "@\(Int(time.timeIntervalSince1970)) +0000", "GIT_COMMITTER_DATE": "@\(Int(time.timeIntervalSince1970)) +0000"] { environment[key] = value }
        task.environment = environment
        task.standardOutput = out
        task.standardInput = stdin
        if fails { task.standardError = FileHandle.nullDevice }
        try task.run()
        try stdin.fileHandleForWriting.write(contentsOf: input ?? Data())
        try stdin.fileHandleForWriting.close()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        if !fails { XCTAssertEqual(task.terminationStatus, 0, arguments.joined(separator: " ")) }
        return text.trimmingCharacters(in: .newlines)
    }

    @discardableResult
    func commit(_ message: String, _ files: [String: String] = [:], at time: Date? = nil, by author: String = "Ana") throws -> String {
        for (path, text) in files { try folder.write(text, to: path) }
        try git("add", "-A")
        try git("commit", "-q", "--allow-empty", "-m", message, at: time ?? today.addingTimeInterval(-5 * 86_400), by: author)
        return try git("rev-parse", "HEAD")
    }

    /// Many commits of one file at once.
    func importLine(_ count: Int, named name: String, _ text: (Int) -> String) throws {
        var stream = ""
        for index in 0..<count {
            let name = "\(name)\(index)", text = text(index)
            stream += "commit refs/heads/main\ncommitter t <t@example.com> \(Int(today.timeIntervalSince1970) - 10 * 86_400 + index) +0000\ndata \(name.utf8.count)\n\(name)\nM 100644 inline n.md\ndata \(text.utf8.count)\n\(text)\n"
        }
        try git("fast-import", "--quiet", input: Data(stream.utf8))
        try git("reset", "-q", "--hard")
    }

    /// Three days with a merge of two commits, a tag, and something that is not committed.
    func makeSmall() throws {
        let old = today.addingTimeInterval(-5 * 86_400), yesterday = today.addingTimeInterval(-3600)
        try git("init", "-q", "-b", "main")
        try commit("start", ["plan.md": "# Plan\n\none\n", "a.js": "let a = 1\n"], at: old)
        try git("checkout", "-q", "-b", "fix")
        try commit("inner one", ["a.js": "let a = 2\n"], at: old + 10, by: "Codex")
        try commit("inner two", ["a.js": "let a = 3\n"], at: old + 20, by: "Codex")
        try git("checkout", "-q", "main")
        try git("merge", "-q", "--no-ff", "-m", "merge the fix", "fix", at: old + 30)
        try git("tag", "v1")
        try commit("two files", ["b.md": "b\n", "plan.md": "# Plan\n\ntwo\n"], at: yesterday)
        try commit("newest\n\nWhy it was done.", ["plan.md": "# Plan\n\nthree\n"], at: Date() - 1)
        try folder.write("# Plan\n\nfour\n", to: "plan.md")
    }

    /// Opens the tab in a window that nobody sees.
    @discardableResult
    func open(_ place: URL? = nil, of file: URL? = nil, width: CGFloat = 900, height: CGFloat = 600) async throws -> GitHistory {
        bench = Workbench.fresh(on: place ?? folder.work)
        bench.openGitHistory(of: file)
        return try await show(width: width, height: height)
    }

    func show(width: CGFloat = 900, height: CGFloat = 600) async throws -> GitHistory {
        let store = try XCTUnwrap(bench.gitHistory), history = try XCTUnwrap(store.gitHistory)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: GitHistoryView(store: store, history: history))
        window.orderBack(nil)
        self.window = window
        bench.attach(window)
        try await waitUntil { history.isLoaded && (history.shown != nil || history.trouble != nil || history.rows.isEmpty) }
        return history
    }

    /// The list as text: a merge as ○ and what it brought in further in, what is chosen with a star.
    func list(_ history: GitHistory) -> [String] {
        history.rows.map { row in
            let star = row.isChosen ? " *" : ""
            switch row.what {
            case .day(let day): return "# \(day)"
            case .work: return "work" + star
            case .commit(let commit): return (row.wire?.inside == true ? "  " : "") + (commit.isMerge ? "○ " : "") + commit.subject + (row.count.map { " (\($0))" } ?? "") + star
            case .file(let file): return "- \(file.path)" + (file.state == .modified ? "" : " \(file.state)") + star
            case .end: return "end"
            }
        }
    }

    func found(_ subject: String, _ history: GitHistory) throws -> GitLog.Commit {
        try XCTUnwrap(history.rows.lazy.compactMap { row -> GitLog.Commit? in if case .commit(let commit) = row.what, commit.subject == subject { return commit } else { return nil } }.first, subject)
    }

    func choose(_ subject: String, _ history: GitHistory) async throws {
        history.choose(.commit(try found(subject, history)))
        try await waitUntil({ history.files != nil && (history.files!.isEmpty || history.shown?.file == history.file) }, subject)
    }

    func table() throws -> GitHistoryTable.Table {
        func find(_ view: NSView) -> GitHistoryTable.Table? { view as? GitHistoryTable.Table ?? view.subviews.lazy.compactMap(find).first }
        return try XCTUnwrap(window?.contentView.flatMap(find))
    }

    func texts(_ history: GitHistory) -> [String?] { if case .text(let old, let new, _, _)? = history.shown?.content { return [old, new] } else { return [] } }
    func says(_ history: GitHistory) -> String? {
        switch history.shown?.content { case .says(let text)?, .picture(_, let text)?, .pdf(_, let text)?: return text; default: return nil }
    }

    func key(_ character: Int, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let text = String(UnicodeScalar(character)!)
        return try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window!.windowNumber, context: nil,
                                              characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }
}

/// What the tab lists, and going through it.
@MainActor
final class GitHistoryListTests: GitHistoryCase {
    func testTheLineOfABranch() async throws {
        try makeSmall()
        let history = try await open()
        try await waitUntil { history.rows.contains { $0.count != nil } }
        XCTAssertEqual(list(history), ["work", "# today", "newest *", "# yesterday", "two files", "# earlier", "○ merge the fix (2)", "start"])
        XCTAssertEqual(try found("merge the fix", history).tags, ["v1"])
        XCTAssertEqual(try found("newest", history).message, "newest\n\nWhy it was done.")
        XCTAssertEqual(history.name, "main")
        XCTAssertEqual(texts(history), ["# Plan\n\ntwo\n", "# Plan\n\nthree\n"])

        // With several files their names are listed under the commit.
        try await choose("two files", history)
        XCTAssertEqual(Array(list(history)[3...7]), ["# yesterday", "two files *", "- b.md added *", "- plan.md", "# earlier"])
        history.choose(try XCTUnwrap(history.files?.last))
        try await waitUntil { self.texts(history) == ["# Plan\n\none\n", "# Plan\n\ntwo\n"] }

        history.choose(.work)
        try await waitUntil { self.texts(history) == ["# Plan\n\nthree\n", "# Plan\n\nfour\n"] }
        XCTAssertEqual(list(history)[0...1], ["work *", "# today"], "one file: no names")
    }

    func testFilesOfTheSameNameSayWhereTheyAre() async throws {
        XCTAssertEqual(GitHistory.folders(of: ["README.md", "docs/README.md", "src/README.md", "docs/plan.md"]), ["docs/README.md": "docs", "src/README.md": "src"])
        XCTAssertEqual(GitHistory.folders(of: ["a/docs/x.md", "b/docs/x.md", "docs/x.md", "b/c/x.md"]), ["a/docs/x.md": "a/docs", "b/docs/x.md": "b/docs", "docs/x.md": "docs", "b/c/x.md": "c"])
        try git("init", "-q", "-b", "main")
        try commit("one", ["README.md": "a\n", "docs/README.md": "b\n", "docs/plan.md": "c\n"])
        let history = try await open()
        XCTAssertEqual(history.rows.filter { if case .file = $0.what { return true } else { return false } }.map(\.folder), [nil, "docs", nil])
        history.compare(.init(from: .commit(try found("one", history)), to: .present))
        try folder.write("x\n", to: "docs/README.md"); try folder.write("x\n", to: "README.md")
        history.compare(.init(from: .commit(history.chosen.flatMap { if case .commit(let commit) = $0 { return commit } else { return nil } }!), to: .present))
        try await waitUntil { history.rows.map(\.folder) == [nil, "docs"] }
    }

    func testAMergeOpensAndCloses() async throws {
        try makeSmall()
        let history = try await open(), merge = try found("merge the fix", history)
        try await choose("merge the fix", history)
        XCTAssertEqual(texts(history), ["let a = 1\n", "let a = 3\n"], "against its first parent")
        history.toggle(merge)
        try await waitUntil { history.rows.contains { $0.wire?.inside == true } }
        XCTAssertEqual(Array(list(history).suffix(4)), ["○ merge the fix (2) *", "  inner two", "  inner one", "start"])
        try await choose("inner one", history)
        XCTAssertEqual(texts(history), ["let a = 1\n", "let a = 2\n"])
        // Closed, what was chosen inside is not to be seen: the merge is.
        history.toggle(merge)
        XCTAssertEqual(Array(list(history).suffix(2)), ["○ merge the fix (2) *", "start"])
        try await waitUntil { self.texts(history) == ["let a = 1\n", "let a = 3\n"] }
    }

    func testTheLineOfAnOpenMergeRunsBesideTheNamesOfItsFiles() async throws {
        try git("init", "-q", "-b", "main")
        try commit("start", ["a.md": "a\n"])
        try git("checkout", "-q", "-b", "side")
        try commit("inner one", ["b.md": "b\n", "c.md": "c\n"])
        try commit("inner two", ["d.md": "d\n", "e.md": "e\n"])
        try git("checkout", "-q", "main")
        try git("merge", "-q", "--no-ff", "-m", "merge", "side")
        let history = try await open()
        func starts() -> [(at: CGFloat, hasLine: Bool)] {
            history.rows.compactMap { row in if case .file = row.what { return (GitHistoryRow.fileStart(row.wire, isCompared: false), row.wire?.goesOn == true) } else { return nil } }
        }
        XCTAssertEqual(starts().map(\.at), [40, 40, 40, 40])
        history.toggle(try found("merge", history))
        try await waitUntil { history.rows.contains { $0.wire?.inside == true } }
        XCTAssertEqual(starts().filter(\.hasLine).count, 4)
        // A line is two points wide.
        for start in starts() { XCTAssertGreaterThan(start.at, GitHistoryRow.secondLine + 6) }
        let beside = starts()[0].at
        for name in ["inner two", "inner one"] {
            try await choose(name, history)
            XCTAssertEqual(starts().map(\.at), [beside, beside], name)
        }
    }

    /// The time for today and yesterday, the day for what is older, as in the Windows app.
    func testWhatAMergeBroughtInShowsItsTimeUntilItIsOlder() async throws {
        try git("init", "-q", "-b", "main")
        try commit("start", ["a.md": "a\n"])
        try git("checkout", "-q", "-b", "side")
        try commit("inner older", ["b.md": "1\n"], at: today - 86_400 - 3600)
        try commit("inner yesterday", ["b.md": "2\n"], at: today - 3600)
        try commit("inner today", ["b.md": "3\n"], at: today)
        try git("checkout", "-q", "main")
        try git("merge", "-q", "--no-ff", "-m", "merge", "side", at: today)
        let history = try await open()
        history.toggle(try found("merge", history))
        try await waitUntil { history.rows.contains { $0.wire?.inside == true } }
        let shown = history.rows.compactMap { row in if case .commit(let commit) = row.what, row.wire?.inside == true { return "\(commit.subject): \(row.showsDate ? "day" : "time")" } else { return nil } }
        XCTAssertEqual(shown, ["inner today: time", "inner yesterday: time", "inner older: day"])
    }

    func testSearch() async throws {
        try makeSmall()
        let history = try await open(), id = try git("rev-parse", "fix")
        for (text, expected) in [("INNER", ["# earlier", "inner two", "inner one"]), ("codex", ["# earlier", "inner two", "inner one"]), (String(id.prefix(7)), ["# earlier", "inner two"]), ("why it was", ["# today", "newest *"])] {
            history.query = text
            try await waitUntil({ self.list(history) == expected }, "\(text): \(list(history))")
            XCTAssertTrue(history.rows.allSatisfy { $0.wire == nil })
        }
        history.query = "nothing of the kind"
        try await waitUntil { history.isEmpty }
        // One found inside a merge that is closed: back in the line the newest is chosen.
        history.query = "inner two"
        try await waitUntil { history.rows.count == 2 }
        try await choose("inner two", history)
        history.query = ""
        try await waitUntil { self.list(history).contains("newest *") && self.list(history).count == 8 }
    }

    func testBranches() async throws {
        try makeSmall()
        try git("update-ref", "refs/remotes/origin/main", "HEAD~1")
        let history = try await open()
        XCTAssertEqual(history.repository?.branches.map(\.name), ["fix", "main", "origin/main"])
        history.look(at: "fix")
        try await waitUntil { self.list(history).first == "# earlier" && self.texts(history) == ["let a = 2\n", "let a = 3\n"] }
        XCTAssertEqual(list(history), ["# earlier", "inner two *", "inner one", "start"], "what is not committed belongs to the branch that is checked out")
        XCTAssertEqual(history.name, "fix")
        history.look(at: "origin/main")
        try await waitUntil { self.list(history).contains("two files *") }
        history.look(at: "main")
        try await waitUntil { self.list(history).first == "work" }
        XCTAssertNil(history.saved.branch, "the one that is checked out, whichever that is")
    }

    func testTheHistoryOfAFileFollowsItsNames() async throws {
        try git("init", "-q", "-b", "main")
        let text = "# A title\n\nWords enough to be known again.\n"
        try commit("made", ["old.md": text, "other.md": "x\n"])
        try commit("elsewhere", ["other.md": "y\n"])
        try git("mv", "old.md", "新 name.md")
        try commit("renamed", ["other.md": "z\n"])
        try commit("changed", ["新 name.md": text + "More.\n", "other.md": "1\n"])
        let history = try await open(of: folder.work.appendingPathComponent("新 name.md"))
        XCTAssertEqual(list(history), ["# earlier", "changed *", "renamed", "made"])
        XCTAssertEqual(texts(history), [text, text + "More.\n"], "only this file, though the commit has others")
        try await choose("made", history)
        XCTAssertEqual(history.shown?.file.path, "old.md")
        try await choose("renamed", history)
        XCTAssertEqual(history.files?.map(\.path), ["新 name.md"])
        XCTAssertEqual(history.files?.first?.from, "old.md")
        XCTAssertTrue(history.back())
        try await waitUntil { self.list(history).contains("elsewhere") }
        XCTAssertFalse(history.back(), "nothing further back")
    }

    /// Hundreds of commits come while it is scrolled, and what is looked at stays where it is.
    func testMoreComeWithoutAJump() async throws {
        try git("init", "-q", "-b", "main")
        try importLine(900, named: "commit ") { "\($0)" }
        let history = try await open()
        XCTAssertEqual(history.rows.count, 201)
        let table = try table(), clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
        try await waitUntil { table.numberOfRows == 201 }
        while history.rows.count < 901 {
            let before = history.rows.count, place = NSPoint(x: 0, y: table.frame.height - clip.bounds.height - 100)
            clip.scroll(to: place)
            table.enclosingScrollView?.reflectScrolledClipView(clip)
            let row = table.rows(in: table.visibleRect).location, key = history.rows[row].key
            try await waitUntil { history.rows.count > before && table.numberOfRows == history.rows.count }
            guard history.rows.count > before else { return XCTFail("no more came after \(before)") }
            XCTAssertEqual(clip.bounds.minY, place.y, accuracy: 0.5)
            XCTAssertEqual(history.rows[table.rows(in: table.visibleRect).location].key, key)
        }
        XCTAssertEqual(list(history).last, "commit 0")
        XCTAssertEqual(Set(history.rows.map(\.key)).count, 901, "none twice")
    }

    /// What comes in above leaves the place that is looked at; at the very top it is to be seen.
    func testWhatComesAboveMovesNothing() async throws {
        try git("init", "-q", "-b", "main")
        try importLine(150, named: "commit ") { "\($0)" }
        let history = try await open(), table = try table(), clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
        func first() -> String { let row = table.rows(in: table.visibleRect).location; return "\(history.rows[row].key) \(table.rect(ofRow: row).minY - clip.bounds.minY)" }
        func comes(_ name: String) async throws {
            try commit(name, at: Date())
            await history.refresh()
            try await waitUntil { table.numberOfRows == history.rows.count && self.list(history).contains { $0.hasPrefix(name) } }
        }
        clip.scroll(to: NSPoint(x: 0, y: 1234))
        let before = first()
        try await comes("above")
        XCTAssertEqual(first(), before)
        XCTAssertGreaterThan(clip.bounds.minY, 1234)
        clip.scroll(to: .zero)
        try await comes("at the top")
        XCTAssertEqual(clip.bounds.minY, 0)
    }

    func testKeys() async throws {
        try makeSmall()
        let history = try await open(), table = try table()
        window?.makeFirstResponder(table)
        func press(_ character: Int, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try key(character, code, flags)
            if try !history.pressed(event, in: XCTUnwrap(window)) { table.keyDown(with: event) }
        }
        func chosen() -> String? { list(history).last { $0.hasSuffix("*") } }
        try press(NSDownArrowFunctionKey, 125)
        try await waitUntil { chosen() == "- b.md added *" }
        try press(NSDownArrowFunctionKey, 125)
        try await waitUntil { history.cursor == "file b.md" }
        try press(NSDownArrowFunctionKey, 125)
        try await waitUntil { chosen() == "- plan.md *" }
        try press(NSDownArrowFunctionKey, 125)
        XCTAssertEqual(chosen(), "○ merge the fix (2) *", "days are gone over")
        // Right opens what a merge brought in, left closes it.
        try press(NSRightArrowFunctionKey, 124)
        try await waitUntil { history.rows.contains { $0.wire?.inside == true } }
        try press(NSLeftArrowFunctionKey, 123)
        XCTAssertFalse(history.rows.contains { $0.wire?.inside == true })
        try press(NSHomeFunctionKey, 115)
        XCTAssertEqual(chosen(), "work *")
        try press(NSUpArrowFunctionKey, 126)
        XCTAssertEqual(chosen(), "work *")
        // Esc goes back one step at a time.
        history.query = "inner"
        try await waitUntil { history.rows.count == 3 }
        history.compareBranches()
        try press(27, 53)
        XCTAssertNil(history.comparison)
        XCTAssertEqual(history.query, "inner")
        try press(27, 53)
        XCTAssertNil(history.query)
        XCTAssertFalse(try history.pressed(key(27, 53), in: XCTUnwrap(window)), "nothing is left to go back from")
    }

    func testF8GoesToThePlaces() async throws {
        try git("init", "-q", "-b", "main")
        try commit("one", ["a.md": "# T\n\none\n\nsame\n\ntwo\n"])
        try commit("two", ["a.md": "# T\n\nother\n\nsame\n\nthing\n"])
        let history = try await open(), f8 = try key(NSF8FunctionKey, 100), window = try XCTUnwrap(window)
        try await waitUntil { history.page.places.count == 2 }
        var places: [Int?] = [history.page.at]
        for _ in 0..<3 { XCTAssertTrue(history.pressed(f8, in: window)); places.append(history.page.at) }
        XCTAssertTrue(try history.pressed(key(NSF8FunctionKey, 100, .shift), in: window))
        places.append(history.page.at)
        XCTAssertEqual(places, [nil, 0, 1, 0, 1])
        XCTAssertFalse(history.page.text.isEditable)
    }

    /// Going fast through commits: only the last one shows, and no program of Git's goes on.
    func testOnlyTheLastAnswerShows() async throws {
        try git("init", "-q", "-b", "main")
        try importLine(30, named: "c") { "text \($0)\n" }
        let history = try await open()
        var shown: [String] = []
        let watch = history.$shown.sink { [weak history] value in
            guard let history, let value, case .text(_, let new?, _, _) = value.content, case .commit(let commit)? = history.chosen else { return }
            if new != "text \(commit.subject.dropFirst())\n" { shown.append("\(commit.subject): \(new)") }
        }
        defer { watch.cancel() }
        for _ in 0..<3 {
            for index in (0..<30).reversed() {
                history.choose(.commit(try found("c\(index)", history)))
                try await Task.sleep(for: .milliseconds(index % 7))
            }
        }
        try await waitUntil { self.texts(history) == [nil, "text 0\n"] }
        XCTAssertEqual(shown, [], "something old was shown")
        try await waitUntil { self.running() == [] }
        XCTAssertEqual(running(), [])
    }

    /// Going on before a list is there: the one that is late chooses nothing in the next.
    func testALateListChoosesNothing() async throws {
        try makeSmall()
        let history = try await open()
        for wait in [0, 5, 10, 20, 30, 40, 50, 60, 80] {
            history.showHistory(of: "a.js")
            try await Task.sleep(for: .milliseconds(wait))
            var chosen = 0
            let watch = history.$chosen.dropFirst().sink { _ in chosen += 1 }
            history.showHistory(of: nil)
            try await Task.sleep(for: .milliseconds(250))
            watch.cancel()
            XCTAssertEqual(chosen, 1, "after \(wait) ms")
            XCTAssertTrue(list(history).contains("newest *"))
        }
    }

    /// Programs the helper has started and that still run.
    private func running() -> [String] {
        guard let pid = folder.helper.pid, let text = try? GitStatus.run("/usr/bin/pgrep", ["-lP", String(pid)]) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }
}

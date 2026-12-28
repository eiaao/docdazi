import AppKit
import CryptoKit
import PDFKit
import XCTest
@testable import DocDazi

/// Comparing, the menus, and following what happens in the repository.
@MainActor
final class GitHistoryUseTests: GitHistoryCase {
    private func names(_ history: GitHistory) -> [String]? { history.files?.map { "\($0.path) \($0.state)" } }

    func testComparingBranches() async throws {
        try git("init", "-q", "-b", "main")
        try commit("start", ["a.md": "one\n", "b.md": "b\n"])
        try git("branch", "old")
        try git("checkout", "-q", "-b", "topic")
        try commit("topic", ["b.md": "of the topic\n"], at: today - 3600)
        try git("checkout", "-q", "main")
        try commit("main went on", ["a.md": "two\n"], at: today - 1800)
        let history = try await open()
        history.compareBranches()
        try await waitUntil { history.files != nil && self.names(history) == ["b.md modified"] }
        XCTAssertEqual(history.comparison, .init(from: .branch("main"), to: .branch("topic")), "the one worked on last, not the one that is part of main")
        try await waitUntil { self.texts(history) == ["b\n", "of the topic\n"] }
        var all = try XCTUnwrap(history.comparison)
        all.all = true
        history.compare(all)
        try await waitUntil { self.names(history) == ["a.md modified", "b.md modified"] && self.texts(history) == ["two\n", "one\n"] }

        // With the files as they are, also those that are not committed.
        try folder.write("now\n", to: "new.md")
        history.compare(.init(from: .branch("old"), to: .present))
        try await waitUntil { self.names(history) == ["a.md modified", "new.md added"] }
        XCTAssertFalse(history.comparison!.isOfBranches, "there is nothing to switch")
        try folder.write("later\n", to: "new.md")
        history.choose(history.files![1])
        try await waitUntil { self.texts(history) == [nil, "later\n"] }

        history.compare(.init(from: .branch("main"), to: .branch("main")))
        try await waitUntil { history.files?.isEmpty == true && history.shown == nil }
        XCTAssertTrue(history.back())
        try await waitUntil { self.list(history).contains("main went on *") && self.texts(history) == ["one\n", "two\n"] }
    }

    func testTwoWithoutACommonBeginning() async throws {
        try git("init", "-q", "-b", "main")
        try commit("one", ["a.md": "a\n"])
        try git("checkout", "-q", "--orphan", "other")
        try git("rm", "-qrf", ".")
        try commit("two", ["b.md": "b\n"])
        let history = try await open()
        history.compare(.init(from: .branch("main"), to: .branch("other")))
        try await waitUntil { history.isApart && self.names(history) == ["a.md deleted", "b.md added"] && self.texts(history) == ["a\n", nil] }
    }

    func testTwoCommitsTheOlderFirst() async throws {
        try makeSmall()
        let history = try await open(), new = try found("newest", history), old = try found("start", history)
        for (a, b) in [(new, old), (old, new)] {
            history.compare(a, b)
            XCTAssertEqual(history.comparison, .init(from: .commit(old), to: .commit(new)))
        }
        try await waitUntil { self.names(history) == ["a.js modified", "b.md added", "plan.md modified"] }
        let inner = try await history.commits(like: "INNER"), all = try await history.commits(like: " ")
        XCTAssertEqual(inner?.map(\.subject), ["inner two", "inner one"])
        XCTAssertEqual(all?.count, 4)
    }

    func testMenus() async throws {
        try makeSmall()
        let history = try await open()
        try await choose("two files", history)
        let table = try XCTUnwrap(try table().owner)
        try await waitUntil { table.table.numberOfRows == history.rows.count }
        func menu(_ text: String) throws -> NSMenu { try XCTUnwrap(table.menu(XCTUnwrap(list(history).firstIndex { $0.hasPrefix(text) }))) }
        XCTAssertNil(table.menu(0), "what is not committed")
        XCTAssertNil(table.menu(1), "a day")
        XCTAssertEqual(try menu("newest").items.map(\.title), ["Compare with the Files Now", "Compare with Another Commit…", "Copy Commit ID"])
        XCTAssertEqual(try menu("- plan.md").items.map(\.title), ["Open the File as It Is Now", "History of This File", "Save This Version As…"])

        let pasteboard = NSPasteboard.general, kept = pasteboard.string(forType: .string)
        defer { pasteboard.clearContents(); if let kept { pasteboard.setString(kept, forType: .string) } }
        try menu("two files").performActionForItem(at: 2)
        XCTAssertEqual(pasteboard.string(forType: .string), try git("rev-parse", "HEAD~1"))

        try menu("newest").performActionForItem(at: 0)
        XCTAssertEqual(history.comparison?.to, .present)
        try await waitUntil { self.texts(history) == ["# Plan\n\nthree\n", "# Plan\n\nfour\n"] }
        history.back()
        try await choose("two files", history)
        try await waitUntil { table.table.numberOfRows == history.rows.count }
        try menu("- plan.md").performActionForItem(at: 0)
        XCTAssertEqual(bench.focusedStore.source, "# Plan\n\nfour\n")
        XCTAssertNotNil(bench.gitHistory, "beside it")
        try menu("- plan.md").performActionForItem(at: 1)
        try await waitUntil { self.list(history).last == "start" && history.only == "plan.md" && !self.list(history).contains("○ merge the fix") }

        // A file that is there no more is not opened.
        history.back()
        try await waitUntil { history.only == nil && self.list(history).contains { $0.hasPrefix("○ merge the fix") } && self.list(history).contains("newest *") }
        try FileManager.default.removeItem(at: folder.work.appendingPathComponent("b.md"))
        try await choose("two files", history)
        try await waitUntil { table.table.numberOfRows == history.rows.count }
        XCTAssertFalse(try menu("- b.md").items[0].isEnabled)
    }

    func testAVersionIsSavedElsewhere() async throws {
        try makeSmall()
        let history = try await open(), target = folder.root.appendingPathComponent("copy.md"), plan = folder.work.appendingPathComponent("plan.md")
        try await choose("two files", history)
        let file = try XCTUnwrap(history.files?.last)
        var asked = ""
        await history.save(file) { panel in asked = panel.nameFieldStringValue; return nil }
        XCTAssertEqual(asked, "plan.md")
        await history.save(file) { _ in target }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "# Plan\n\ntwo\n")
        // A file that is open is never written over.
        history.openPresent(file)
        XCTAssertEqual(bench.focusedStore.fileURL?.lastPathComponent, "plan.md")
        await history.save(file) { _ in plan }
        XCTAssertEqual(try String(contentsOf: plan, encoding: .utf8), "# Plan\n\nfour\n")
        XCTAssertEqual(bench.notice?.text, "“plan.md” is open. Close it or choose another name.")
        // What is not committed is copied from the disk.
        history.choose(.work)
        try await waitUntil { self.texts(history).last == "# Plan\n\nfour\n" }
        await history.save(try XCTUnwrap(history.files?.first)) { _ in target }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "# Plan\n\nfour\n")
    }

    // MARK: Following

    /// Commits, branches and files that others make show by themselves, and what is read stays.
    func testItFollowsTheRepository() async throws {
        try makeSmall()
        let history = try await open()
        try await waitUntil { !self.bench.isScanningWorkspace }
        func until(_ what: String, line: UInt = #line, _ test: () -> Bool) async throws {
            for _ in 0..<1500 { if test() { return }; try await Task.sleep(for: .milliseconds(10)) }
            XCTFail("\(what): \(list(history))", line: line)
        }
        try await choose("two files", history)
        let shown = history.version
        try git("commit", "-qam", "made elsewhere", at: Date())
        try await until("a commit") { self.list(history).contains("made elsewhere") && !self.list(history).contains("work") }
        XCTAssertTrue(list(history).contains("two files *"))
        XCTAssertEqual(history.version, shown, "the page was left alone")
        try folder.write("# Plan\n\nfive\n", to: "plan.md")
        try await until("an edit") { self.list(history).first == "work" }
        history.choose(.work)
        try await until("the edit") { self.texts(history).last == "# Plan\n\nfive\n" }
        try folder.write("# Plan\n\nsix\n", to: "plan.md")
        try await until("another edit") { self.texts(history).last == "# Plan\n\nsix\n" }
        try git("checkout", "-q", "plan.md")
        try await until("taken back") { self.list(history).first == "# today" && self.list(history).contains("made elsewhere *") }

        history.look(at: "fix")
        try await until("the other branch") { self.list(history).contains("inner two *") }
        try git("branch", "-D", "fix")
        try await until("a branch that is gone") { history.name == "main" && self.list(history).contains("made elsewhere *") }
        try git("checkout", "-q", "-b", "next", "HEAD~1")
        try await until("another branch checked out") { history.name == "next" && !self.list(history).contains("made elsewhere") && self.list(history).contains("newest *") }
        history.compare(.init(from: .branch("next"), to: .branch("main")))
        try await until("the difference") { self.names(history) == ["plan.md modified"] }
        try git("branch", "-D", "main")
        try await until("one side is gone") { history.comparison == nil && self.list(history).contains("newest *") }
    }

    func testItComesBackWithTheWindow() async throws {
        try makeSmall()
        let history = try await open()
        history.look(at: "fix")
        history.showHistory(of: "a.js")
        try await waitUntil { self.list(history) == ["# earlier", "inner two *", "inner one", "start"] }
        XCTAssertFalse(bench.gitHistory!.isWelcome)
        XCTAssertTrue(bench.gitHistory!.isReadOnly)
        let state = try XCTUnwrap(Session.state(of: bench)), kept = try JSONDecoder().decode(type(of: state), from: JSONEncoder().encode(state))
        XCTAssertEqual(kept.panes.first?.tabs.compactMap(\.git), [.init(branch: "fix", file: "a.js")])
        window?.contentView = nil
        bench.switchFolder(to: nil)
        bench.switchFolder(to: folder.work)
        XCTAssertNotNil(bench.gitHistory, "a folder has its tabs again")
        let again = try await show()
        XCTAssertFalse(again === history)
        try await waitUntil { self.list(again) == ["# earlier", "inner two *", "inner one", "start"] }
        // One for a window's folder.
        let plan = folder.work.appendingPathComponent("plan.md")
        bench.open(plan)
        bench.openGitHistory()
        XCTAssertEqual(bench.allStores.filter { $0.gitHistory != nil }.count, 1)
        XCTAssertTrue(bench.focusedStore.gitHistory === again)
        XCTAssertEqual(again.only, "a.js", "it is found again as it was left")
        bench.openGitHistory(of: plan)
        XCTAssertEqual(again.only, "plan.md")
        bench.close(bench.focusedStore)
        XCTAssertNil(bench.gitHistory)
    }

    /// The way in is there for what Git knows.
    func testOnlyFilesOfTheRepositoryHaveAHistory() async throws {
        try makeSmall()
        try folder.write("x", to: "unknown.md")
        bench = Workbench.fresh(on: folder.work)
        try await waitUntil { self.bench.gitStatus != nil }
        XCTAssertTrue(bench.hasGitHistory(folder.work.appendingPathComponent("plan.md")))
        XCTAssertFalse(bench.hasGitHistory(folder.work.appendingPathComponent("unknown.md")))
        XCTAssertFalse(bench.hasGitHistory(folder.root.appendingPathComponent("elsewhere.md")))
    }

    /// All of it is used, and then every byte of the repository is what it was.
    func testNothingIsChanged() async throws {
        try makeSmall()
        try git("gc", "-q")
        func bytes() throws -> [String: String] {
            var found: [String: String] = [:]
            for path in try FileManager.default.subpathsOfDirectory(atPath: folder.work.path) {
                let url = folder.work.appendingPathComponent(path), about = try FileManager.default.attributesOfItem(atPath: url.path)
                let content = about[.type] as? FileAttributeType == .typeRegular ? SHA256.hash(data: try Data(contentsOf: url)).description : ""
                found[path] = "\(content) \(about[.modificationDate]!) \(about[.posixPermissions]!)"
            }
            return found
        }
        // Old enough that Git would like to note anew what it knows of the files.
        try FileManager.default.setAttributes([.modificationDate: Date() - 100], ofItemAtPath: folder.work.appendingPathComponent("a.js").path)
        let before = try bytes()
        let history = try await open()
        for subject in ["two files", "merge the fix", "start"] { try await choose(subject, history) }
        history.toggle(try found("merge the fix", history))
        try await waitUntil { history.rows.contains { $0.wire?.inside == true } }
        try await choose("inner one", history)
        history.choose(.work)
        try await waitUntil { self.texts(history).last == "# Plan\n\nfour\n" }
        history.query = "inner"
        try await waitUntil { history.rows.count == 3 }
        history.query = nil
        history.look(at: "fix")
        try await waitUntil { self.list(history).contains("inner two *") }
        history.compareBranches()
        try await waitUntil { history.files?.isEmpty == true }
        history.compare(.init(from: .branch("fix"), to: .present))
        try await waitUntil { history.files?.count == 2 }
        history.showHistory(of: "plan.md")
        try await waitUntil { history.shown?.file.path == "plan.md" }
        await history.save(try XCTUnwrap(history.shown?.file)) { [folder] _ in folder!.root.appendingPathComponent("out.md") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.root.appendingPathComponent("out.md").path))
        await history.refresh()
        let after = try bytes()
        XCTAssertEqual(Set(before.keys).symmetricDifference(after.keys), [])
        XCTAssertEqual(before.filter { after[$0.key] != $0.value }, [:])
    }
}

/// Repositories and files that have something about them.
@MainActor
final class GitHistoryStatesTests: GitHistoryCase {
    func testNoCommitYet() async throws {
        try git("init", "-q", "-b", "main")
        let history = try await open()
        XCTAssertNil(history.repository?.head)
        XCTAssertEqual(history.name, "main")
        XCTAssertNil(history.trouble)
        XCTAssertEqual(history.rows, [])
        try commit("first", ["a.md": "a\n"])
        await history.refresh()
        try await waitUntil { self.list(history) == ["# earlier", "first *"] }
    }

    func testACommitThatIsCheckedOut() async throws {
        try makeSmall()
        try git("checkout", "-qf", "HEAD~1")
        let history = try await open(), id = try git("rev-parse", "HEAD")
        XCTAssertEqual(history.name, String(id.prefix(7)))
        XCTAssertTrue(list(history).contains("two files *"))
        XCTAssertFalse(list(history).contains("newest"))
        // Another, and back to it.
        history.look(at: "main")
        try await waitUntil { self.list(history).contains("newest *") }
        history.look(at: nil)
        try await waitUntil { self.list(history).contains("two files *") }
    }

    func testAShallowClone() async throws {
        try makeSmall()
        let clone = folder.root.appendingPathComponent("clone")
        try git("clone", "-q", "--depth", "2", "file://" + folder.work.path, clone.path)
        let history = try await open(clone)
        XCTAssertEqual(list(history).suffix(2), ["two files", "end"])
        try await choose("two files", history)
        XCTAssertTrue(history.isCut)
        XCTAssertEqual(history.files, [])
        XCTAssertNil(history.shown)
    }

    func testAFolderInsideARepository() async throws {
        try git("init", "-q", "-b", "main")
        try commit("outside", ["top.md": "t\n"])
        try commit("inside", ["sub/a.md": "a\n", "top.md": "u\n"])
        try commit("outside again", ["top.md": "v\n"])
        try folder.write("w\n", to: "top.md")
        let history = try await open(folder.work.appendingPathComponent("sub"))
        XCTAssertEqual(list(history), ["# earlier", "inside *"])
        XCTAssertEqual(history.files?.map(\.path), ["a.md"])
        XCTAssertEqual(texts(history), [nil, "a\n"])
    }

    func testWhatIsNotText() async throws {
        try git("init", "-q", "-b", "main")
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        for (name, data) in ["p.png": image.representation(using: .png, properties: [:])!, "q.pdf": document.dataRepresentation()!, "r.bin": Data([0, 1, 2, 0]), "s.md": Data(String(repeating: "long line\n", count: 120_000).utf8)] {
            try data.write(to: folder.work.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(atPath: folder.work.appendingPathComponent("t.md").path, withDestinationPath: "s.md")
        try commit("all")
        let head = try git("rev-parse", "HEAD")
        try git("rm", "-q", "p.png")
        try commit("gone")
        try git("update-index", "--add", "--cacheinfo", "160000,\(head),module")
        try git("commit", "-qm", "module", at: today - 5 * 86_400)
        let history = try await open()
        XCTAssertEqual(says(history), "This is another repository inside this one. All that is known is that it changed.")
        try await choose("gone", history)
        XCTAssertEqual(says(history), "This file was deleted. This is what it had")
        guard case .picture? = history.shown?.content else { return XCTFail("a picture") }
        try await choose("all", history)
        var said: [String?] = []
        for file in try XCTUnwrap(history.files) {
            history.choose(file)
            try await waitUntil { history.shown?.file == file }
            said.append(says(history))
        }
        XCTAssertEqual(history.files?.map(\.path), ["p.png", "q.pdf", "r.bin", "s.md", "t.md"])
        XCTAssertEqual(said, ["New file", "New file", "This is not text. All that is known is that it changed.", "This is over 1 MB. All that is known is that it changed.", nil])
        XCTAssertEqual(texts(history), [nil, "s.md"], "a link says where it leads")
        XCTAssertEqual(history.shown?.isLaidOut, false)
    }

    func testItSaysWhyThereIsNothing() async throws {
        let plain = try await open()
        XCTAssertEqual(plain.trouble, "This folder is not in a Git repository.")
        XCTAssertEqual(plain.rows, [])
        try git("init", "-q", "-b", "main")
        try commit("one", ["a.md": "a\n"])
        try Data("[nonsense".utf8).write(to: folder.work.appendingPathComponent(".git/config"))
        await plain.refresh()
        XCTAssertTrue(plain.trouble?.hasPrefix("Git could not answer: ") == true, plain.trouble ?? "-")
        try Data().write(to: folder.work.appendingPathComponent(".git/config"))
        await plain.refresh()
        XCTAssertNil(plain.trouble)
        try await waitUntil { self.list(plain) == ["# earlier", "one *"] }
    }

    func testWithoutTheHelper() async throws {
        try makeSmall()
        let own = SeenHelper.shared
        SeenHelper.shared = SeenHelper(program: folder.root.appendingPathComponent("none"), data: folder.root.appendingPathComponent("no data"))
        defer { SeenHelper.shared = own }
        let history = try await open()
        XCTAssertTrue(history.trouble?.hasPrefix("The part of DocDazi that reads the history does not work: ") == true, history.trouble ?? "-")
        XCTAssertNil(history.shown)
    }
}

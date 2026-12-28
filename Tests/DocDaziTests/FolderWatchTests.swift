import Combine
import XCTest
@testable import DocDazi

/// The tree and the Git letters follow what other programs do, over real folders and repositories.
@MainActor
final class FolderWatchTests: XCTestCase {
    private var root: URL!
    private var benches: [Workbench] = []
    private var watches: [FolderWatch] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("folder-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        benches.forEach { $0.switchFolder(to: nil) }
        benches = []
        watches.forEach { $0.stop() }
        watches = []
        AppPreferences.shared.clearRecentFolders()
        try FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, to path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @discardableResult
    private func git(_ arguments: String..., in folder: String = "") throws -> String {
        try XCTUnwrap(GitStatus.run("/usr/bin/git", ["-C", root.appendingPathComponent(folder).path, "-c", "user.name=t", "-c", "user.email=t@t"] + arguments), arguments.joined(separator: " "))
    }

    private func bench(on folder: String = "") async throws -> Workbench {
        let bench = Workbench(target: DocumentTarget(workspace: root.appendingPathComponent(folder, isDirectory: true), reopensFolderTabs: false))
        benches.append(bench)
        try await until("the first scan") { !bench.isScanningWorkspace }
        return bench
    }

    /// Long enough for a system that is slow to tell: on a busy Mac its file events come seconds late.
    private func until(_ what: String, line: UInt = #line, _ test: () -> Bool) async throws {
        for _ in 0..<2000 where !test() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(test(), what, line: line)
    }

    private func files(_ bench: Workbench) -> [String] {
        func walk(_ nodes: [FileNode], _ folder: String) -> [String] { nodes.flatMap { $0.isDirectory ? walk($0.children ?? [], folder + $0.name + "/") : [folder + $0.name] } }
        return walk(bench.workspaceTree, "")
    }

    private func letter(_ bench: Workbench, _ path: String) -> String? { bench.gitStatus?.state(of: bench.workspace!.resolvingSymlinksInPath().appendingPathComponent(path))?.letter }

    /// What is told of a folder, with the time it came.
    private final class Told {
        var changes: [(change: FolderWatch.Change, at: Date)] = []
        var watch: FolderWatch!
    }

    private func told(of folder: String = "") async throws -> Told {
        let told = Told()
        told.watch = FolderWatch(root.appendingPathComponent(folder)) { [weak told] change in told?.changes.append((change, Date())) }
        // What was written just before may still be on its way; it comes before a file written now.
        try await until("the watch hears") {
            try? write("x", to: (folder.isEmpty ? "" : folder + "/") + "first.md")
            return !told.changes.isEmpty
        }
        try await Task.sleep(for: .milliseconds(1200))
        told.changes = []
        watches.append(told.watch)
        return told
    }

    func testFilesMadeRenamedAndDeletedShowOnTheTree() async throws {
        try write("one", to: "a/b/one.md")
        let bench = try await bench()
        XCTAssertEqual(files(bench), ["a/b/one.md"])
        try write("two", to: "a/b/two.md")
        try await until("made") { files(bench) == ["a/b/one.md", "a/b/two.md"] }
        try FileManager.default.moveItem(at: root.appendingPathComponent("a/b/two.md"), to: root.appendingPathComponent("three.md"))
        try await until("moved") { files(bench) == ["a/b/one.md", "three.md"] }
        try FileManager.default.removeItem(at: root.appendingPathComponent("a"))
        try await until("deleted") { files(bench) == ["three.md"] }
    }

    func testGitLettersFollowEditsStagingCommitsAndBranches() async throws {
        try write("one\n", to: "docs/note.md")
        try git("init", "-q", "-b", "main")
        try git("add", "."); try git("commit", "-qm", "one")
        let bench = try await bench()
        try await until("clean") { bench.gitStatus != nil }
        XCTAssertNil(letter(bench, "docs/note.md"))

        try write("two\n", to: "docs/note.md")
        try await until("edited") { letter(bench, "docs/note.md") == "M" }
        XCTAssertTrue(bench.gitStatus!.containsChanges(bench.gitStatus.map { URL(fileURLWithPath: $0.base) }!.appendingPathComponent("docs")))
        try write("new\n", to: "docs/new.md")
        try await until("made") { letter(bench, "docs/new.md") == "U" }
        try git("add", "docs/new.md")
        try await until("staged") { letter(bench, "docs/new.md") == "A" }
        try git("commit", "-qam", "two")
        try await until("committed") { letter(bench, "docs/new.md") == nil && letter(bench, "docs/note.md") == nil }
        try git("checkout", "-qb", "other", "HEAD~1")
        try await until("another branch") { files(bench) == ["docs/note.md"] }
        try write("*.txt\n", to: ".gitignore")
        try write("x", to: "docs/x.txt")
        try await until("ignored") { bench.gitStatus?.state(of: URL(fileURLWithPath: bench.gitStatus!.base).appendingPathComponent("docs/x.txt")) == .ignored }
    }

    /// Git's records are outside the folder then.
    func testAFolderInsideARepositoryAndALinkedWorkTreeFollowGitToo() async throws {
        try write("a", to: "main/docs/a.md")
        try git("init", "-q", in: "main")
        try git("add", ".", in: "main"); try git("commit", "-qm", "init", in: "main")
        try git("worktree", "add", "-q", root.appendingPathComponent("linked").path, in: "main")
        for folder in ["main/docs", "linked/docs"] {
            let bench = try await bench(on: folder)
            try write("changed", to: folder + "/a.md")
            try await until("edited in \(folder)") { letter(bench, "a.md") == "M" }
            try git("commit", "-qam", "changed", in: folder)
            try await until("committed in \(folder)") { letter(bench, "a.md") == nil }
        }
    }

    /// The marks beside the text are about what was seen, the letters about Git: staging changes only those.
    func testMarksBesideTheTextFollowTheFileAndNotStaging() async throws {
        try write("one\n", to: "note.md")
        try git("init", "-q")
        try git("add", "."); try git("commit", "-qm", "init")
        let bench = try await bench()
        await bench.changes.refresh()
        bench.open(root.appendingPathComponent("note.md"))
        let store = bench.focusedStore
        await store.refreshLineChanges()
        XCTAssertNil(store.lineChanges)
        try write("two\n", to: "note.md")
        try await until("edited") { store.lineChanges?.changes.count == 1 && letter(bench, "note.md") == "M" }
        try git("commit", "-qam", "changed")
        try await until("committed") { letter(bench, "note.md") == nil }
        XCTAssertEqual(store.lineChanges?.changes.count, 1)
    }

    func testReadingTheStateIsNoChange() async throws {
        try write("one", to: "note.md")
        try git("init", "-q")
        try git("add", ".")
        try write("two", to: "note.md")
        let told = try await told()
        for _ in 0..<5 { _ = GitStatus.load(at: root) }
        try await Task.sleep(for: .milliseconds(1000))
        XCTAssertTrue(told.changes.isEmpty, "\(told.changes)")
        try git("add", ".")
        try await until("told") { !told.changes.isEmpty }
        XCTAssertTrue(told.changes.allSatisfy { $0.change == .init(files: false, git: true) }, "\(told.changes)")
    }

    /// The next three hand the watch the paths themselves, so that what is measured is its own waiting and not how
    /// late the system's events are.
    private func hear(_ told: Told, _ path: String) {
        let real = root.resolvingSymlinksInPath().path.replacingOccurrences(of: "/var/", with: "/private/var/", options: .anchored) + "/" + path
        told.watch.queue.async { told.watch.heard(real, 0) }
    }

    func testABurstIsToldAFewTimes() async throws {
        let told = try await told()
        let start = Date()
        for i in 0..<120 { hear(told, "\(i).md"); try await Task.sleep(for: .milliseconds(20)) }
        let most = Int(Date().timeIntervalSince(start)) + 1
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue((2...most).contains(told.changes.count), "told \(told.changes.count) times, at most \(most)")
    }

    func testAFloodInGeneratedFoldersIsToldOnceItIsOver() async throws {
        let told = try await told()
        for i in 0..<60 { hear(told, "a/node_modules/\(i).js"); try await Task.sleep(for: .milliseconds(40)) }
        let last = Date()
        XCTAssertTrue(told.changes.isEmpty, "\(told.changes)")
        try await until("told in the end") { !told.changes.isEmpty }
        XCTAssertGreaterThan(try XCTUnwrap(told.changes.first).at.timeIntervalSince(last), 1.5)
        XCTAssertEqual(told.changes.count, 1)
    }

    func testAFileBesideAFloodDoesNotWait() async throws {
        let told = try await told()
        hear(told, "node_modules/more.js")
        hear(told, "note.md")
        let start = Date()
        try await until("told") { !told.changes.isEmpty }
        XCTAssertLessThan(try XCTUnwrap(told.changes.first).at.timeIntervalSince(start), 1)
    }

    func testRealFilesInGeneratedFoldersAreToldInTheEnd() async throws {
        let told = try await told()
        for i in 0..<300 { try write("x", to: "node_modules/\(i % 9)/\(i).js") }
        try await until("told") { !told.changes.isEmpty }
        XCTAssertEqual(told.changes.first?.change, .init(files: true, git: false))
    }

    /// While something keeps writing, Git is asked now and then, one run at a time, and in the end the tree is right.
    func testContinuousWritingDoesNotPileUpWork() async throws {
        try git("init", "-q")
        let bench = try await bench()
        var looks = 0
        let watching = bench.$gitStatus.dropFirst().sink { _ in looks += 1 }
        defer { watching.cancel() }
        for i in 0..<60 { try write("x", to: "\(i % 7)/\(i).md"); try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertLessThanOrEqual(looks, 6)
        try await until("all there") { files(bench).count == 60 }
    }

    func testAnotherFolderEndsTheWatchOfTheFirst() async throws {
        try write("x", to: "one/a.md"); try write("x", to: "two/b.md")
        let bench = try await bench(on: "one")
        bench.switchFolder(to: root.appendingPathComponent("two"))
        try await until("switched") { files(bench) == ["b.md"] }
        try write("x", to: "one/c.md"); try write("x", to: "two/d.md")
        try await until("the second is followed") { files(bench) == ["b.md", "d.md"] }
    }
}

import XCTest
@testable import DocDazi

/// "Hide Files Ignored by Git", over a real repository and the window model.
@MainActor
final class HideIgnoredTests: XCTestCase {
    private var root: URL!
    private var repo: URL { root.appendingPathComponent("repo", isDirectory: true) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hide-ignored-\(UUID().uuidString)", isDirectory: true)
        let files = [
            ".gitignore": "out/\n*.log\n!keep.log\n", "readme.md": "needle", "tracked.log": "needle", "keep.log": "needle", "debug.log": "needle",
            "out/page.md": "needle", "out/deep/more.md": "needle",
            "docs/.gitignore": "private.md\n", "docs/private.md": "needle", "docs/guide.md": "needle", "private.md": "needle",
            "docs/new/draft.md": "needle", "docs/new/run.log": "needle", "docs/logs/a.log": "needle",
        ]
        for (name, text) in files { try write(text, to: "repo/" + name) }
        try git("init", "-q")
        try git("add", "-f", ".gitignore", "readme.md", "tracked.log", "docs/.gitignore", "docs/guide.md")
    }

    override func tearDownWithError() throws {
        AppPreferences.shared.hidesIgnored = false
        AppPreferences.shared.workspaceFilter = WorkspaceFilter()
        for key in ["workspaceHideIgnored", "workspaceAllFiles", "workspaceShowHidden"] { UserDefaults.standard.removeObject(forKey: key) }
        AppPreferences.shared.clearRecentFolders()
        try FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, to path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func git(_ arguments: String...) throws {
        XCTAssertNotNil(try GitStatus.run("/usr/bin/git", ["-C", repo.path] + arguments), arguments.joined(separator: " "))
    }

    private func bench(on folder: URL) -> Workbench { Workbench(target: DocumentTarget(workspace: folder, reopensFolderTabs: false)) }

    /// Paths of every row, folders with a final "/".
    private func rows(_ bench: Workbench) -> Set<String> {
        func walk(_ nodes: [FileNode], _ folder: String) -> [String] {
            nodes.flatMap { $0.isDirectory ? [folder + $0.name + "/"] + walk($0.children ?? [], folder + $0.name + "/") : [folder + $0.name] }
        }
        return Set(walk(bench.workspaceTree, ""))
    }

    private func wait(for bench: Workbench, _ expected: Set<String>, line: UInt = #line) async throws {
        for _ in 0..<500 where bench.isScanningWorkspace || rows(bench) != expected { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(rows(bench), expected, line: line)
    }

    private let shown: Set<String> = ["readme.md", "tracked.log", "keep.log", "private.md", "docs/", "docs/guide.md", "docs/new/", "docs/new/draft.md"]
    private let ignored: Set<String> = ["debug.log", "docs/private.md", "docs/new/run.log", "docs/logs/", "docs/logs/a.log"]
    /// Not one of the generated folders "Supported Files" leaves out by name.
    private let ignoredFolder: Set<String> = ["out/", "out/page.md", "out/deep/", "out/deep/more.md"]

    func testIgnoredItemsLeaveTheTreeAndBothSearchesAndComeBack() async throws {
        let bench = bench(on: repo)
        try await wait(for: bench, shown.union(ignored).union(ignoredFolder))
        for _ in 0..<500 where bench.gitStatus == nil { try await Task.sleep(for: .milliseconds(10)) }

        AppPreferences.shared.hidesIgnored = true
        bench.showTree()
        XCTAssertEqual(rows(bench), shown, "at once, without another scan")
        let gone = try await WorkspaceFileSearch.matches("more", in: bench.workspaceTree)
        XCTAssertTrue(gone.isEmpty)
        XCTAssertEqual(FolderSearch.search("needle", in: FolderSearch.files(in: bench.workspaceTree)).count, 6)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "workspaceHideIgnored"))

        AppPreferences.shared.hidesIgnored = false
        bench.showTree()
        XCTAssertEqual(rows(bench), shown.union(ignored).union(ignoredFolder))
    }

    func testWorksTogetherWithAllFilesAndHiddenFiles() async throws {
        try write("MZ\u{0}", to: "repo/tool.exe")
        try write("needle", to: "repo/.env.log")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("empty"), withIntermediateDirectories: true)
        AppPreferences.shared.workspaceFilter = WorkspaceFilter(allFiles: true)
        AppPreferences.shared.hidesIgnored = true
        try await wait(for: bench(on: repo), shown.union(["tool.exe", "empty/"]))
        AppPreferences.shared.workspaceFilter = WorkspaceFilter(allFiles: false, showHidden: true)
        try await wait(for: bench(on: repo), shown.union([".gitignore", "docs/.gitignore"]))
    }

    func testFolderInsideARepository() async throws {
        AppPreferences.shared.hidesIgnored = true
        try await wait(for: bench(on: repo.appendingPathComponent("docs")), ["guide.md", "new/", "new/draft.md"])
    }

    func testFoldersLeftWithNothingToShowGoInSupportedFilesOnly() async throws {
        // A tracked file "Supported Files" does not list, beside an ignored one that it does.
        try write("MZ\u{0}", to: "repo/tools/setup.exe")
        try write("needle", to: "repo/tools/setup.log")
        try git("add", "tools/setup.exe")
        AppPreferences.shared.hidesIgnored = true
        try await wait(for: bench(on: repo), shown)
        AppPreferences.shared.workspaceFilter = WorkspaceFilter(allFiles: true)
        try await wait(for: bench(on: repo), shown.union(["tools/", "tools/setup.exe"]))
    }

    func testIgnoredFilesAreNeverShownWhileAFolderOpens() async throws {
        AppPreferences.shared.hidesIgnored = true
        let bench = bench(on: repo)
        var seen: [Set<String>] = []
        let watching = bench.$workspaceTree.sink { _ in DispatchQueue.main.async { seen.append(self.rows(bench)) } }
        defer { watching.cancel() }
        try await wait(for: bench, shown)
        XCTAssertTrue(seen.allSatisfy { $0.isDisjoint(with: ignored.union(ignoredFolder)) })
    }

    func testChangedRulesCountWithTheNextGitStatusAndOpenTabsStay() async throws {
        AppPreferences.shared.hidesIgnored = true
        let bench = bench(on: repo)
        bench.open(repo.appendingPathComponent("private.md"))
        try await wait(for: bench, shown)
        try write("out/\n/private.md\n", to: "repo/.gitignore")
        // What a save in the app does.
        bench.refreshGitStatus()
        try await wait(for: bench, shown.subtracting(["private.md"]).union(["debug.log", "docs/new/run.log", "docs/logs/", "docs/logs/a.log"]))
        XCTAssertEqual(bench.focusedStore.fileURL?.lastPathComponent, "private.md")
    }

    func testAnIgnoredWorkingFolderShowsEverything() async throws {
        AppPreferences.shared.hidesIgnored = true
        for (folder, files) in [("out", ["page.md", "deep/", "deep/more.md"]), ("out/deep", ["more.md"])] as [(String, Set<String>)] {
            let bench = bench(on: repo.appendingPathComponent(folder))
            try await wait(for: bench, files)
            XCTAssertEqual(bench.gitStatus?.canHideIgnored, false, "the option is not available")
        }
        let whole = bench(on: repo)
        try await wait(for: whole, shown)
        XCTAssertEqual(whole.gitStatus?.canHideIgnored, true)
    }

    func testPlainFolderShowsEverything() async throws {
        try write("*.md\n", to: "plain/.gitignore")
        try write("needle", to: "plain/note.md")
        AppPreferences.shared.hidesIgnored = true
        let bench = bench(on: root.appendingPathComponent("plain"))
        try await wait(for: bench, ["note.md"])
        XCTAssertNil(bench.gitStatus)
    }

    func testTheOptionIsOffUntilChosenAndTranslated() {
        XCTAssertFalse(AppPreferences().hidesIgnored)
        AppPreferences.shared.hidesIgnored = true
        XCTAssertTrue(AppPreferences().hidesIgnored)
        let names = ["zh-Hans", "en", "es"].map { ReaderLanguage.text("Ocultar archivos ignorados por Git", language: $0) }
        XCTAssertEqual(names, ["隐藏 Git 忽略的文件", "Hide Files Ignored by Git", "Ocultar archivos ignorados por Git"])
    }
}

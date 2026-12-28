import AppKit
import SwiftUI
import XCTest
@testable import DocDazi

/// Names and paths matched in a tree, as the search box has them matched.
enum WorkspaceFileSearch {
    struct Match: Identifiable {
        let file: FileNode, folder: String
        var id: URL { file.url }
    }

    private struct Files: Encodable { let list = "w", version = 1, files: [String] }
    private struct Find: Encodable { let list = "w", version = 1, filter: FileFilter, query: String, regex: Bool }
    struct Answer: Decodable { let hits: [FilteredFiles.Hit]?, wrong: String? }

    static func matches(_ query: String, in tree: [FileNode]) async throws -> [Match] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let folder = try SeenFolder(), list = FilteredFiles.List(tree, version: 1)
        defer { folder.remove() }
        let found = try await find(query, regex: false, FileFilter(), in: list.paths, folder.helper)
        return try XCTUnwrap(found.hits).map { Match(file: list.files[$0.place].node, folder: list.files[$0.place].folder) }
    }

    static func find(_ query: String, regex: Bool, _ filter: FileFilter, in files: [String], _ helper: SeenHelper) async throws -> Answer {
        let _: SeenHelper.Nothing? = try await helper.ask("list_files", Files(files: files))
        return try await helper.ask("find_files", Find(filter: filter, query: query, regex: regex))
    }
}

/// The filter of the tree and the search box, over real folders, the real helper and the window model.
@MainActor
final class FileFilterTests: XCTestCase {
    private var folder: SeenFolder!
    private var before: SeenHelper!
    private let filters = FileFilters.shared

    override func setUpWithError() throws {
        folder = try SeenFolder()
        before = SeenHelper.shared
        SeenHelper.shared = folder.helper
        filters.clear()
        for path in ["README.md", "docs/plan.md", "docs/notes/plan-b.md", "docs/report.pdf", "data/sales.csv", "src/plan/export.js",
                     "src/plan/export.test.js", "src/main.ts", "media/intro.mp4"] {
            try folder.write("needle in \(path)\n", to: path)
        }
    }

    override func tearDown() async throws {
        filters.clear()
        AppPreferences.shared.workspaceFilter = WorkspaceFilter()
        AppPreferences.shared.hidesIgnored = false
        AppPreferences.shared.clearRecentFolders()
        for key in ["fileFilters", "fileFiltersUnread", "workspaceHideIgnored", "workspaceAllFiles", "workspaceShowHidden"] { UserDefaults.standard.removeObject(forKey: key) }
        SeenHelper.shared = before
        folder.remove()
    }

    private func paths(_ tree: [FileNode]) -> [String] { FilteredFiles.List(tree, version: 0).paths }
    private func open() async throws -> Workbench {
        let bench = Workbench.fresh(on: folder.work)
        try await waitUntil({ !bench.isScanningWorkspace && !bench.files.isWaiting && bench.files.total > 0 })
        return bench
    }
    private func wait(_ bench: Workbench, _ expected: [String], line: UInt = #line) async throws {
        try await waitUntil({ paths(bench.workspaceTree) == expected }, "\(paths(bench.workspaceTree))", line: line)
    }
    private func found(_ bench: Workbench) -> [String] {
        bench.files.found.map { found in found.hits?.map { hit in found.file(hit).node.name } ?? ["wrong"] } ?? []
    }

    // MARK: The shared table of cases

    private struct Case: Decodable {
        let query: String?, types: [FileGroup]?, extensions: [String]?, rule: String?, regex: Bool?, hidden: [String]?, rule_regex: Bool?
        let files: [String]?, wrong: String?, why: String?
        func filter(regex: Bool) -> FileFilter { FileFilter(types: types ?? [], extensions: extensions ?? [], rule: rule ?? "", regex: regex, hidden: hidden ?? []) }
    }
    private struct Group: Decodable { let files: [String], find: [Case], filter: [Case] }
    private struct Filter: Encodable { let list = "w", version = 1, filter: FileFilter }
    private struct Filtered: Decodable { let files: [Int]?, wrong: String? }

    /// Marks as the rows draw them, written as [ ].
    private func marked(_ text: String, _ parts: [Int]) -> String {
        AttributedString(text, marking: parts, .yellow).runs.reduce("") { result, run in
            let own = String(AttributedString(text)[run.range].characters)
            return result + (run.backgroundColor == nil ? own : "[\(own)]")
        }
    }

    func testTheSharedCases() async throws {
        let table = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../desktop/tests/filter-cases.json")
        var count = 0
        for group in try JSONDecoder().decode([Group].self, from: Data(contentsOf: table)) {
            for one in group.find {
                let answer = try await WorkspaceFileSearch.find(one.query!, regex: one.regex ?? false, one.filter(regex: one.rule_regex ?? false), in: group.files, folder.helper)
                let hits = answer.hits?.map { hit in
                    let path = group.files[hit.place], cut = path.lastIndex(of: "/")
                    let before = cut.map { marked(String(path[..<$0]), hit.folder) + "/" } ?? ""
                    return before + marked(cut.map { String(path[path.index(after: $0)...]) } ?? path, hit.name)
                }
                XCTAssertEqual(hits, one.files, "\(one.query!) \(one.why ?? "")")
                XCTAssertEqual(answer.wrong, one.wrong, one.query!)
                count += 1
            }
            for one in group.filter {
                let answer: Filtered = try await folder.helper.ask("filter_files", Filter(filter: one.filter(regex: one.regex ?? false)))
                XCTAssertEqual(answer.files?.map { group.files[$0] }, one.files, "\(one.rule ?? "") \(one.why ?? "")")
                XCTAssertEqual(answer.wrong, one.wrong, one.rule ?? "")
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 70)
    }

    // MARK: The tree

    func testTypesExtensionsRuleAndHiddenFoldersNarrowTheTree() async throws {
        let bench = try await open(), all = paths(bench.workspaceTree)
        XCTAssertEqual(all.count, 9)
        XCTAssertNil(bench.files.shown)
        var scans = 0
        let watching = bench.$isScanningWorkspace.dropFirst().sink { if $0 { scans += 1 } }
        defer { watching.cancel() }

        filters.change(in: folder.work) { $0.types = [.documents] }
        try await wait(bench, ["docs/notes/plan-b.md", "docs/plan.md", "README.md"])
        filters.change(in: folder.work) { $0.extensions = ["csv"] }
        try await wait(bench, ["data/sales.csv", "docs/notes/plan-b.md", "docs/plan.md", "README.md"])
        XCTAssertEqual(bench.workspaceTree.map(\.name), ["data", "docs", "README.md"], "no folder without a file")
        filters.change(in: folder.work) { $0.rule = "！readme*，!sales" }
        try await wait(bench, ["docs/notes/plan-b.md", "docs/plan.md"])
        filters.change(in: folder.work) { $0.hidden = ["docs/notes"] }
        try await wait(bench, ["docs/plan.md"])
        XCTAssertEqual(bench.files.shown, 1)
        XCTAssertEqual(bench.files.total, 9)

        filters.end(in: folder.work)
        try await wait(bench, all)
        XCTAssertNil(bench.files.shown)
        XCTAssertEqual(scans, 0, "the disk is not read for it")
    }

    func testNothingFits() async throws {
        let bench = try await open()
        filters.change(in: folder.work) { $0.rule = "nowhere" }
        try await wait(bench, [])
        XCTAssertEqual(bench.files.shown, 0)
        XCTAssertEqual(bench.files.total, 9)
    }

    func testTheFilterStaysWhenFilesChangeOnDisk() async throws {
        let bench = try await open()
        filters.change(in: folder.work) { $0.types = [.tables] }
        try await wait(bench, ["data/sales.csv"])
        try folder.write("a,b\n", to: "data/more.csv")
        try folder.write("more\n", to: "docs/more.md")
        bench.refreshWorkspace()
        try await wait(bench, ["data/more.csv", "data/sales.csv"])
        try await waitUntil({ bench.files.total == 11 })
    }

    func testItWorksWithAllFilesHiddenFilesAndGit() async throws {
        try folder.write("x\n", to: ".github/ci.yml")
        try folder.write("x\n", to: "build/made.js")
        try folder.write("src/main.ts\n", to: ".gitignore")
        _ = try GitStatus.run("/usr/bin/git", ["-C", folder.work.path, "init", "-q"])
        filters.change(in: folder.work) { $0.types = [.code] }
        let bench = try await open(), plain = ["src/plan/export.js", "src/plan/export.test.js", "src/main.ts"]
        try await wait(bench, plain)
        AppPreferences.shared.workspaceFilter = WorkspaceFilter(allFiles: true, showHidden: true)
        bench.refreshWorkspace()
        try await waitUntil({ paths(bench.workspaceTree).contains("build/made.js") && paths(bench.workspaceTree).contains(".github/ci.yml") })
        AppPreferences.shared.workspaceFilter = WorkspaceFilter()
        bench.refreshWorkspace()
        try await wait(bench, plain)
        try await waitUntil({ bench.gitStatus != nil })
        AppPreferences.shared.hidesIgnored = true
        bench.showTree()
        try await wait(bench, Array(plain.prefix(2)))
        try await waitUntil({ bench.files.total == 8 }, "counts are of what would be shown without the filter")
    }

    func testFilesTheFilterLeavesOutAreNeverShownWhileAFolderOpens() async throws {
        filters.change(in: folder.work) { $0.types = [.tables] }
        let bench = Workbench.fresh(on: folder.work)
        var seen: Set<String> = []
        let watching = bench.$workspaceTree.sink { seen.formUnion(self.paths($0)) }
        defer { watching.cancel() }
        XCTAssertTrue(bench.files.isWaiting)
        try await wait(bench, ["data/sales.csv"])
        XCTAssertEqual(seen, ["data/sales.csv"])
    }

    func testAnEmptyFolderWithAFilterIsNotWaitedFor() async throws {
        let empty = folder.root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        filters.change(in: empty) { $0.types = [.tables] }
        let bench = Workbench.fresh(on: empty)
        try await waitUntil({ !bench.isScanningWorkspace && !bench.files.isWaiting })
        XCTAssertEqual(bench.files.shown, 0)
    }

    // MARK: What follows the filter and what does not

    func testSearchQuickOpenAndSearchInTheFolderFollowTheFilter() async throws {
        let bench = try await open()
        bench.files.query = "plan"
        try await waitUntil({ found(bench) == ["plan-b.md", "plan.md", "export.js", "export.test.js"] })
        XCTAssertEqual(bench.files.found?.filtered, false)
        filters.change(in: folder.work) { $0.types = [.code]; $0.rule = "!*.test.*" }
        try await waitUntil({ found(bench) == ["export.js"] }, "\(found(bench))")
        XCTAssertEqual(bench.files.found?.filtered, true)
        try await wait(bench, ["src/plan/export.js", "src/main.ts"])
        XCTAssertEqual(FolderSearch.openable(in: bench.workspaceTree).map(\.lastPathComponent), ["export.js", "main.ts"])
        XCTAssertEqual(FolderSearch.search("needle", in: FolderSearch.files(in: bench.workspaceTree)).count, 2)
    }

    func testChangesLinksAndFilesOpenedAnotherWayDoNotFollowIt() async throws {
        let bench = try await open()
        filters.change(in: folder.work) { $0.types = [.tables] }
        try await wait(bench, ["data/sales.csv"])
        try await bench.changes.refresh()
        try folder.write("changed\n", to: "docs/plan.md")
        await bench.changes.refresh()
        XCTAssertEqual(bench.changes.files.map(\.url.lastPathComponent), ["plan.md"])
        let plan = folder.work.appendingPathComponent("docs/plan.md")
        bench.open(plan)
        XCTAssertEqual(bench.focusedStore.fileURL?.lastPathComponent, "plan.md")
        XCTAssertNotNil(WikiLinks.resolve("plan-b", from: plan, in: FolderSearch.files(in: bench.unfilteredTree)))
        // Not found it would offer to make the note anew.
        bench.focusedStore.openWikiLink("plan-b")
        XCTAssertEqual(bench.focusedStore.fileURL?.lastPathComponent, "plan-b.md")
        XCTAssertEqual(paths(bench.workspaceTree), ["data/sales.csv"])
    }

    // MARK: The search box

    func testReturnRightAfterTypingOpensWhatWasTyped() async throws {
        let bench = try await open()
        bench.files.query = "s"
        bench.files.query = "sales"
        let first = await bench.files.first()
        XCTAssertEqual(first?.name, "sales.csv")
        bench.files.query = "intro"
        let next = await bench.files.first()
        XCTAssertEqual(next?.name, "intro.mp4")
    }

    func testAnUnfinishedExpressionIsSaidAndIsNoTrouble() async throws {
        let bench = try await open()
        bench.files.regex = true
        bench.files.query = "^docs/("
        try await waitUntil({ found(bench) == ["wrong"] })
        XCTAssertNil(bench.files.trouble)
        let none = await bench.files.first()
        XCTAssertNil(none)
        bench.files.query = "^docs/(plan|report)"
        try await waitUntil({ found(bench) == ["plan.md", "report.pdf"] }, "\(found(bench))")
        bench.files.regex = false
        try await waitUntil({ found(bench).isEmpty && bench.files.found?.regex == false })
        bench.files.query = ""
        XCTAssertNil(bench.files.found)
    }

    // MARK: Saved filters

    func testSavedFiltersAreForAllFoldersAndEachRemembersItsOwn() throws {
        let one = URL(fileURLWithPath: "/w/one", isDirectory: true), two = URL(fileURLWithPath: "/w/two", isDirectory: true)
        let docs = FileFilter(types: [.documents], rule: "!draft")
        filters.save(docs, as: "Docs", replacing: nil, in: one)
        filters.use(filters.saved[0], in: two)
        filters.change(in: two) { $0.hidden.append("old") }
        XCTAssertNil(filters.used(in: two).name, "changed it is no saved one any more")
        filters.use(filters.saved[0], in: two)
        filters.end(in: one)
        // After a restart.
        var next = FileFilters()
        XCTAssertEqual(next.saved, [.init(name: "Docs", filter: docs)])
        XCTAssertEqual(next.used(in: one), .init())
        XCTAssertEqual(next.used(in: two), .init(filter: docs, name: "Docs"))

        XCTAssertTrue(filters.isTaken("Docs", besides: nil))
        XCTAssertFalse(filters.isTaken("Docs", besides: "Docs"))
        let more = FileFilter(types: [.documents, .pdf])
        filters.save(more, as: "Papers", replacing: "Docs", in: one)
        XCTAssertEqual(filters.saved.map(\.name), ["Papers"])
        XCTAssertEqual(filters.used(in: two), .init(filter: more, name: "Papers"), "in every folder that uses it")
        filters.delete("Papers")
        next = FileFilters()
        XCTAssertEqual(next.saved, [])
        XCTAssertEqual(next.used(in: two), .init(filter: more, name: nil), "what is shown stays")
    }

    func testUnreadableFiltersAreSetAside() {
        let data = Data(#"{"saved":[{"name":"A","filter":{"types":["later"]}}],"used":{}}"#.utf8)
        UserDefaults.standard.set(data, forKey: "fileFilters")
        XCTAssertEqual(FileFilters().saved, [])
        XCTAssertEqual(UserDefaults.standard.data(forKey: "fileFiltersUnread"), data)
    }

    func testAWindowGoesBackToTheFilterOfItsFolder() async throws {
        let other = folder.root.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("x\n".utf8).write(to: other.appendingPathComponent("a.md"))
        let bench = try await open()
        filters.change(in: folder.work) { $0.types = [.media] }
        try await wait(bench, ["media/intro.mp4"])
        bench.files.query = "intro"
        bench.switchFolder(to: other)
        XCTAssertEqual(bench.files.query, "")
        try await wait(bench, ["a.md"])
        XCTAssertNil(bench.files.shown)
        bench.switchFolder(to: folder.work)
        try await wait(bench, ["media/intro.mp4"])
    }

    // MARK: The menu

    func testCountsAndWhatIsWritten() async throws {
        filters.save(FileFilter(types: [.pdf]), as: "PDF", replacing: nil, in: folder.work)
        filters.end(in: folder.work)
        let bench = try await open(), files = bench.files
        files.isMenuOpen = true
        try await waitUntil({ files.counts != nil })
        XCTAssertEqual(files.counts?.types, [.documents: 3, .tables: 1, .code: 3, .pictures: 0, .pdf: 1, .media: 1])
        XCTAssertEqual(files.counts?.extensions.map(\.name), ["md", "js", "csv", "mp4", "pdf", "ts"])
        XCTAssertEqual(files.count(of: filters.saved[0]), 1)
        files.draft = .init()
        try await waitUntil({ files.draftFits == .files(9) })
        files.draft?.filter.rule = "docs/**/*.md, !docs/notes/"
        try await waitUntil({ files.draftFits == .files(1) })
        files.draft?.filter.regex = true
        files.draft?.filter.rule = "("
        try await waitUntil({ files.draftFits == .wrong })
        XCTAssertNil(files.trouble)
        files.isMenuOpen = false
        XCTAssertNil(files.draft)
    }

    // MARK: The helper

    func testWithoutTheHelperTheTreeIsShownAndItIsSaidWhy() async throws {
        SeenHelper.shared = SeenHelper(program: folder.root.appendingPathComponent("nothing"), data: folder.root.appendingPathComponent("other"))
        filters.change(in: folder.work) { $0.types = [.tables] }
        let bench = Workbench.fresh(on: folder.work)
        try await waitUntil({ bench.files.trouble != nil && bench.files.total == 9 })
        XCTAssertEqual(paths(bench.workspaceTree).count, 9)
        XCTAssertFalse(bench.files.isWaiting)
        bench.files.query = "plan"
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(bench.files.found)
        XCTAssertNotNil(bench.files.trouble)
        // It is there again: the filter counts at once.
        SeenHelper.shared = folder.helper
        bench.files.query = "sales"
        try await waitUntil({ found(bench) == ["sales.csv"] })
        try await wait(bench, ["data/sales.csv"])
        XCTAssertNil(bench.files.trouble)
    }

    func testStartedAgainTheHelperIsGivenTheListAgain() async throws {
        let bench = try await open()
        bench.files.query = "plan"
        try await waitUntil({ found(bench).count == 4 })
        kill(try XCTUnwrap(folder.helper.pid), SIGKILL)
        bench.files.query = "sales"
        try await waitUntil({ found(bench) == ["sales.csv"] })
        XCTAssertNil(bench.files.trouble)
    }

    // MARK: Words

    func testEveryWordIsThereInThreeLanguages() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/DocDazi")
        let pattern = try NSRegularExpression(pattern: #"\b(?:t|title)\("((?:[^"\\]|\\.)+)""#)
        var words = Set(FileGroup.allCases.map(\.label)).union(["Ningún archivo pasa el filtro.", "No mostrar esta carpeta", "Filtrar archivos…", "Filtrar archivos"])
        for name in ["FilterViews.swift", "FilteredFiles.swift", "FileFilter.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) { words.insert(String(text[Range(match.range(at: 1), in: text)!])) }
        }
        XCTAssertGreaterThan(words.count, 40)
        for word in words where word != "PDF" {
            XCTAssertNotNil(ReaderLanguage.english[word], word)
            XCTAssertNotNil(ReaderLanguage.simplifiedChinese[word], word)
        }
    }
}

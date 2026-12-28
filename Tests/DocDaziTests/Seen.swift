import XCTest
@testable import DocDazi

/// Git as whoever: how the user has set it up, to sign or to run hooks, is not what the tests are about.
let anyonesGit = ["user.name=t", "user.email=t@example.com", "commit.gpgsign=false", "core.hooksPath=/dev/null"].flatMap { ["-c", $0] }

/// A folder with real files, and the real helper with data of its own.
final class SeenFolder {
    let root: URL
    let work: URL
    let helper: SeenHelper

    init(git: Bool = false) throws {
        // Without it these tests must fail, not pass by.
        guard FileManager.default.isExecutableFile(atPath: SeenHelper.bundled.path) else {
            throw SeenHelper.Failure(code: "missing", message: "There is no helper at \(SeenHelper.bundled.path): run scripts/build-helper.sh first")
        }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("seen-\(UUID().uuidString)", isDirectory: true)
        work = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        if git { _ = try GitStatus.run("/usr/bin/git", ["-C", work.path, "init", "-q"]) }
        helper = SeenHelper(program: SeenHelper.bundled, data: root.appendingPathComponent("data"))
    }

    func remove() {
        helper.finish()
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func write(_ text: String, to path: String = "note.md") throws -> URL {
        let url = work.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// What changed from one text to another, as the helper says it once the first was seen.
    func compare(_ base: String, _ current: String) async throws -> LineResult {
        let file = try write(base)
        _ = try await helper.unseenFiles(in: work)
        let name = try await helper.hash(Data(base.utf8)).value
        try await helper.see([.init(path: file.path, hash: name, text: nil)], in: work)
        try write(current)
        let found = try await helper.compare(file, in: work, hash: helper.hash(Data(current.utf8)).value, text: nil)
        XCTAssertFalse(found.moved)
        return LineResult(textVersion: 0, reads: 0, state: found.state, from: found.from, why: found.why, old: found.old,
                          changes: found.changes.map { LineChange(lines: $0.start..<$0.end, old: $0.oldStart..<$0.oldEnd) }, rewritten: found.rewritten)
    }
}

extension XCTestCase {
    @MainActor
    func waitUntil(_ condition: () -> Bool, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }
}

extension Workbench {
    /// A window on a folder. A process of tests that never opened one would get the windows other tests left in the settings.
    static func fresh(on folder: URL) -> Workbench {
        while Session.nextWindow() != nil {}
        return Workbench(target: DocumentTarget(workspace: folder, reopensFolderTabs: false))
    }
}

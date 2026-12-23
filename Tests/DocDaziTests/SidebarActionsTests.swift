import XCTest
@testable import DocDazi

@MainActor
final class SidebarActionsTests: XCTestCase {
    /// A new note, from the sidebar or with ⌘N, leaves the document in front open.
    func testANewNoteOpensInATabOfItsOwn() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try "# Mine".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let bench = Workbench(target: DocumentTarget(reopensFolderTabs: false))
        bench.open(file)
        bench.newNote()
        XCTAssertEqual(bench.allStores.map(\.isNewNote), [false, true])
        XCTAssertEqual(bench.allStores.first?.fileURL?.lastPathComponent, file.lastPathComponent)
        XCTAssertTrue(bench.focusedStore.isNewNote)
        // An untouched note is used again instead of piling up tabs.
        bench.newNote()
        XCTAssertEqual(bench.allStores.count, 2)
    }
}

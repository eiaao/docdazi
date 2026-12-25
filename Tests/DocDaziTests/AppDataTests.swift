import XCTest
@testable import DocDazi

final class AppDataTests: XCTestCase {
    /// Many tests save files, and every save keeps a version. None may land among the user's own.
    func testVersionsKeptByTestsStayOutOfTheUsersFolder() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try "before".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        History.snapshot(before: "after", at: file)
        let version = try XCTUnwrap(History.versions(of: file).first)
        XCTAssertEqual(try String(contentsOf: version.url, encoding: .utf8), "before")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
        let folder = History.folder(for: file).path
        XCTAssertFalse(folder.hasPrefix(support + "/"), folder)
    }
}

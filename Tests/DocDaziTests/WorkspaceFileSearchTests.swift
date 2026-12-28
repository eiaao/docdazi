import Foundation
import XCTest
@testable import DocDazi

final class WorkspaceFileSearchTests: XCTestCase {
    private let project = URL(fileURLWithPath: "/Projects/PrivateParent", isDirectory: true)
    private var tree: [FileNode] {
        [
            FileNode(url: project.appendingPathComponent("设计"), isDirectory: true, children: [
                FileNode(url: project.appendingPathComponent("设计/草稿"), isDirectory: true, children: [
                    FileNode(url: project.appendingPathComponent("设计/草稿/README.md"), isDirectory: false)
                ]),
                FileNode(url: project.appendingPathComponent("设计/使用说明.txt"), isDirectory: false)
            ]),
            FileNode(url: project.appendingPathComponent("README.md"), isDirectory: false),
            FileNode(url: project.appendingPathComponent("设计方案.md"), isDirectory: false)
        ]
    }

    func testMatchesNestedPathsWithoutSearchingTheProjectParent() async throws {
        let hits = try await WorkspaceFileSearch.matches("草稿/read", in: tree)
        XCTAssertEqual(hits.map(\.file.name), ["README.md"])
        XCTAssertEqual(hits.map(\.folder), ["设计/草稿"])
        let parent = try await WorkspaceFileSearch.matches("PrivateParent", in: tree)
        XCTAssertTrue(parent.isEmpty)
    }

    func testSameNameInDifferentFoldersKeepsBothFiles() async throws {
        let hits = try await WorkspaceFileSearch.matches("  readME.MD  ", in: tree)
        XCTAssertEqual(hits.map(\.folder), ["设计/草稿", ""])
        XCTAssertEqual(Set(hits.map(\.id)).count, 2)
    }

    func testSingleChineseCharacterRanksFileNamesAheadOfFolderMatches() async throws {
        let hits = try await WorkspaceFileSearch.matches("设", in: tree)
        XCTAssertEqual(hits.map(\.file.name), ["设计方案.md", "README.md", "使用说明.txt"])
    }

    func testClearedQueryAndEmptyTreeProduceNoResults() async throws {
        let cleared = try await WorkspaceFileSearch.matches(" \n ", in: tree)
        XCTAssertTrue(cleared.isEmpty)
        let empty = try await WorkspaceFileSearch.matches("README", in: [])
        XCTAssertTrue(empty.isEmpty)
    }
}

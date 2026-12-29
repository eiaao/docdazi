import XCTest
@testable import DocDazi

final class CaretTests: XCTestCase {
    private struct Case: Decodable { let why: String, before: String, after: String }

    /// The cases the Windows app passes too.
    func testTheSharedCases() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../desktop/tests/caret-cases.json")
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(cases.count, 10)
        for one in cases {
            let (before, after) = (one.before as NSString, one.after as NSString)
            let old = before.replacingOccurrences(of: "|", with: ""), now = after.replacingOccurrences(of: "|", with: "")
            XCTAssertEqual(follower(from: old, to: now)(before.range(of: "|").location), after.range(of: "|").location, one.why)
        }
    }
}

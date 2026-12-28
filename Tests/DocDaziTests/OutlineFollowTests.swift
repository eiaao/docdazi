import SwiftUI
import XCTest
@testable import DocDazi

/// The outline of a long document keeps the heading being read in view.
@MainActor
final class OutlineFollowTests: XCTestCase {
    func testTheOutlineFollowsTheHeadingBeingRead() async throws {
        let store = ReaderStore()
        store.editorDidChange((1...400).map { "## Heading \($0)\n\nSome words.\n" }.joined(separator: "\n"))
        store.renderNow()
        XCTAssertEqual(store.outline.count, 400)

        let view = NSHostingView(rootView: OutlineNavigator(store: store).frame(width: 260, height: 500))
        view.frame = NSRect(x: 0, y: 0, width: 260, height: 500)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderBack(nil)
        func scrollView(in view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView).first }
        try await waitUntil { (scrollView(in: view)?.documentView?.frame.height ?? 0) > 5000 }
        let list = try XCTUnwrap(scrollView(in: view)), height = try XCTUnwrap(list.documentView).frame.height
        XCTAssertLessThan(list.documentVisibleRect.minY, 1)

        // Where the row must be, about: all are as tall, below the title and the field to filter with.
        for index in [300, 399, 40, 0] {
            store.currentHeading = store.outline[index].id
            let row = height * CGFloat(index) / 400
            try await waitUntil({ list.documentVisibleRect.insetBy(dx: 0, dy: -90).contains(NSPoint(x: 10, y: row)) }, "heading \(index + 1)")
        }
    }
}

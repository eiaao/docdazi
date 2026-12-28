import AppKit
import SwiftUI
import XCTest
@testable import DocDazi

/// The filter's menu and the search box, worked with the keyboard.
@MainActor
final class FilterMenuTests: XCTestCase {
    private var folder: SeenFolder!
    private var before: SeenHelper!
    private var window: NSWindow!
    private var bench: Workbench!
    private let filters = FileFilters.shared

    override func setUp() async throws {
        folder = try SeenFolder()
        before = SeenHelper.shared
        SeenHelper.shared = folder.helper
        filters.clear()
        for path in ["a.md", "b.md", "docs/c.md", "d.csv", "e.js"] { try folder.write("x\n", to: path) }
        bench = Workbench.fresh(on: folder.work)
        try await waitUntil({ !self.bench.isScanningWorkspace && self.bench.files.total == 5 })
    }

    override func tearDown() async throws {
        window?.contentView = nil
        window = nil
        filters.clear()
        UserDefaults.standard.removeObject(forKey: "fileFilters")
        AppPreferences.shared.workspaceFilter = WorkspaceFilter()
        AppPreferences.shared.clearRecentFolders()
        SeenHelper.shared = before
        folder.remove()
    }

    private func show(_ view: some View, _ size: NSSize) async throws {
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
    }

    private static let keys: [Character: (UInt16, Int)] = ["↑": (126, NSUpArrowFunctionKey), "↓": (125, NSDownArrowFunctionKey), "←": (123, NSLeftArrowFunctionKey),
                                                            "→": (124, NSRightArrowFunctionKey), "↩": (36, 13), "⎋": (53, 27), "␣": (49, 32), "⇥": (48, 9)]

    private func press(_ keys: String) async throws {
        for key in keys {
            let (code, unit) = Self.keys[key] ?? (0, Int(key.unicodeScalars.first!.value))
            let text = String(UnicodeScalar(unit)!)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
            }
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    func testTheMenuIsWorkedWithTheKeyboard() async throws {
        let files = bench.files, work = folder.work
        files.isMenuOpen = true
        try await show(FilterMenu(files: files, bench: bench, folder: work, store: bench.focusedStore), NSSize(width: 300, height: 580))
        // New filter, documents and tables, then the next row and back.
        try await press("↓↓␣")
        XCTAssertEqual(filters.used(in: work).filter.types, [.documents])
        try await press("→↩")
        XCTAssertEqual(filters.used(in: work).filter.types, [.documents, .tables])
        // Up over "keep the present filter" and "new filter".
        try await press("↑↩")
        XCTAssertEqual(files.draft?.filter.types, [.documents, .tables])
        try await press("mine")
        XCTAssertEqual(files.draft?.name, "mine", "the name is written at once")
        try await press("⇥!b")
        XCTAssertEqual(files.draft?.filter.rule, "!b")
        try await waitUntil({ files.draftFits == .files(3) }, "\(files.draftFits)")
        try await press("↩")
        XCTAssertNil(files.draft)
        XCTAssertEqual(filters.saved.map(\.name), ["mine"])
        XCTAssertEqual(filters.used(in: work).name, "mine")
        // Off again, then the way back out of a filter that is changed, and out of the menu.
        try await press("↓↩")
        XCTAssertFalse(filters.used(in: work).filter.isOn)
        try await press("→↩")
        XCTAssertEqual(files.draft?.old, "mine")
        try await press("⎋")
        XCTAssertNil(files.draft)
        XCTAssertTrue(files.isMenuOpen)
        try await press("⎋")
        XCTAssertFalse(files.isMenuOpen)
    }

    func testANameThatIsTakenIsNotSaved() async throws {
        let files = bench.files, work = folder.work
        filters.save(FileFilter(types: [.pdf]), as: "mine", replacing: nil, in: work)
        files.isMenuOpen = true
        try await show(FilterMenu(files: files, bench: bench, folder: work, store: bench.focusedStore), NSSize(width: 300, height: 580))
        files.draft = .init(filter: FileFilter(types: [.code]))
        try await waitUntil({ files.draftFits == .files(1) })
        try await press("mine")
        XCTAssertEqual(files.draft?.name, "mine")
        try await press("↩")
        XCTAssertNotNil(files.draft)
        XCTAssertEqual(filters.saved.map(\.filter.types), [[.pdf]])
        try await press("2↩")
        XCTAssertEqual(filters.saved.map(\.name), ["mine", "mine2"])
    }

    func testTypingInTheBoxAndReturnOpensTheFirst() async throws {
        try await show(Sidebar(store: bench.focusedStore, bench: bench).frame(width: 172, height: 500), NSSize(width: 172, height: 500))
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        window.makeFirstResponder(try XCTUnwrap(fields(window.contentView!).first { $0.isEditable }))
        try await press("d*c")
        XCTAssertEqual(bench.files.query, "d*c")
        try await press("↩")
        try await waitUntil({ self.bench.focusedStore.fileURL?.lastPathComponent == "d.csv" })
        try await press("⎋")
        XCTAssertEqual(bench.files.query, "")
    }
}

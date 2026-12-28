import AppKit
import SwiftUI
import XCTest
@testable import DocDazi

/// How long it takes until Git's history is on the screen, in a repository with many commits and files:
/// `HISTORY_SPEED=/path swift test -c release -Xswiftc -enable-testing -Xswiftc -DDEBUG --filter GitHistorySpeedTests`
@MainActor
final class GitHistorySpeedTests: XCTestCase {
    private var window: NSWindow!

    /// Until it is drawn what `done` waits for, in milliseconds.
    private func time(_ act: () -> Void, _ done: () -> Bool) async throws -> Double {
        let start = ContinuousClock.now
        act()
        while !done() {
            guard ContinuousClock.now - start < .seconds(10) else { XCTFail("it never came"); break }
            try await Task.sleep(for: .microseconds(200))
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        return (ContinuousClock.now - start) / .milliseconds(1)
    }

    private func say(_ what: String, _ times: [Double], under limit: Double? = nil) {
        let sorted = times.sorted(), most = sorted[Int((Double(sorted.count) * 0.95).rounded(.up)) - 1]
        print("SPEED \(what): median \(Int(sorted[sorted.count / 2])) ms, 95th \(Int(most)) ms, most \(Int(sorted.last!)) ms, n \(sorted.count)")
        if let limit { XCTAssertLessThan(most, limit, what) }
    }

    func testSpeed() async throws {
        guard let path = ProcessInfo.processInfo.environment["HISTORY_SPEED"] else { throw XCTSkip("Only when HISTORY_SPEED says in which repository") }
        let bench = Workbench.fresh(on: URL(fileURLWithPath: path, isDirectory: true))
        defer { bench.switchFolder(to: nil); AppPreferences.shared.clearRecentFolders() }
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1180, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WorkbenchView(bench: bench))
        window.orderFront(nil)
        bench.attach(window)
        while bench.isScanningWorkspace || bench.gitStatus == nil { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .seconds(2))

        func table() -> GitHistoryTable.Table? {
            func find(_ view: NSView) -> GitHistoryTable.Table? { view as? GitHistoryTable.Table ?? view.subviews.lazy.compactMap(find).first }
            return window.contentView.flatMap(find)
        }
        /// The answer is in the views and not only in the model.
        func isDrawn(_ history: GitHistory) -> Bool {
            guard let shown = history.shown, shown.file == history.file, let table = table(), table.numberOfRows == history.rows.count else { return false }
            guard case .text(_, let new?, _, _) = shown.content else { return true }
            return new.isEmpty || history.page.text.textStorage!.length > 0
        }

        var times: [Double] = []
        for _ in 0..<25 {
            times.append(try await time { bench.openGitHistory() } _: { bench.gitHistory?.gitHistory.map { !$0.rows.isEmpty && isDrawn($0) } ?? false })
            try await Task.sleep(for: .milliseconds(150))
            if times.count < 25 { bench.close(bench.gitHistory!) }
            try await Task.sleep(for: .milliseconds(100))
        }
        say("open the tab", times, under: 200)

        let history = try XCTUnwrap(bench.gitHistory?.gitHistory)
        try await Task.sleep(for: .seconds(1))
        let commits = history.rows.filter { if case .commit = $0.what { return true } else { return false } }
        times = []
        for index in 0..<100 {
            guard case .commit(let commit) = commits[(index * 37 + 5) % commits.count].what else { continue }
            let before = history.version
            times.append(try await time { history.choose(.commit(commit)) } _: { history.version > before && isDrawn(history) })
            try await Task.sleep(for: .milliseconds(20))
        }
        say("click a commit", times, under: 150)

        times = []
        for index in 0..<24 {
            let branch = index % 2 == 0 ? "topic/\(index / 2 % 4)" : "main", before = history.version
            times.append(try await time { history.look(at: branch) } _: { history.version > before && isDrawn(history) })
            try await Task.sleep(for: .milliseconds(100))
        }
        say("choose a branch", times, under: 200)

        let clip = try XCTUnwrap(table()?.enclosingScrollView?.contentView)
        times = []
        for _ in 0..<20 {
            let list = table()!, before = history.rows.count, to = NSPoint(x: 0, y: list.frame.height - clip.bounds.height - 200)
            times.append(try await time { clip.scroll(to: to); list.enclosingScrollView?.reflectScrolledClipView(clip) } _: { history.rows.count > before && list.numberOfRows == history.rows.count })
            XCTAssertEqual(clip.bounds.minY, to.y, accuracy: 0.5, "it jumped")
        }
        say("the next 200 commits", times)

        // As fast as a key that is held down.
        let list = table()!
        history.choose(.commit(try XCTUnwrap(history.rows.lazy.compactMap { row -> GitLog.Commit? in if case .commit(let commit) = row.what { return commit } else { return nil } }.first)))
        try await Task.sleep(for: .milliseconds(500))
        window.makeFirstResponder(list)
        let down = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: true, keyCode: 125))
        times = []
        for _ in 0..<150 {
            times.append(try await time { list.keyDown(with: down) } _: { true })
            try await Task.sleep(for: .milliseconds(33))
        }
        say("an arrow key, on the main thread", times)
        times = [try await time({}) { isDrawn(history) }]
        say("after the last key", times)
        guard case .commit(let commit)? = history.chosen else { return XCTFail("a commit") }
        XCTAssertTrue(history.rows.contains { $0.key == commit.id && $0.isChosen })
        try await Task.sleep(for: .milliseconds(300))
        let left = try GitStatus.run("/usr/bin/pgrep", ["-lP", String(XCTUnwrap(SeenHelper.shared.pid))])
        print("SPEED programs left: \(left ?? "none")")
        XCTAssertNil(left)

        times = []
        for text in ["number 77", "inside 5", "author 12", "no such thing"] {
            times.append(try await time { history.query = text } _: { !history.isSearching && (history.isEmpty || history.rows.allSatisfy { $0.wire == nil }) })
        }
        say("search", times)
        window.contentView = nil
    }

    /// How long a folder takes to open: `HISTORY_OPENS=/path`.
    func testOpeningAFolder() async throws {
        guard let path = ProcessInfo.processInfo.environment["HISTORY_OPENS"] else { throw XCTSkip("Only when HISTORY_OPENS says which") }
        var times: [Double] = []
        for _ in 0..<30 {
            let start = ContinuousClock.now
            let bench = Workbench.fresh(on: URL(fileURLWithPath: path, isDirectory: true))
            while bench.isScanningWorkspace || bench.workspaceTree.isEmpty || bench.gitStatus == nil { try await Task.sleep(for: .microseconds(500)) }
            times.append((ContinuousClock.now - start) / .milliseconds(1))
            bench.switchFolder(to: nil)
            try await Task.sleep(for: .milliseconds(100))
        }
        say("open a folder", times)
        AppPreferences.shared.clearRecentFolders()
    }
}

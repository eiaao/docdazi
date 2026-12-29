import XCTest
@testable import DocDazi

/// How long it takes until the page is painted, over a real file, the real helper and a window. Only when TAKE_BACK_SPEED is set.
@MainActor
final class TakeBackSpeedTests: XCTestCase {
    static func long(_ bytes: Int, changes: Int, changed: Bool) -> String {
        var text = "# Long\n\n", n = 0
        let every = max(2, bytes / 178 / changes)
        while text.utf8.count < bytes {
            n += 1
            if n % 40 == 0 { text += "## Section \(n)\n\n" }
            text += "Paragraph \(n) has **some** words in it, `code` and a [link](https://example.com/\(n)), \(changed && n % every == 0 ? "and now it says something else" : "as it has always said") and it goes on for a while longer.\n\n"
        }
        return text
    }

    private func measure(_ what: String, _ name: String, _ old: String, _ new: String, limit: Double?) async throws {
        let folder = try SeenFolder()
        defer { folder.remove() }
        let file = try folder.write(old, to: name)
        let bench = Workbench.fresh(on: folder.work)
        DocumentRouter.shared.register(bench)
        defer { bench.switchFolder(to: nil); DocumentRouter.shared.unregister(bench) }
        await bench.changes.refresh()
        try folder.write(new, to: name)
        await bench.changes.refresh()
        let store = bench.focusedStore, controller = store.controller, reader = controller.reader
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = controller.container
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderBack(nil)
        /// Of a long table only the first rows are on the page.
        var hidden = 0
        func ms(_ since: Date) -> Double { Date().timeIntervalSince(since) * 1000 }
        /// Until the marks are those of the text, and it is painted.
        func painted(_ count: Int?) async throws {
            controller.sync()
            let start = Date()
            while let count, store.lineChanges?.changes.count != count || reader.pageChanges.targets.count != count - hidden {
                guard ms(start) < 5000 else { XCTFail("\(what): \(count) changes, \(reader.pageChanges.targets.count) on the page"); throw XCTSkip("too slow") }
                try await Task.sleep(nanoseconds: 1_000_000)
                controller.sync()
            }
            controller.container.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
        }
        func say(_ part: String, _ times: [Double], _ limit: Double? = nil) {
            let sorted = times.sorted(), p95 = sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
            NSLog("%@", "SPEED \(what), \(part): median \(Int(sorted[sorted.count / 2])) ms, p95 \(Int(p95)) ms, most \(Int(sorted.last!)) ms (\(times.count))")
            if let limit { XCTAssertLessThan(p95, limit, "\(what), \(part)") }
        }

        let other = try folder.write("# Other\n", to: "other.md")
        var opening: [Double] = [], stepping: [Double] = []
        store.open(file)
        await store.refreshLineChanges()
        controller.sync()
        try await waitUntil { !reader.pageChanges.targets.isEmpty }
        hidden = (store.lineChanges?.changes.count ?? 0) - reader.pageChanges.targets.count
        for _ in 0..<8 {
            bench.focusedStore.open(other)
            controller.sync()
            try await Task.sleep(nanoseconds: 30_000_000)
            let start = Date()
            store.open(file)
            await store.refreshLineChanges()
            try await painted(store.lineChanges?.changes.count)
            opening.append(ms(start))
        }
        say("opening with its marks", opening)
        let count = try XCTUnwrap(store.lineChanges?.changes.count) - hidden
        NSLog("%@", "SPEED \(what): \(new.utf8.count) bytes, \(count) changes")
        for n in 0..<40 {
            let start = Date()
            store.goToChange(n * 7 % count)
            controller.sync()
            // It goes there two turns of the main queue later.
            for _ in 0..<2 { await withCheckedContinuation { go in DispatchQueue.main.async { go.resume() } } }
            try await painted(nil)
            stepping.append(ms(start))
        }
        say("to another place", stepping)
        #if !BASELINE
        var back: [Double] = [], undone: [Double] = []
        for n in 0..<40 {
            let all = try XCTUnwrap(store.lineChanges?.changes), change = all[n * 7 % (all.count - hidden)]
            var start = Date()
            bench.changes.putBack(change.rows.first ?? change, on: store)
            try await painted(store.lineChanges?.changes.count)
            back.append(ms(start))
            for _ in 0..<2 { await withCheckedContinuation { go in DispatchQueue.main.async { go.resume() } } }
            // One of ten stays, so that they get fewer too.
            if n % 10 != 9 {
                start = Date()
                bench.undoManager.undo()
                try await painted(store.lineChanges?.changes.count)
                undone.append(ms(start))
            }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        say("one place back", back, limit)
        say("that taken back", undone, limit)
        #endif
    }

    private func onlyWhenAsked() throws { if ProcessInfo.processInfo.environment["TAKE_BACK_SPEED"] == nil { throw XCTSkip("Only when TAKE_BACK_SPEED is set") } }

    func testAUsualFile() async throws {
        try onlyWhenAsked()
        try await measure("40 KB Markdown", "a.md", Self.long(40_000, changes: 20, changed: false), Self.long(40_000, changes: 20, changed: true), limit: 100)
    }
    func testAMegabyteOfMarkdown() async throws {
        try onlyWhenAsked()
        try await measure("1 MB Markdown", "a.md", Self.long(985_000, changes: 510, changed: false), Self.long(985_000, changes: 510, changed: true), limit: 200)
    }
    func testAMegabyteInChinese() async throws {
        try onlyWhenAsked()
        AppPreferences.shared.language = "zh-Hans"
        defer { AppPreferences.shared.language = "system" }
        func text(_ changed: Bool) -> String { (0..<11_000).map { "第 \($0) 段说的是\(changed && $0 % 22 == 0 ? "已经改过" : "一直没变")的内容，后面还有一些**重要**的话。\n\n" }.joined() }
        try await measure("1 MB Chinese", "a.md", text(false), text(true), limit: 200)
    }
    func testAMegabyteOfCSV() async throws {
        try onlyWhenAsked()
        func rows(_ changed: Bool) -> String { "name,a,b,words\n" + (0..<36_000).map { "row \($0),1,\(changed && $0 % 70 == 0 ? 3 : 2),some words" }.joined(separator: "\n") + "\n" }
        try await measure("1 MB CSV", "a.csv", rows(false), rows(true), limit: 200)
    }
    func testLongCodeInColours() async throws {
        try onlyWhenAsked()
        func lines(_ changed: Bool) -> String { (0..<11_000).map { "let value\($0) = \(changed && $0 % 60 == 0 ? 7 : 1) // and more" }.joined(separator: "\n") + "\n" }
        try await measure("350 KB code", "a.swift", lines(false), lines(true), limit: 200)
    }
    func testAMegabyteOfCode() async throws {
        try onlyWhenAsked()
        func lines(_ changed: Bool) -> String { (0..<30_000).map { "let value\($0) = \(changed && $0 % 60 == 0 ? 7 : 1) // and more" }.joined(separator: "\n") + "\n" }
        try await measure("1 MB code", "a.swift", lines(false), lines(true), limit: 200)
    }
}

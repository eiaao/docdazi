import AppKit
import SwiftUI
import XCTest
@testable import DocDazi

/// How long it takes until something is on the screen, in folders with thousands of real files:
/// `FILTER_SPEED=10000,50000 swift test -c release -Xswiftc -enable-testing -Xswiftc -DDEBUG --filter FilterSpeedTests`
@MainActor
final class FilterSpeedTests: XCTestCase {
    private func folder(_ count: Int) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("docdazi-speed-\(count)", isDirectory: true)
        guard !FileManager.default.fileExists(atPath: root.path) else { return root }
        let words = ["parser", "render", "store", "panel", "table", "editor", "search", "theme", "window", "report"]
        let ends = ["md", "js", "ts", "rs", "test.js", "csv", "png", "pdf", "json", "txt"]
        for index in 0..<count {
            let url = root.appendingPathComponent("part-\(index / 1000)/set-\(index / 50 % 20)/\(words[index % 10])-\(index).\(ends[index / 10 % 10])")
            if index % 50 == 0 { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
            try Data("x\n".utf8).write(to: url)
        }
        return root
    }

    private func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }

    func testSpeed() async throws {
        defer { FileFilters.shared.clear() }
        guard let counts = ProcessInfo.processInfo.environment["FILTER_SPEED"] else { throw XCTSkip("Only when FILTER_SPEED says how many files") }
        for count in counts.split(separator: ",").compactMap({ Int($0) }) {
            let root = try folder(count)
            var opened: [Double] = []
            for _ in 0..<7 {
                let start = Date()
                let bench = Workbench.fresh(on: root)
                while bench.isScanningWorkspace || bench.workspaceTree.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
                opened.append(Date().timeIntervalSince(start) * 1000)
            }
            say(count, "open", opened)
            let bench = Workbench.fresh(on: root)
            while bench.isScanningWorkspace || bench.workspaceTree.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
            let view = NSHostingView(rootView: Sidebar(store: bench.focusedStore, bench: bench).frame(width: 262, height: 700))
            let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 262, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .seconds(1))
            let field = try XCTUnwrap(fields(view).first { $0.isEditable })
            window.makeFirstResponder(field)
            let editor = try XCTUnwrap(window.fieldEditor(false, for: field) as? NSTextView)
            /// Until it is drawn what `done` waits for.
            func time(_ act: () -> Void, _ done: () -> Bool) async throws -> Double {
                let start = Date()
                act()
                repeat { try await Task.sleep(for: .microseconds(200)) } while !done()
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                CATransaction.flush()
                return Date().timeIntervalSince(start) * 1000
            }
            var keys: [Double] = []
            for _ in 0..<5 {
                for key in Array("report-1").map(String.init) + Array(repeating: "", count: 8) {
                    keys.append(try await time {
                        if key.isEmpty { editor.deleteBackward(nil) } else { editor.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0)) }
                    } _: { bench.files.query == editor.string && bench.files.found?.query ?? "" == editor.string })
                    try await Task.sleep(for: .milliseconds(30))
                }
            }
            XCTAssertEqual(field.stringValue, "")
            say(count, "key", keys)
            let filters: [FileFilter] = [.init(types: [.documents]), .init(types: [.documents, .code]), .init(types: [.code], rule: "!*.test.*, !parser"),
                                         .init(rule: "part-1/**"), .init(rule: "^part-[0-4].*(js|md)$", regex: true), .init(hidden: ["part-0"]), .init()]
            var switched: [Double] = [], shown = Set<Int?>()
            for _ in 0..<6 {
                for filter in filters {
                    switched.append(try await time { FileFilters.shared.change(in: root) { $0 = filter } } _: {
                        filter.isOn ? bench.files.shown != nil && bench.files.shownFilter == filter : bench.files.shown == nil
                    })
                    shown.insert(bench.files.shown)
                    XCTAssertEqual(FolderSearch.openable(in: bench.workspaceTree).count, bench.files.shown ?? count)
                    try await Task.sleep(for: .milliseconds(30))
                }
            }
            XCTAssertGreaterThan(shown.count, 5)
            say(count, "filter", switched)
            window.contentView = nil
        }
    }

    private func say(_ count: Int, _ what: String, _ times: [Double]) {
        let sorted = times.sorted()
        print("SPEED \(count) \(what): median \(Int(sorted[sorted.count / 2])) ms, 95th \(Int(sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)])) ms, most \(Int(sorted.last!)) ms, n \(sorted.count)")
    }
}

import AppKit
import SwiftUI
import XCTest
@testable import DocDazi

/// Pictures of the tab with Git's history, for looking at it. The repository is one made by hand:
/// `HISTORY_REPOSITORY=/path HISTORY_PICTURES=/folder swift test --filter GitHistoryPicturesTests`
@MainActor
final class GitHistoryPicturesTests: XCTestCase {
    private var bench: Workbench!
    private var window: NSWindow!

    override func tearDown() async throws {
        window?.contentView = nil
        if let bench { bench.switchFolder(to: nil); DocumentRouter.shared.unregister(bench) }
        AppPreferences.shared.language = "system"
        AppPreferences.shared.clearRecentFolders()
    }

    private func show(_ width: CGFloat, _ height: CGFloat = 760, dark: Bool = false) async throws {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(NSSize(width: width, height: height))
        try await Task.sleep(for: .milliseconds(500))
    }

    private func take(_ name: String, of view: NSView? = nil) async throws {
        try await Task.sleep(for: .milliseconds(350))
        let view = try XCTUnwrap(view ?? window.contentView), folder = try XCTUnwrap(ProcessInfo.processInfo.environment["HISTORY_PICTURES"])
        view.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    private func commit(_ text: String, in history: GitHistory) throws -> GitLog.Commit {
        try XCTUnwrap(history.rows.lazy.compactMap { row -> GitLog.Commit? in if case .commit(let commit) = row.what, commit.subject.contains(text) { return commit } else { return nil } }.first, text)
    }

    private func choose(_ text: String, _ file: String? = nil, in history: GitHistory) async throws {
        let before = history.version
        history.choose(.commit(try commit(text, in: history)))
        try await waitUntil { history.version > before && history.files != nil }
        if let file, let entry = history.files?.first(where: { $0.path.hasSuffix(file) }), entry != history.file {
            let before = history.version
            history.choose(entry)
            try await waitUntil { history.version > before }
        }
    }

    func testPictures() async throws {
        guard let repository = ProcessInfo.processInfo.environment["HISTORY_REPOSITORY"], ProcessInfo.processInfo.environment["HISTORY_PICTURES"] != nil else { throw XCTSkip("Only when HISTORY_REPOSITORY and HISTORY_PICTURES say which and where to") }
        AppPreferences.shared.language = "zh-Hans"
        bench = Workbench.fresh(on: URL(fileURLWithPath: repository, isDirectory: true))
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1180, height: 760), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: WorkbenchView(bench: bench))
        bench.attach(window)
        try await waitUntil { self.bench.gitStatus != nil && !self.bench.isScanningWorkspace }
        bench.openGitHistory()
        let history = try XCTUnwrap(bench.gitHistory?.gitHistory)
        try await waitUntil { history.shown != nil }
        try await show(1180)
        try await take("1-tab")
        history.toggle(try commit("合并 CSV", in: history))
        try await choose("统一图标", in: history)
        try await take("2-merge-and-files")
        try await choose("十二月的销售", in: history)
        try await take("3-table")
        try await choose("README", in: history)
        try await take("4-page")
        history.bySource = true
        try await take("5-source")
        history.bySource = false
        try await choose("计划：发布日期", in: history)
        history.page.step(1)
        try await take("6-place")
        try await choose("加引号的函数", in: history)
        try await take("7-code")
        history.compareBranches()
        try await waitUntil { history.files?.contains { $0.path == "src/table.js" } == true && history.shown != nil }
        if let plan = history.files?.first(where: { $0.path == "docs/plan.md" }) { let before = history.version; history.choose(plan); try await waitUntil { history.version > before } }
        try await take("8-compare")
        try await show(1180, dark: true)
        try await take("9-compare-dark")
        // Files of the same name.
        try await show(1180)
        for path in ["docs/README.md", "src/README.md"] { try Data("# Here\n".utf8).write(to: URL(fileURLWithPath: repository).appendingPathComponent(path)) }
        history.compare(.init(from: .branch("main"), to: .present))
        try await waitUntil { history.rows.contains { $0.folder != nil } }
        try await take("15-same-names")
        for path in ["docs/README.md", "src/README.md"] { try FileManager.default.removeItem(at: URL(fileURLWithPath: repository).appendingPathComponent(path)) }
        for (name, view) in [("16-branches", AnyView(BranchChoice(history: history, title: nil, current: "main", first: []) { _ in })), ("17-other-commit", AnyView(CommitChoice(history: history, commit: try XCTUnwrap(history.chosen.flatMap { if case .commit(let commit) = $0 { return commit } else { return nil } })) { _ in }))] {
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
            let small = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            small.isReleasedWhenClosed = false
            small.appearance = NSAppearance(named: .aqua)
            small.contentView = host
            try await Task.sleep(for: .milliseconds(400))
            small.setContentSize(host.fittingSize)
            try await take(name, of: host)
        }
        history.back()
        try await show(1180, dark: true)
        try await waitUntil { history.shown?.file.path == "src/export.js" }
        try await take("10-dark")
        try await show(1180)
        history.query = "计划"
        try await waitUntil { history.rows.count > 2 && history.rows.allSatisfy { $0.wire == nil } }
        try await take("11-search")
        history.query = nil
        history.showHistory(of: "docs/上手 说明.md")
        try await waitUntil { history.rows.count == 3 && history.shown != nil }
        try await take("12-file")
        AppPreferences.shared.language = "en"
        try await show(760)
        try await take("13-narrow-english")
        AppPreferences.shared.language = "es"
        history.showHistory(of: nil)
        AppPreferences.shared.sidebarVisible = false
        defer { AppPreferences.shared.sidebarVisible = true }
        bench.place(url: URL(fileURLWithPath: repository).appendingPathComponent("README.md"), side: .right)
        try await waitUntil { history.rows.count > 8 && history.shown != nil }
        try await show(900)
        try await take("14-beside-spanish")
    }
}

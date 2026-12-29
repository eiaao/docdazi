import AppKit
import SwiftUI
import XCTest
@testable import DocDazi

/// Pictures of taking changes back, for looking at them: `TAKE_BACK_PICTURES=/folder swift test --filter TakeBackPicturesTests`
@MainActor
final class TakeBackPicturesTests: XCTestCase {
    private var folder: SeenFolder!
    private var bench: Workbench!
    private var window: NSWindow!

    override func tearDown() async throws {
        window?.contentView = nil
        if let bench { bench.switchFolder(to: nil); DocumentRouter.shared.unregister(bench) }
        folder?.remove()
        AppPreferences.shared.language = "system"
        AppPreferences.shared.clearRecentFolders()
    }

    private func take(_ name: String, dark: Bool = false, width: CGFloat = 1100, language: String = "zh-Hans") async throws {
        AppPreferences.shared.language = language
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(NSSize(width: width, height: 700))
        try await Task.sleep(for: .milliseconds(700))
        let view = try XCTUnwrap(window.contentView), to = try XCTUnwrap(ProcessInfo.processInfo.environment["TAKE_BACK_PICTURES"])
        view.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try FileManager.default.createDirectory(atPath: to, withIntermediateDirectories: true)
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: to).appendingPathComponent(name + ".png"))
    }

    func testPictures() async throws {
        guard ProcessInfo.processInfo.environment["TAKE_BACK_PICTURES"] != nil else { throw XCTSkip("Only when TAKE_BACK_PICTURES says where to") }
        folder = try SeenFolder()
        let plan = "# 发布计划\n\n十月发布第一个版本，先给内部的人试用。\n\n## 要做的事\n\n- 重写导出\n- 导出支持表格\n- 更快地打开大文件\n\n写好说明，再请两个人看一遍。\n\n| 功能 | 负责人 | 状态 |\n| --- | --- | --- |\n| 导出 | 小王 | 进行中 |\n| 搜索 | 小李 | 完成 |\n| 同步 | 小陈 | 未开始 |\n\n发布以后收集意见。\n"
        let sales = "地区,十月,十一月,十二月\n东部,120,135,150\n南部,98,102,110\n西部,75,80,82\n北部,60,66,71\n"
        for (name, text) in ["计划.md": plan, "销售.csv": sales, "旧笔记.md": "# 旧笔记\n\n以前写的几句话。\n", "说明.md": "# 说明\n\n怎样安装，怎样使用，遇到问题找谁。\n"] { try folder.write(text, to: name) }
        bench = Workbench.fresh(on: folder.work)
        DocumentRouter.shared.register(bench)
        await bench.changes.refresh()
        let manager = FileManager.default
        try folder.write(plan.replacingOccurrences(of: "十月发布", with: "十一月发布").replacingOccurrences(of: "- 导出支持表格\n", with: "- 导出支持表格和图片\n").replacingOccurrences(of: "写好说明，再请两个人看一遍。\n\n", with: "").replacingOccurrences(of: "| 小王 | 进行中 |", with: "| 小王 | 完成 |").replacingOccurrences(of: "| 小李 | 完成 |", with: "| 小赵 | 完成 |"), to: "计划.md")
        try folder.write(sales.replacingOccurrences(of: "135", with: "153").replacingOccurrences(of: "102", with: "201"), to: "销售.csv")
        try manager.removeItem(at: folder.work.appendingPathComponent("旧笔记.md"))
        try manager.moveItem(at: folder.work.appendingPathComponent("说明.md"), to: folder.work.appendingPathComponent("使用说明.md"))
        try folder.write("# 会议记录\n\n新写的一份。\n", to: "会议记录.md")
        await bench.changes.refresh()
        window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1100, height: 700), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: WorkbenchView(bench: bench))
        bench.attach(window)
        func file(_ name: String) throws -> UnseenFile { try XCTUnwrap(bench.changes.files.first { $0.url.lastPathComponent == name }) }
        AppPreferences.shared.language = "zh-Hans"

        await bench.changes.open(try file("计划.md"))
        try await take("1-place")
        let store = bench.focusedStore, reader = store.controller.reader
        let row = reader.area(of: (reader.string as NSString).range(of: "小赵"))
        reader.back.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: reader.convert(NSPoint(x: row.midX, y: row.midY), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        try await take("2-pointer-on-a-row")
        try await take("3-dark", dark: true)
        try await take("4-narrow", width: 760)
        try await take("5-english", language: "en")
        try await take("6-spanish-narrow", width: 760, language: "es")
        AppPreferences.shared.language = "zh-Hans"
        bench.place(url: folder.work.appendingPathComponent("销售.csv"), side: .right)
        try await take("13-two-panes-narrow", width: 760)
        try await take("14-two-panes-narrow-spanish", width: 760, language: "es")
        bench.close(bench.focusedStore)
        AppPreferences.shared.language = "zh-Hans"
        bench.changes.putBack(try XCTUnwrap(store.lineChanges?.changes[0]), on: store)
        try await take("7-one-back")
        await bench.changes.open(try file("销售.csv"))
        try await take("8-csv")
        await bench.changes.open(try file("旧笔记.md"))
        try await take("9-deleted")
        await bench.changes.open(try file("会议记录.md"))
        try await take("10-new")
        await bench.changes.open(try file("使用说明.md"))
        try await take("11-renamed")
        bench.changes.putBack(try file("计划.md"))
        try await take("12-whole-file-back")
    }
}

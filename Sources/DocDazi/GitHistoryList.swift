import AppKit
import SwiftUI

/// The commits of Git's history and the files of the one that is chosen. A table of AppKit's: there may be a hundred
/// thousand commits, the arrow keys go through them, and what is read stays where it is when the list grows.
struct GitHistoryList: NSViewRepresentable {
    @ObservedObject var history: GitHistory
    @ObservedObject var prefs: AppPreferences
    let scheme: ColorScheme

    func makeCoordinator() -> GitHistoryTable { GitHistoryTable(history) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.sync(scheme, language: prefs.resolvedLanguage) }
}

@MainActor
final class GitHistoryTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let history: GitHistory
    let scroll = NSScrollView()
    let table = Table()
    private var rows: [GitHistory.Row] = []
    private(set) var look = GitHistoryRow.Look(palette: SidebarPalette(scheme: .light), accent: .controlAccentColor, language: "en")
    private var cursor: String?
    private var popover: NSPopover?

    final class Table: NSTableView {
        weak var owner: GitHistoryTable?
        /// The keys were used last, so it is to be seen where they are.
        var showsCursor = false { didSet { if showsCursor != oldValue { owner?.markCursor() } } }

        override func keyDown(with event: NSEvent) { if owner?.pressed(event) != true { super.keyDown(with: event) } }
        override func mouseDown(with event: NSEvent) {
            showsCursor = false
            window?.makeFirstResponder(self)
            let row = row(at: convert(event.locationInWindow, from: nil))
            if row >= 0 { owner?.choose(row) }
        }
        override func menu(for event: NSEvent) -> NSMenu? {
            let row = row(at: convert(event.locationInWindow, from: nil))
            return row >= 0 ? owner?.menu(row) : nil
        }
        override func becomeFirstResponder() -> Bool {
            defer { showsCursor = NSApp.currentEvent?.type == .keyDown }
            return super.becomeFirstResponder()
        }
        override func resignFirstResponder() -> Bool { showsCursor = false; return super.resignFirstResponder() }
    }

    init(_ history: GitHistory) {
        self.history = history
        super.init()
        table.owner = self
        let column = NSTableColumn(identifier: .init("commit"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(history.t("Historial de Git"))
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 12, right: 0)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    // MARK: Following what is listed

    func sync(_ scheme: ColorScheme, language: String) {
        let look = GitHistoryRow.Look(palette: SidebarPalette(scheme: scheme), accent: history.accent, language: language)
        let looksOther = look != self.look
        self.look = look
        guard looksOther || rows != history.rows || cursor != history.cursor else { return }
        let hasMoved = cursor != history.cursor
        cursor = history.cursor
        if looksOther || rows != history.rows { take(history.rows, looksOther: looksOther) } else { markCursor() }
        if hasMoved { showCursor() }
    }

    /// Shows other rows, and leaves what is looked at where it is on the screen.
    private func take(_ new: [GitHistory.Row], looksOther: Bool) {
        let old = rows
        let clip = scroll.contentView, top = clip.bounds.minY
        let shown = table.rows(in: table.visibleRect)
        // At the very top what comes in above is to be seen.
        let kept: (key: String, offset: CGFloat)? = top <= 0 ? nil : {
            let visible = (shown.location..<max(shown.location, NSMaxRange(shown))).filter { old.indices.contains($0) && old[$0].canBeChosen }
            guard let row = visible.first(where: { old[$0].key == cursor }) ?? visible.first(where: { row in new.contains { $0.key == old[row].key } }) else { return nil }
            return (old[row].key, table.rect(ofRow: row).minY - top)
        }()
        rows = new
        var start = 0
        while start < old.count, start < new.count, old[start].key == new[start].key { start += 1 }
        if start == old.count, !looksOther {
            // More at the end, as when it is scrolled.
            if new.count > start { table.insertRows(at: IndexSet(start..<new.count)) }
            for row in 0..<start where old[row] != new[row] { fill(row) }
        } else {
            table.reloadData()
        }
        if let kept, let row = new.firstIndex(where: { $0.key == kept.key }) {
            let to = max(0, table.rect(ofRow: row).minY - kept.offset)
            if abs(to - clip.bounds.minY) > 0.5 {
                clip.scroll(to: NSPoint(x: 0, y: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: to), size: clip.bounds.size)).minY))
                scroll.reflectScrolledClipView(clip)
            }
        }
        markCursor()
    }

    private func fill(_ row: Int) { (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? GitHistoryRow)?.show(rows[row], look, in: self) }

    fileprivate func markCursor() {
        table.enumerateAvailableRowViews { view, row in
            (view.view(atColumn: 0) as? GitHistoryRow)?.isCursor = table.showsCursor && rows.indices.contains(row) && rows[row].key == cursor
        }
    }

    private func showCursor() {
        guard let row = rows.firstIndex(where: { $0.key == cursor }) else { return }
        table.scrollRowToVisible(row)
        if table.window?.firstResponder === table { NSAccessibility.post(element: table, notification: .selectedRowsChanged) }
    }

    @objc private func scrolled() {
        let last = NSMaxRange(table.rows(in: table.visibleRect)) - 1
        // Not while the table is being filled.
        DispatchQueue.main.async { [weak self] in
            guard let self, last >= 0 else { return }
            history.reached(last)
            // The commits of a merge may go on in the middle of the list.
            if rows.indices.contains(last), rows[last].wire?.inside == true { history.reached(last) }
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { GitHistoryRow.height(rows[row]) }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? GitHistoryRow ?? GitHistoryRow(id)
        view.show(rows[row], look, in: self)
        view.isCursor = table.showsCursor && rows[row].key == cursor
        if rows[row].wire?.inside == true, rows[row].wire?.goesOn == false { DispatchQueue.main.async { [weak self] in self?.history.reached(row) } }
        return view
    }

    // MARK: Choosing

    func choose(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        switch rows[row].what {
        case .work: history.choose(.work)
        case .commit(let commit): history.choose(.commit(commit))
        case .file(let file): history.choose(file)
        case .day, .end: break
        }
    }

    fileprivate func pressed(_ event: NSEvent) -> Bool {
        guard let key = event.specialKey else { return false }
        // Keys may come faster than the window is drawn.
        sync(look.palette.scheme, language: look.language)
        let at = rows.firstIndex { $0.key == cursor }
        func go(_ rows: some Sequence<Int>) -> Bool {
            table.showsCursor = true
            if let row = rows.first(where: { self.rows[$0].canBeChosen }) { choose(row) }
            return true
        }
        let isMenu = key == .f10 && event.modifierFlags.contains(.shift) || key == .carriageReturn && event.modifierFlags.contains(.control)
        let page = max(1, table.rows(in: table.visibleRect).length - 1)
        switch key {
        case _ where isMenu:
            guard let at, let menu = menu(at) else { return false }
            let frame = table.rect(ofRow: at)
            menu.popUp(positioning: menu.items.first, at: NSPoint(x: frame.minX + 40, y: frame.maxY), in: table)
            return true
        case _ where !event.modifierFlags.intersection([.command, .control, .option]).isEmpty: return false
        case .downArrow: return go((at.map { $0 + 1 } ?? 0)..<rows.count)
        case .upArrow: return go((0..<(at ?? rows.count)).reversed())
        case .pageDown: return go(min(rows.count, (at ?? 0) + page)..<rows.count)
        case .pageUp: return go((0...max(0, (at ?? 0) - page)).reversed())
        case .home: return go(rows.indices)
        case .end: return go(rows.indices.reversed())
        case .rightArrow, .leftArrow:
            guard let at, case .commit(let commit) = rows[at].what else { return true }
            if commit.isMerge, rows[at].wire != nil, history.isOpen(commit) != (key == .rightArrow) { history.toggle(commit) }
            return true
        default: return false
        }
    }

    // MARK: Menus

    fileprivate final class Item: NSMenuItem {
        private let run: () -> Void
        init(_ title: String, _ run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(act), keyEquivalent: "")
            target = self
        }
        required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        @objc private func act() { run() }
    }

    func menu(_ row: Int) -> NSMenu? {
        guard rows.indices.contains(row) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let t = { [history] in history.t($0) }
        switch rows[row].what {
        case .commit(let commit):
            menu.addItem(Item(t("Comparar con los archivos de ahora")) { [history] in history.compare(.init(from: .commit(commit), to: .present)) })
            menu.addItem(Item(t("Comparar con otro commit…")) { [weak self] in self?.askForOther(commit) })
            menu.addItem(Item(t("Copiar el identificador del commit")) { [history] in history.copyId(of: commit) })
        case .file(let file):
            let open = Item(t("Abrir el archivo de ahora")) { [history] in history.openPresent(file) }
            open.isEnabled = history.present(file) != nil
            menu.addItem(open)
            menu.addItem(Item(t("Historial de este archivo")) { [history] in history.showHistory(of: file.path) })
            let save = Item(t("Guardar esta versión como…")) { [history] in Task { await history.save(file) } }
            save.isEnabled = history.canSave(file)
            menu.addItem(save)
        default: return nil
        }
        return menu
    }

    private func askForOther(_ commit: GitLog.Commit) {
        guard let row = rows.firstIndex(where: { $0.key == commit.id }) else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: CommitChoice(history: history, commit: commit) { [weak self, history] other in
            self?.popover?.close()
            if let other { history.compare(commit, other) }
        })
        popover.show(relativeTo: table.rect(ofRow: row).insetBy(dx: 40, dy: 0), of: table, preferredEdge: .maxY)
        self.popover = popover
    }
}

/// One row, drawn by itself: only those on the screen exist.
final class GitHistoryRow: NSView {
    struct Look: Equatable {
        let palette: SidebarPalette
        let accent: NSColor
        let language: String
        static func == (a: Look, b: Look) -> Bool { a.palette.scheme == b.palette.scheme && a.accent == b.accent && a.language == b.language }
    }

    static func height(_ row: GitHistory.Row) -> CGFloat {
        switch row.what {
        case .day: return 32
        case .work: return 44
        case .commit: return row.wire?.inside == true ? 40 : 44
        case .file: return row.wire == nil ? 30 : 28
        case .end: return 40
        }
    }

    private var row = GitHistory.Row(what: .end)
    private var look: Look?
    private weak var table: GitHistoryTable?
    private let count = NSButton(title: "", target: nil, action: nil)
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    var isCursor = false { didSet { if isCursor != oldValue { needsDisplay = true } } }

    init(_ id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        count.isBordered = false
        count.target = self
        count.action = #selector(toggle)
        addSubview(count)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    @objc private func toggle() { if case .commit(let commit) = row.what { table?.history.toggle(commit) } }

    func show(_ row: GitHistory.Row, _ look: Look, in table: GitHistoryTable) {
        (self.row, self.look, self.table) = (row, look, table)
        isHovered = false
        needsDisplay = true
        needsLayout = true
        let history = table.history
        setAccessibilityElement(true)
        setAccessibilityRole(row.canBeChosen ? .button : .staticText)
        setAccessibilitySelected(row.isChosen)
        count.isHidden = row.count == nil
        if let number = row.count, case .commit(let commit) = row.what {
            let isOpen = row.wire?.opens == true, text = (number == 1 ? history.t("1 commit") : history.t("%d commits", number))
            count.attributedTitle = NSAttributedString(string: "\(text) \(isOpen ? "▴" : "▾")", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Self.second])
            count.setAccessibilityLabel("\(text), \(history.t(isOpen ? "Expandido" : "Contraído")), \(commit.subject)")
            count.toolTip = nil
        }
        switch row.what {
        case .day(let day): toolTip = nil; setAccessibilityLabel(history.t(Self.name(day)))
        case .work: toolTip = nil; setAccessibilityLabel(history.t("Cambios sin commit"))
        case .commit(let commit):
            toolTip = commit.message
            setAccessibilityLabel([commit.subject, details(commit)] .joined(separator: ", "))
        case .file(let file):
            toolTip = file.path + (file.from.map { "\n← " + $0 } ?? "")
            setAccessibilityLabel(file.path + (mark(file).map { ", " + $0.0 } ?? ""))
        case .end: toolTip = nil; setAccessibilityLabel(history.t("Este repositorio solo tiene la parte más reciente de su historial."))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let table, let at = table.table.row(for: self) as Int?, at >= 0 else { return false }
        table.choose(at)
        return true
    }
    override func accessibilityChildren() -> [Any]? { count.isHidden ? [] : [count] }

    override func layout() {
        super.layout()
        guard !count.isHidden else { return }
        let size = count.fittingSize, width = min(size.width, bounds.width * 0.44)
        count.frame = NSRect(x: bounds.width - 14 - width, y: (bounds.height - size.height) / 2, width: width, height: size.height)
    }

    // MARK: Words

    static func name(_ day: GitHistory.Day) -> String {
        switch day {
        case .today: return "Hoy"
        case .yesterday: return "Ayer"
        case .earlier: return "Antes (día)"
        }
    }

    private static var formatters: [String: DateFormatter] = [:]
    private static func formatter(_ template: String, _ language: String) -> DateFormatter {
        if let known = formatters[template + language] { return known }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.setLocalizedDateFormatFromTemplate(template)
        formatters[template + language] = formatter
        return formatter
    }

    /// "Ana · 10:30", or the day for one that is older.
    private func details(_ commit: GitLog.Commit) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(commit.time)), language = look?.language ?? "en"
        let isThisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        let when = Self.formatter(row.showsDate ? isThisYear ? "MMMd" : "yMMMd" : "jmm", language).string(from: date)
        return [commit.author, when].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func mark(_ file: GitLog.Entry) -> (String, NSColor)? {
        guard let table, let palette = look?.palette else { return nil }
        switch file.state {
        case .added: return (table.history.t("Nuevo (marca)"), NSColor(palette.change(.new)))
        case .deleted: return (table.history.t("Eliminado (marca)"), NSColor(palette.change(.deleted)))
        default: return nil
        }
    }

    // MARK: Drawing

    /// Where the line of a merge goes down.
    static let secondLine: CGFloat = 41
    static func fileStart(_ wire: GitHistory.Row.Wire?, isCompared: Bool) -> CGFloat { isCompared ? 18 : wire?.isBeside == true ? 58 : 40 }

    /// What a merge brought in.
    private static let second = MDColors.warning
    private static let secondWire = MDColors.warning.withAlphaComponent(0.45)

    override func draw(_ dirtyRect: NSRect) {
        guard let look, let history = table?.history else { return }
        let palette = look.palette, wire = row.wire, middle = bounds.midY
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 0), xRadius: 8, yRadius: 8)
        var isFile = false
        if case .file = row.what { isFile = true }
        if row.isChosen, !isFile { NSColor(palette.active(Color(nsColor: look.accent))).setFill(); box.fill() }
        else if isHovered, row.canBeChosen { NSColor(palette.hover).setFill(); box.fill() }
        if isCursor {
            look.accent.setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 7, dy: 1), xRadius: 7, yRadius: 7)
            ring.lineWidth = 2
            ring.stroke()
        }
        if let wire { draw(wire, middle, palette) }

        let end = (count.isHidden ? bounds.width : count.frame.minX + 6) - 16
        func text(_ string: String, _ font: NSFont, _ color: NSColor, x: CGFloat, y: CGFloat, to: CGFloat) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let line = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            line.draw(with: NSRect(x: x, y: y, width: max(0, to - x), height: ceil(font.ascender - font.descender) + 2), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        func two(_ title: String, _ details: String, x: CGFloat, to: CGFloat) {
            text(title, .systemFont(ofSize: 13, weight: row.isChosen ? .semibold : .medium), NSColor(palette.strong), x: x, y: middle - 18, to: to)
            text(details, .systemFont(ofSize: 11.5), NSColor(palette.label), x: x, y: middle + 1, to: to)
        }
        switch row.what {
        case .day(let day): text(history.t(Self.name(day)), .systemFont(ofSize: 11), NSColor(palette.label), x: wire == nil ? 18 : 40, y: 12, to: end)
        case .work: two(history.t("Cambios sin commit"), history.t("Ahora"), x: 40, to: end)
        case .commit(let commit):
            var to = end
            if !commit.tags.isEmpty {
                let tags = commit.tags.joined(separator: "  "), font = NSFont.systemFont(ofSize: 11)
                let width = min(ceil((tags as NSString).size(withAttributes: [.font: font]).width) + 1, bounds.width * 0.3)
                text(tags, font, NSColor(palette.label), x: to - width, y: middle - 7, to: to)
                to -= width + 8
            }
            two(commit.subject.isEmpty ? commit.short : commit.subject, details(commit), x: wire == nil ? 18 : wire!.inside ? 58 : wire!.opens ? 54 : 40, to: to)
        case .file(let file):
            var to = bounds.width - 16
            if let (mark, color) = mark(file) {
                let font = NSFont.systemFont(ofSize: 11), width = ceil((mark as NSString).size(withAttributes: [.font: font]).width) + 1
                text(mark, font, color, x: to - width, y: middle - 7, to: to)
                to -= width + 7
            }
            let font = NSFont.systemFont(ofSize: 13, weight: row.isChosen ? .semibold : .regular), x = Self.fileStart(row.wire, isCompared: history.comparison != nil)
            text(file.name, font, row.isChosen ? look.accent : NSColor(palette.text), x: x, y: middle - 9, to: to)
            if let folder = row.folder {
                let after = x + ceil((file.name as NSString).size(withAttributes: [.font: font]).width) + 8
                if after < to - 12 { text(folder, .systemFont(ofSize: 11), NSColor(palette.label), x: after, y: middle - 7, to: to) }
            }
        case .end:
            text(history.t("Este repositorio solo tiene la parte más reciente de su historial."), .systemFont(ofSize: 11), NSColor(palette.label), x: wire == nil ? 18 : 40, y: 12, to: end)
        }
    }

    private func draw(_ wire: GitHistory.Row.Wire, _ middle: CGFloat, _ palette: SidebarPalette) {
        let first: CGFloat = 23, second = Self.secondLine, line = NSColor(palette.faint).withAlphaComponent(0.6), dot = NSColor(palette.label)
        func stroke(_ color: NSColor, _ make: (NSBezierPath) -> Void) {
            let path = NSBezierPath()
            make(path)
            path.lineWidth = 2
            color.setStroke()
            path.stroke()
        }
        func straight(_ x: CGFloat, _ from: CGFloat, _ to: CGFloat, _ color: NSColor) { stroke(color) { $0.move(to: NSPoint(x: x, y: from)); $0.line(to: NSPoint(x: x, y: to)) } }
        let top = wire.above || wire.inside ? 0 : middle, bottom = wire.below || wire.inside ? bounds.maxY : middle
        if top < bottom { straight(first, top, bottom, line) }
        if wire.opens {
            stroke(Self.secondWire) { path in
                path.move(to: NSPoint(x: first, y: middle))
                path.curve(to: NSPoint(x: second, y: bounds.maxY), controlPoint1: NSPoint(x: second, y: middle), controlPoint2: NSPoint(x: second, y: middle + 8))
            }
        }
        var isCommit = false, isOpenDot = false, isHeading = false
        switch row.what {
        case .work: (isCommit, isOpenDot) = (true, true)
        case .commit(let commit): (isCommit, isOpenDot) = (true, commit.isMerge && !wire.inside)
        case .day: isHeading = true
        default: break
        }
        if !isCommit, !isHeading, wire.goesOn { straight(second, 0, bounds.maxY, Self.secondWire) }
        if wire.inside {
            straight(second, 0, wire.goesOn ? bounds.maxY : middle, Self.secondWire)
            if !wire.goesOn {
                stroke(Self.secondWire) { path in
                    path.move(to: NSPoint(x: second, y: middle))
                    path.curve(to: NSPoint(x: first, y: bounds.maxY - 1), controlPoint1: NSPoint(x: second, y: bounds.maxY - 4), controlPoint2: NSPoint(x: second - 4, y: bounds.maxY - 1))
                }
            }
        }
        guard isCommit else { return }
        let x = wire.inside ? second : first, color = wire.inside ? Self.second : row.isChosen ? look?.accent ?? dot : dot
        let circle = NSBezierPath(ovalIn: NSRect(x: x - 5, y: middle - 5, width: 10, height: 10))
        // The line stops short of the dot.
        NSColor(row.isChosen ? palette.top : palette.bottom).setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 8, y: middle - 8, width: 16, height: 16)).fill()
        if row.isChosen, let look { NSColor(palette.active(Color(nsColor: look.accent))).setFill(); NSBezierPath(ovalIn: NSRect(x: x - 8, y: middle - 8, width: 16, height: 16)).fill() }
        if isOpenDot {
            let ring = NSBezierPath(ovalIn: NSRect(x: x - 4, y: middle - 4, width: 8, height: 8))
            ring.lineWidth = 2
            color.setStroke()
            ring.stroke()
        } else {
            color.setFill()
            circle.fill()
        }
    }
}

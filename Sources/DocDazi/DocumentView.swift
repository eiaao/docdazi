import SwiftUI
import AppKit

enum DocumentMode: String, CaseIterable, Identifiable {
    case read, edit, source, split
    var id: String { rawValue }
}

/// Commands the store forwards to the live text views.
@MainActor
protocol DocumentEditing: AnyObject {
    func perform(_ action: FormatAction)
    func toggleTask(at offset: Int)
    func find(_ action: NSTextFinder.Action)
    /// Inserts text at the editor's cursor, as typing would (undoable).
    func insert(_ text: String)
    /// Where in the Markdown source the visible part of the document starts.
    func sourceOffsetAtTop() -> Int
}

/// Lays out the reader, the editor, or both side by side with a draggable divider.
final class DocumentContainerView: NSView {
    let editorPane: NSView
    let readerPane: NSView
    private let divider = SplitDivider()
    var mode: DocumentMode = .read { didSet { if mode != oldValue { needsLayout = true } } }
    var ratio: CGFloat = UserDefaults.standard.object(forKey: "splitRatio") as? CGFloat ?? 0.5

    init(editor: NSView, reader: NSView) {
        editorPane = editor
        readerPane = reader
        super.init(frame: .zero)
        addSubview(editor)
        addSubview(reader)
        addSubview(divider)
        divider.onDrag = { [weak self] x in
            guard let self, self.bounds.width > 0 else { return }
            self.ratio = min(0.75, max(0.25, x / self.bounds.width))
            UserDefaults.standard.set(self.ratio, forKey: "splitRatio")
            self.needsLayout = true
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        // Taken before the panes change size, and placed again once they have, against the final view.
        let editorOrigin = (editorPane as? NSScrollView)?.contentView.bounds.origin
        let size = bounds.size
        editorPane.isHidden = mode == .read
        readerPane.isHidden = mode == .edit || mode == .source
        divider.isHidden = mode != .split
        switch mode {
        case .read: readerPane.frame = bounds
        case .edit, .source: editorPane.frame = bounds
        case .split:
            let x = (size.width * ratio).rounded()
            editorPane.frame = NSRect(x: 0, y: 0, width: x, height: size.height)
            divider.frame = NSRect(x: x - 3, y: 0, width: 7, height: size.height)
            readerPane.frame = NSRect(x: x + 1, y: 0, width: max(0, size.width - x - 1), height: size.height)
        }
        // Split view lets the source scroll past its end, as VS Code does, so any heading can reach the top
        // and the reading side, which follows it, can show that heading too.
        if let scroll = editorPane as? NSScrollView, let editorOrigin {
            let bottom = mode == .split ? max(0, size.height - scroll.contentInsets.top - 40) : 0
            if scroll.contentInsets.bottom != bottom {
                scroll.contentInsets.bottom = bottom
                scroll.tile()
            }
            let clip = scroll.contentView
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: editorOrigin, size: clip.bounds.size)).origin)
            scroll.reflectScrolledClipView(clip)
        }
    }
}

private final class SplitDivider: NSView {
    var onDrag: ((CGFloat) -> Void)?
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDragged(with event: NSEvent) {
        guard let superview else { return }
        onDrag?(superview.convert(event.locationInWindow, from: nil).x)
    }
}

/// Shows one tab's reader/editor. The views live in the store's controller, so they survive tab switches.
struct DocumentView: NSViewRepresentable {
    @ObservedObject var store: ReaderStore

    func makeNSView(context: Context) -> NSView {
        let view = store.controller.container
        view.removeFromSuperview()
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { store.controller.sync() }
}

/// Owns the reading view (rendered) and the editor view (styled Markdown source).
@MainActor
final class DocumentController: NSObject, NSTextViewDelegate, DocumentEditing {
    unowned let store: ReaderStore
    private let readerScroll = NSScrollView()
    private let editorScroll = NSScrollView()
    let reader = MDTextView.make()
    let editor = MDTextView.make()
    lazy var container = DocumentContainerView(editor: editorScroll, reader: readerScroll)

    private var renderVersion = -1
    /// The render whose page is in the reading view.
    private var shownRender = -1
    private var contentVersion = -1
    private var typingVersion = -1
    private var scrollRequest = 0
    private var findRequest = 0
    private var styleKey = ""
    private var mode: DocumentMode?
    private var styler: MarkdownStyler?
    private var analysis = MarkdownStyler.Analysis()
    private var activeLines = NSRange(location: 0, length: 0)
    private var applying = false
    private var restyleWork: DispatchWorkItem?
    private var spyScheduled = false
    private var syncScheduled = false
    /// The comparison each view is marked from, and for the reading view also the render.
    private var editorMarked: LineResult?
    private var readerMarked: (result: LineResult, render: Int)?
    /// Placing marks runs off the main thread; only the latest placement is shown.
    private var editorMarksRequest = 0
    private var readerMarksRequest = 0
    /// Changes on the page whose words are still to be compared, once they are near the screen.
    private var unreadWords: [PageChanges.Group] = []
    private var changeRequest = 0
    private var cellPopover: NSPopover?
    /// The button beside what was selected with the mouse.
    private var offer: NSButton?
    /// The remarks on the page, and the request to go to one.
    private var notesRequest = 0
    private var notesShown: ShownNotes?
    private var noteShown = 0
    private struct ShownNotes: Equatable { let notes: [Note], places: [Int: FoundNote], render: Int, current: Int?, request: Int }
    /// What the earlier text on the page was made for.
    private var earlierRequest = -1
    private var earlierShown: (request: Int, all: Bool, open: Set<Int>)?

    init(store: ReaderStore) {
        self.store = store
        super.init()
        for (scroll, text) in [(readerScroll, reader), (editorScroll, editor)] {
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.automaticallyAdjustsContentInsets = false
            scroll.contentInsets = NSEdgeInsetsZero
            // The find bar would hide under the floating toolbar; keep it at the bottom.
            scroll.findBarPosition = .belowContent
            scroll.documentView = text
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            text.delegate = self
            text.onToggleTask = { [weak self] offset in self?.store.toggleTask(at: offset) }
            text.onOpenLink = { [weak self] url in _ = self?.store.follow(url) }
            text.onRunCode = { [weak self] code, language in self?.store.runCode(code, language: language) }
            text.onPasteImage = { [weak self] image in self?.store.saveImage(image) }
            text.onChangedCell = { [weak self] cell, rect in self?.show(cell, at: rect) }
            text.onChangeBar = { [weak self] group in self?.toggle(group.key) }
            text.onSelected = { [weak self] point in self?.offerNote(at: point) }
            text.back.onBack = { [weak self] spot in self.map { $0.store.workbench?.changes.putBack(spot, on: $0.store) } }
            text.onReturn = { [weak self] in self?.openChange() ?? false }
            text.localize = { [weak store] key in store?.t(key) ?? key }
            text.onFocus = { [weak self] in
                guard let self else { return }
                DispatchQueue.main.async { self.store.workbench?.focus(self.store) }
            }
        }
        reader.isEditable = false
        reader.isSelectable = true
        editor.isEditable = true
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.usesFontPanel = false
        editor.isContinuousSpellCheckingEnabled = false
        _ = container
        store.document = self
    }

    // MARK: Sync from the store

    func sync() {
        reader.columnWidth = store.columnWidth
        editor.columnWidth = store.mode == .source || store.mode == .split ? store.columnWidth + 60 : store.columnWidth
        // The document runs under the floating bars; its first line waits below them.
        for scroll in [readerScroll, editorScroll] where scroll.contentInsets.top != store.topInset {
            let atTop = scroll.contentView.bounds.minY <= -scroll.contentInsets.top + 1
            scroll.contentInsets.top = store.topInset
            // The room past the end of the split source depends on the top.
            container.needsLayout = true
            scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
            // The clip view only accepts the new top once the scroll view has re-tiled.
            scroll.tile()
            if atTop {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: -store.topInset))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        let compact: CGFloat = store.mode == .split ? 22 : 36
        reader.minimumInset = compact
        editor.minimumInset = compact
        reader.back.isExpected = store.mode == .read && store.prefs.showsLineChanges && !store.changesOffPage && (store.lineChanges.map { !$0.changes.isEmpty } ?? (store.workbench?.changes.of(store.fileURL)?.count ?? 0 > 0))
        reader.updateInsets()
        editor.updateInsets()
        reader.lineHeight = store.fontSize * 1.6
        reader.back.name(store.t("Restaurar"), store.t("Restaurar este cambio"), store.t("Deja este lugar como estaba"))
        reader.mdLayoutManager?.accent = store.accentNSColor
        editor.mdLayoutManager?.accent = store.accentNSColor
        for view in [reader, editor] {
            view.mdLayoutManager?.copiedLabel = store.t("Copiado")
            view.linkTextAttributes = [.foregroundColor: store.accentNSColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                       .cursor: NSCursor.pointingHand]
        }

        if contentVersion != store.contentVersion {
            contentVersion = store.contentVersion
            applying = true
            let caret = editor.selectedRange(), follow = store.didReplaceDocument ? { _ in 0 } : follower(from: editor.string, to: store.source)
            if typingVersion == store.typingVersion, let storage = editor.textStorage {
                // Around it the text is the same, so what was typed there can be undone once this was.
                if let (own, other) = storage.string.stretch(differingFrom: store.source) { storage.replaceCharacters(in: own, with: (store.source as NSString).substring(with: other)) }
            } else {
                editor.string = store.source
                editor.undoManager?.removeAllActions(withTarget: editor.textStorage as Any)
                editor.undoManager?.removeAllActions(withTarget: editor)
                typingVersion = store.typingVersion
            }
            applying = false
            let start = follow(caret.location)
            editor.setSelectedRange(NSRange(location: start, length: max(0, follow(NSMaxRange(caret)) - start)))
            styleKey = ""
        }
        let key = "\(store.mode.rawValue)|\(store.fontSize)|\(store.accent)|\(store.isDark)|\(store.fileURL?.path ?? "")|\(store.remoteImagesAllowed)|\(store.kind)|\(store.remoteURL?.absoluteString ?? "")"
        if key != styleKey, store.mode != .read {
            styleKey = key
            styler = MarkdownStyler(size: store.fontSize, accent: store.accentNSColor, live: store.mode == .edit,
                                    baseURL: store.fileURL?.deletingLastPathComponent())
            styler?.remoteImage = { [weak store] url in store?.cachedRemoteImage(url) }
            editor.isContinuousSpellCheckingEnabled = store.mode == .edit
            editor.isEditable = !store.isReadOnly
            editor.pastesMarkdown = store.kind.isMarkdown
            restyle()
        }
        if renderVersion != store.renderVersion {
            let sameDocument = renderVersion >= 0 && !store.didReplaceDocument
            renderVersion = store.renderVersion
            let origin = readerScroll.contentView.bounds.origin
            let selection = reader.selectedRange()
            // What was put on another document's page is nothing to this one.
            if !sameDocument { reader.earlier = [] }
            if sameDocument, let (render, patch) = store.pagePatch, render == renderVersion, shownRender == render - 1, let storage = reader.textStorage { patch.apply(to: storage) }
            else { show(store.rendered.text) }
            shownRender = renderVersion
            // Replacing the text leaves the selection at its end, and NSTextView scrolls the selection
            // back into view whenever it resizes, so put it back (or at the top for a new document).
            let length = reader.textStorage?.length ?? 0
            if sameDocument {
                reader.setSelectedRange(NSMaxRange(selection) <= length ? selection : NSRange(location: 0, length: 0))
                readerScroll.contentView.scroll(to: origin)
                readerScroll.reflectScrolledClipView(readerScroll.contentView)
            } else {
                reader.setSelectedRange(NSRange(location: 0, length: 0))
            }
            store.didReplaceDocument = false
        }
        if mode != store.mode { switchMode(to: store.mode) }
        if store.changesStale { Task { await store.refreshLineChanges() } }
        updateLineMarks()
        notesChanged()
        if scrollRequest != store.scrollRequest.id {
            scrollRequest = store.scrollRequest.id
            performScroll(store.scrollRequest)
            DispatchQueue.main.async { self.updateSpy() }
        }
        if findRequest != store.findRequest {
            findRequest = store.findRequest
            find(.showFindInterface)
        }
    }

    /// Puts a rendered page in the reading view. The old one is taken out first: replacing it puts each run in front
    /// of all the old ones, which took seconds in a long document.
    func show(_ page: NSAttributedString) {
        guard let storage = reader.textStorage else { return }
        storage.beginEditing()
        storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
        storage.append(page)
        storage.endEditing()
    }

    private var visibleText: MDTextView { store.mode == .read ? reader : editor }

    private func switchMode(to new: DocumentMode) {
        let old = mode
        mode = new
        offerNote(at: nil)
        var anchor: Int?
        if let old { anchor = old == .read ? sourceOffsetAtReaderTop() : editor.topVisibleCharacter() }
        container.mode = new
        container.layoutSubtreeIfNeeded()
        if new == .read {
            container.window?.makeFirstResponder(reader)
            if let anchor { DispatchQueue.main.async { self.reader.scrollCharacterToTop(self.store.rendered.renderedOffset(forSource: anchor)) } }
        } else {
            container.window?.makeFirstResponder(editor)
            if old == .read, let anchor {
                editor.setSelectedRange(NSRange(location: min(anchor, (editor.string as NSString).length), length: 0))
                DispatchQueue.main.async { self.editor.scrollCharacterToTop(anchor) }
            } else {
                DispatchQueue.main.async { self.editor.scrollRangeToVisible(self.editor.selectedRange()) }
            }
            if new == .split { DispatchQueue.main.async { self.syncReaderToEditor() } }
        }
        updateSpy()
    }

    /// Split view: the reading pane follows the editor.
    private func syncReaderToEditor() {
        guard store.mode == .split else { return }
        reader.scrollCharacterToTop(store.rendered.renderedOffset(forSource: editor.topVisibleCharacter()), offset: 14)
    }

    func sourceOffsetAtTop() -> Int {
        store.mode == .read ? sourceOffsetAtReaderTop() : editor.topVisibleCharacter()
    }

    private func sourceOffsetAtReaderTop() -> Int {
        guard let storage = reader.textStorage, storage.length > 0 else { return 0 }
        return store.rendered.sourceOffset(forRendered: reader.topVisibleCharacter())
    }

    private func performScroll(_ request: ScrollRequest) {
        switch request.target {
        case .top:
            visibleText.scrollCharacterToTop(0)
            // A new tab gets its size, and the bars their height, a moment later.
            DispatchQueue.main.async { [weak self] in self?.visibleText.scrollCharacterToTop(0) }
        case .source(let offset):
            let go = { [weak self] in
                guard let self else { return }
                if self.store.mode == .read || self.store.mode == .split {
                    let target = self.store.kind.isMarkdown ? self.store.rendered.renderedOffset(forSource: offset) : offset
                    self.reader.scrollCharacterToTop(target)
                }
                if self.store.mode != .read { self.editor.scrollCharacterToTop(offset) }
            }
            go()
            DispatchQueue.main.async(execute: go)
        case .bottom:
            // A new tab has no size yet on the first pass; scroll once it has been laid out.
            DispatchQueue.main.async { [weak self] in
                guard let view = self?.visibleText else { return }
                if let layout = view.layoutManager, let container = view.textContainer { layout.ensureLayout(for: container) }
                view.scrollToEndOfDocument(nil)
            }
        case .heading(let item):
            if store.mode != .edit && store.mode != .source { reader.scrollCharacterToTop(item.range.location) }
            if store.mode != .read {
                let location = min(item.source, (editor.string as NSString).length)
                editor.setSelectedRange(NSRange(location: location, length: 0))
                editor.scrollCharacterToTop(location)
            }
        case .none:
            break
        }
    }

    // MARK: Editor styling

    private func currentActiveLines() -> NSRange {
        guard let storage = editor.textStorage else { return NSRange(location: 0, length: 0) }
        return storage.mutableString.lineRange(for: editor.selectedRange())
    }

    private func restyle() {
        if !store.kind.isMarkdown { styleAsCode(); return }
        guard let styler, let storage = editor.textStorage else { return }
        analysis = styler.analyze(storage.string)
        activeLines = currentActiveLines()
        applying = true
        styler.apply(analysis, to: storage, active: activeLines)
        editor.layoutManager?.invalidateGlyphs(forCharacterRange: NSRange(location: 0, length: storage.length), changeInLength: 0, actualCharacterRange: nil)
        editor.typingAttributes = styler.baseAttributes
        applying = false
    }

    /// Code, data and plain text are edited as they are: one font, highlighted when there is a language.
    private func styleAsCode() {
        guard let storage = editor.textStorage else { return }
        let kind = store.kind
        let font = kind.isMonospaced
            ? NSFont.monospacedSystemFont(ofSize: store.fontSize * 0.86, weight: .regular)
            : NSFont.systemFont(ofSize: store.fontSize)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = store.fontSize * (kind.isMonospaced ? 0.2 : 0.3)
        style.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width * 4
        style.tabStops = []
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        let full = NSRange(location: 0, length: storage.length)
        applying = true
        storage.beginEditing()
        storage.setAttributes(base, range: full)
        if let language = kind.language, storage.length < 400_000 {
            SyntaxHighlighter.highlight(storage, range: full, language: language)
        }
        storage.endEditing()
        editor.typingAttributes = base
        applying = false
    }

    private func scheduleRestyle() {
        restyleWork?.cancel()
        let length = editor.textStorage?.length ?? 0
        guard length > 120_000 else { restyle(); return }
        let work = DispatchWorkItem { [weak self] in self?.restyle() }
        restyleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func textDidChange(_ notification: Notification) {
        guard !applying, notification.object as? NSTextView === editor else { return }
        store.editorDidChange(editor.string)
        if mode != .read { scheduleRestyle() }
    }

    /// Places the latest comparison beside the editor and the reading view, each only while it shows the text
    /// version the comparison read. Until then the earlier marks stay where they were.
    private func updateLineMarks() {
        let result = store.prefs.showsLineChanges ? store.lineChanges : nil
        guard let result else {
            editorMarked = nil
            editorMarksRequest += 1
            editor.lineChanges = []
            if readerMarked != nil { mark(PageChanges()) }
            readerMarked = nil
            readerMarksRequest += 1
            return
        }
        if result.textVersion == store.textVersion, result != editorMarked {
            editorMarked = result
            editorMarksRequest += 1
            let request = editorMarksRequest, text = store.source
            Task.detached(priority: .utility) { [weak self] in
                let lines = TextLines(text)
                let marks = result.changes.map { LineMark(kind: $0.kind, range: lines.characters(of: $0.lines)) }
                await MainActor.run { [weak self] in
                    guard let self, self.editorMarksRequest == request else { return }
                    self.editor.lineChanges = marks
                }
            }
        }
        if result.textVersion == store.renderedTextVersion, readerMarked?.result != result || readerMarked?.render != renderVersion {
            readerMarked = (result, renderVersion)
            readerMarksRequest += 1
            let request = readerMarksRequest, rendered = store.rendered, kind = store.kind
            func place(_ page: PageChanges) {
                store.changesFound(offPage: page.offPage)
                mark(page)
                goToRequestedChange()
            }
            if let patch = store.pagePatch, patch.render == renderVersion {
                // A place went back: the page and what is left on it are painted together.
                place(PageChanges(result, on: rendered, kind: kind))
            } else {
                Task.detached(priority: .userInitiated) { [weak self] in
                    let page = PageChanges(result, on: rendered, kind: kind)
                    await MainActor.run { [weak self] in if self?.readerMarksRequest == request { place(page) } }
                }
            }
        }
        showHere()
        showEarlier()
        goToRequestedChange()
    }

    // MARK: Changes on the page

    /// The place gone to last. While the source is beside the page only that is worked on.
    private func showHere() {
        let page = reader.pageChanges, spot = store.changeAt.flatMap(page.spot(of:))
        // Of a table the row that would go back, not all that changed beside it.
        reader.here = store.changeAt.flatMap { place in page.spots.count { $0.place == place } > 1 ? spot?.range : page.group(of: place)?.range }
        let isShown = store.mode == .read
        reader.back.show(isShown ? page.spots : [], here: isShown ? spot : nil)
    }

    private func mark(_ page: PageChanges) {
        if let layout = reader.layoutManager, let length = reader.textStorage?.length {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
        }
        cellPopover?.close()
        reader.pageChanges = page
        reader.lineChanges = page.marks
        showHere()
        unreadWords = page.groups.filter(\.hasWords)
        earlierShown = nil
        showEarlier()
        paintWords()
    }

    /// Puts what stood on the page before where it was: a line for what was taken out, the text itself where that was asked for.
    private func showEarlier() {
        let page = reader.pageChanges
        let wanted = (request: readerMarksRequest, all: store.showsOriginals, open: store.openChanges)
        if let shown = earlierShown, shown == wanted { return markHere() }
        earlierShown = wanted
        guard !page.groups.isEmpty, let old = readerMarked?.result.old?.components(separatedBy: "\n") else {
            if !reader.earlier.isEmpty { reader.keepingPlace { reader.earlier = [] } }
            return
        }
        let known = Dictionary(grouping: reader.earlier, by: \.key)
        var items: [EarlierText] = []
        func add(_ item: EarlierText) {
            // One that stays as it is keeps its view, and the words that were found in it.
            if let same = known[item.key]?.first(where: { $0.place == item.place && $0.isOpen == item.isOpen && $0.title == item.title }), sameRequest { items.append(same); return }
            item.onToggle = { [weak self] in self?.toggle(item.key) }
            items.append(item)
        }
        func above(_ character: Int) -> EarlierText.Place {
            if character == 0, let row = reader.firstRow { return .row(row) }
            return .above(character)
        }
        let sameRequest = earlierRequest == readerMarksRequest
        earlierRequest = readerMarksRequest
        for group in page.groups {
            let open = store.isOpen(group.key), lines = old[group.old]
            switch group.kind {
            case .added: break
            case .deleted, .hidden:
                let count = group.old.count
                let says = !page.byLine ? store.t(group.kind == .hidden ? "Aquí cambió algo que no se ve en la página." : "Aquí se quitó un trozo.")
                    : count == 1 ? store.t("Aquí se quitó una línea.") : String(format: store.t("Aquí se quitaron %d líneas."), count)
                let hidden = group.kind == .hidden
                add(EarlierText(key: group.key, places: group.places, place: above(group.range.location), title: titled(says, open), isOpen: open,
                                label: page.byLine ? nil : store.t(hidden ? "Antes" : "Quitado"), isPlain: page.byLine) { [unowned self] in
                    Self.struck(hidden ? code(lines) : earlierText(lines))
                })
            case .modified where group.hasWords && open:
                add(EarlierText(key: group.key, places: group.places, place: .above(group.range.location), isOpen: true,
                                label: page.byLine ? nil : store.t("Antes"), isPlain: page.byLine) { [unowned self] in earlierText(lines) })
            case .modified: break
            }
        }
        for cut in page.cuts {
            let open = store.isOpen(cut.key)
            let says = cut.rows.count == 1 ? store.t("Aquí se quitó una fila.") : String(format: store.t("Aquí se quitaron %d filas."), cut.rows.count)
            add(EarlierText(key: cut.key, places: [cut.place], place: cut.cells.isEmpty ? .above(cut.location) : .row(cut.cells), title: titled(says, open), isOpen: open) { [unowned self] in
                earlierRenderer().earlier(rows: cut.rows)
            })
        }
        for cell in page.cells where store.isOpen(cell.key) {
            add(EarlierText(key: cell.key, places: [cell.place], place: .cell(cell.range, columns: cell.columns), isOpen: true) { [unowned self] in
                NSAttributedString(string: "\(store.t("Antes")): \(cell.was.isEmpty ? store.t("vacío") : cell.was)",
                                   attributes: [.font: NSFont.systemFont(ofSize: store.fontSize * 0.8), .foregroundColor: NSColor.secondaryLabelColor])
            })
        }
        reader.keepingPlace { reader.earlier = items }
        markHere()
        // The words that went are to be marked in what was opened just now.
        let opened = Set(items.filter { $0.title == nil && $0.isOpen && known[$0.key]?.contains(where: { $0.isOpen }) != true }.map(\.key))
        unreadWords += page.groups.filter { group in group.hasWords && opened.contains(group.key) && !unreadWords.contains { $0.key == group.key } }
        paintWords()
    }

    private func markHere() {
        for item in reader.earlier where item.title != nil { item.view.isHere = store.changeAt.map(item.places.contains) ?? false }
    }

    private func titled(_ says: String, _ open: Bool) -> String { "\(says) \(store.t(open ? "Ocultar" : "Ver"))" }

    private static func struck(_ text: NSAttributedString) -> NSAttributedString {
        let struck = NSMutableAttributedString(attributedString: text)
        EarlierText.strike(NSRange(location: 0, length: struck.length), in: struck)
        return struck
    }

    /// Opens or closes the earlier text of a place, by a click on its bar or its line.
    private func toggle(_ key: Int) {
        store.toggleChange(key)
        showEarlier()
        // What came in above the first line on the screen is brought into view.
        guard store.isOpen(key), let item = reader.earlier.first(where: { $0.key == key && $0.isOpen }), item.view.superview === reader else { return }
        let top = reader.visibleRect.minY + store.topInset
        if item.view.frame.minY < top {
            let clip = readerScroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: max(-store.topInset, item.view.frame.minY - 40 - store.topInset)))
            readerScroll.reflectScrolledClipView(clip)
        }
    }

    /// Return, at the place gone to last.
    private func openChange() -> Bool {
        guard let place = store.changeAt, let group = reader.pageChanges.group(of: place), group.kind != .added else { return false }
        if !store.isOpen(group.key), let cell = reader.pageChanges.cells.first(where: { $0.place == place }) { reader.show(cell) } else { toggle(group.key) }
        return true
    }

    /// Colours the words that changed in what is on the screen or about to be.
    private func paintWords() {
        guard !unreadWords.isEmpty, let storage = reader.textStorage else { return }
        let near = reader.characters(in: reader.visibleRect.insetBy(dx: 0, dy: -reader.visibleRect.height))
        let groups = unreadWords.filter { NSIntersectionRange($0.range, near).length > 0 }
        guard !groups.isEmpty, let old = readerMarked?.result.old?.components(separatedBy: "\n") else { return }
        unreadWords.removeAll { NSIntersectionRange($0.range, near).length > 0 }
        let request = readerMarksRequest
        for group in groups where group.range.length <= Self.mostCompared {
            let opened = reader.earlier.first { $0.key == group.key && $0.title == nil && $0.isOpen }
            let before = opened?.text ?? earlierText(old[group.old]), now = storage.attributedSubstring(from: group.range)
            Task.detached(priority: .userInitiated) { [weak self] in
                let words = WordDiff.words(in: now, NSRange(location: 0, length: now.length))
                let earlier = WordDiff.words(in: before, NSRange(location: 0, length: before.length))
                let found = WordDiff.compare(earlier, words)
                let ranges = found.map { WordDiff.ranges($0.now, of: words) } ?? []
                let gone = found.map { WordDiff.ranges($0.old, of: earlier) } ?? []
                await MainActor.run { [weak self] in
                    guard let self, self.readerMarksRequest == request else { return }
                    opened?.strike(gone)
                    for range in ranges {
                        self.reader.layoutManager?.addTemporaryAttribute(.backgroundColor, value: MDColors.new,
                                                                         forCharacterRange: NSRange(location: group.range.location + range.location, length: range.length))
                    }
                }
            }
        }
    }

    /// A longer stretch, such as a whole file in one block of code, is not compared word by word.
    private static let mostCompared = 200_000

    /// Earlier lines as they read on this page.
    private func earlierText(_ lines: ArraySlice<String>) -> NSAttributedString {
        reader.pageChanges.byLine ? code(lines) : earlierRenderer().earlier(lines)
    }

    private func earlierRenderer() -> MarkdownRenderer {
        let renderer = MarkdownRenderer(size: store.fontSize * 0.94, accent: store.accentNSColor, language: store.resolvedLanguage)
        renderer.dark = store.isDark
        // Formulas and diagrams as they are written.
        renderer.math = { _, _ in nil }
        return renderer
    }

    /// Lines as they are written: in the font of the page where that shows the file line by line.
    private func code(_ lines: ArraySlice<String>) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = store.fontSize * (store.kind == .text ? 0.3 : 0.22)
        if store.kind != .text, reader.pageChanges.byLine { style.headIndent = 18; style.firstLineHeadIndent = 18 }
        let font = store.kind == .text ? NSFont.systemFont(ofSize: store.fontSize) : NSFont.monospacedSystemFont(ofSize: store.fontSize * 0.8, weight: .regular)
        return NSAttributedString(string: lines.joined(separator: "\n"), attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style])
    }

    /// Goes to the change that was asked for, once its marks are on the page and the page has its size.
    private func goToRequestedChange() {
        let (id, place, quietly) = store.changeRequest
        guard changeRequest != id, store.mode == .read, mode == .read, readerMarked?.result == store.lineChanges,
              reader.pageChanges.group(of: place) != nil || !reader.lineChanges.isEmpty, reader.visibleRect.height > 0 else { return }
        changeRequest = id
        // After what the mode and the document just opened still have to scroll.
        DispatchQueue.main.async { [weak self, weak store] in
            DispatchQueue.main.async { if store != nil { self?.goTo(place, quietly) } }  // The tab may be closed by then.
        }
    }

    private func goTo(_ place: Int, _ quietly: Bool) {
        guard let target = reader.pageChanges.targets[place] else {
            store.workbench?.notify(store.t("Este cambio no está en la vista de lectura. Míralo en el código fuente."))
            return
        }
        // From the button of one place on to the next.
        if !(container.window?.firstResponder is BackButton) { container.window?.makeFirstResponder(reader) }
        let view = reader.visibleRect
        let top = view.minY + store.topInset
        let room = view.maxY - top
        let shown = reader.characters(in: view)
        var fits = target.location >= shown.location && NSMaxRange(target) <= NSMaxRange(shown)
        if fits {
            let area = reader.area(of: target)
            fits = area.minY >= top + 40 && area.maxY <= view.maxY - 40
        }
        if !fits {
            reader.scrollCharacterToTop(target.location, offset: 0)
            let height = target.length > 20_000 ? room : reader.area(of: target).height
            // With what is shown above it, as far as there is room for both.
            let above = reader.mdLayoutManager?.room(above: target.location) ?? 0
            reader.scrollCharacterToTop(target.location, offset: min(max(40, (room - height - above) / 3) + above, max(40, room - 60)))
        }
        if !quietly, let cell = reader.pageChanges.cells.first(where: { $0.place == place }) {
            let focused = container.window?.firstResponder
            reader.show(cell)
            // What says what it was takes the keyboard: that stays with the page.
            container.window?.makeFirstResponder(focused)
        }
    }

    // MARK: Remarks

    /// On a file whose lines are known. Not the end of a long log.
    private var canNote: Bool { store.fileURL != nil && store.kind.viewer == nil && !store.showsOnlyLogEnd && store.earlier == nil }
    private var isOnPage: Bool { store.mode == .read || store.mode == .split && container.window?.firstResponder === reader }

    /// What a remark would be about: the selection, or the change the user went to. Nil when that is nothing.
    var noteTarget: NoteTarget? {
        guard canNote else { return nil }
        let view = isOnPage ? reader : editor, selection = view.selectedRange()
        guard isOnPage else {
            guard selection.length > 0, let place = PageLines.place(of: selection, inSource: store.source, store.rendered.outline) else { return nil }
            return NoteTarget(place: place, text: store.source, view: view, rect: view.shown(of: selection))
        }
        guard let lines = PageLines(store.rendered, store.kind) else { return nil }
        if selection.length > 0 {
            return lines.place(of: selection).map { NoteTarget(place: $0, text: store.rendered.source, view: view, rect: view.shown(of: selection)) }
        }
        guard store.mode == .read, let at = store.changeAt, let result = store.lineChanges, result.textVersion == store.renderedTextVersion,
              let group = reader.pageChanges.group(of: at) else { return nil }
        return NoteTarget(place: lines.place(of: result.changes[at]), text: store.rendered.source, view: view, rect: view.shown(of: group.range))
    }

    /// Something is selected on a page that does not show the lines of the file.
    var hasUnknownSelection: Bool { isOnPage && reader.selectedRange().length > 0 }

    /// The remarks are others, or somewhere else; or the page is another.
    func notesChanged() {
        let notes = store.workbench?.notes
        // Who does not work with an AI sees nothing new.
        reader.onCell = canNote && notes?.isEngaged == true ? { [weak self] index, rect in self?.show(cellAt: index, rect) } : nil
        for view in [reader, editor] { view.onWriteNote = canNote ? { [weak self] in self?.writeNote() } : nil }
        let own = canNote ? notes?.mine.filter { $0.state != .solved && $0.file == store.fileURL?.standardizedFileURL.path } ?? [] : []
        guard let notes, !own.isEmpty else {
            notesShown = nil
            notesRequest += 1
            if !reader.pageNotes.pins.isEmpty { mark(PageNotes()) }
            return
        }
        guard let places = notes.places(of: store, in: store.rendered.source) else { return }
        let wanted = ShownNotes(notes: own, places: places, render: store.renderVersion, current: notes.isOpen ? notes.current : nil, request: notes.request.id)
        guard wanted != notesShown else { return }
        notesShown = wanted
        notesRequest += 1
        let request = notesRequest, page = store.rendered, kind = store.kind
        Task.detached(priority: .userInitiated) { [weak self] in
            let found = PageNotes(own, places, on: page, kind)
            await MainActor.run { [weak self] in
                guard let self, self.notesRequest == request else { return }
                self.mark(found)
            }
        }
    }

    private func mark(_ notes: PageNotes) {
        reader.pageNotes = notes
        let bench = store.workbench
        reader.showPins(current: bench?.notes.isOpen == true ? bench?.notes.current : nil, label: { "\(store.t("Nota")) \($0)" }) { bench?.notes.show($0) }
        guard let request = bench?.notes.request, noteShown != request.id, let pin = notes.pins.first(where: { $0.id == request.note }), store.mode == .read, reader.visibleRect.height > 0 else { return }
        noteShown = request.id
        // After what the mode and the document just opened still have to scroll.
        DispatchQueue.main.async { [weak self] in
            DispatchQueue.main.async { self?.reader.scrollCharacterToTop(pin.range.location, offset: 60) }
        }
    }

    /// The button beside what was selected, for one who works with an AI.
    private func offerNote(at point: NSPoint?) {
        offer?.removeFromSuperview()
        offer = nil
        guard let point, let notes = store.workbench?.notes, notes.isEngaged, notes.compose == nil, isOnPage, noteTarget != nil else { return }
        let button = NSButton(title: store.t("Escribir una nota"), image: NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)!, target: self, action: #selector(writeNote))
        button.bezelStyle = .rounded
        button.refusesFirstResponder = true
        button.sizeToFit()
        let shown = reader.visibleRect
        button.frame.origin = NSPoint(x: max(shown.minX + 8, min(point.x, shown.maxX - button.frame.width - 8)), y: min(reader.shown(of: reader.selectedRange()).maxY + 6, shown.maxY - button.frame.height - 8))
        reader.addSubview(button)
        offer = button
    }

    @objc private func writeNote() {
        offerNote(at: nil)
        Task { await store.workbench?.notes.write(on: store) }
    }

    /// The way to write about a cell.
    private func show(cellAt index: Int, _ rect: NSRect) {
        let text = (store.rendered.text.string as NSString)
        let own = text.substring(with: text.paragraphRange(for: NSRange(location: index, length: 0))).trimmingCharacters(in: .whitespacesAndNewlines)
        show(CellWas(was: nil, now: own, prefs: store.prefs, write: writeAbout(cellAt: index, rect)), at: rect)
    }

    private func writeAbout(cellAt index: Int, _ rect: NSRect) -> (() -> Void)? {
        guard canNote, let bench = store.workbench, bench.notes.isEngaged else { return nil }
        return { [weak self] in
            guard let self else { return }
            cellPopover?.close()
            guard let place = PageLines(store.rendered, store.kind)?.place(ofCellAt: index) else {
                bench.notify(store.t("Aquí no se sabe de qué línea es. Selecciónalo en el código fuente."))
                return
            }
            Task { await bench.notes.write(on: self.store, NoteTarget(place: place, text: self.store.rendered.source, view: self.reader, rect: rect)) }
        }
    }

    private func show(_ cell: PageChanges.Cell, at rect: NSRect) {
        show(CellWas(was: cell.was, now: cell.now, prefs: store.prefs, write: writeAbout(cellAt: cell.range.location, rect)), at: rect)
    }

    private func show(_ cell: CellWas, at rect: NSRect) {
        cellPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: cell)
        popover.show(relativeTo: rect, of: reader, preferredEdge: .maxY)
        cellPopover = popover
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if offer != nil, reader.selectedRange().length == 0 { offerNote(at: nil) }
        guard !applying, notification.object as? NSTextView === editor, mode == .edit,
              let styler, let storage = editor.textStorage else { return }
        let new = currentActiveLines()
        guard new != activeLines else { return }
        let ranges = MarkdownStyler.sensitiveRanges(analysis, old: activeLines, new: new, in: storage)
        activeLines = new
        guard !ranges.isEmpty else { return }
        applying = true
        for range in ranges {
            let lines = storage.mutableString.lineRange(for: NSIntersectionRange(range, NSRange(location: 0, length: storage.length)))
            styler.apply(analysis, to: storage, active: new, range: lines)
            editor.layoutManager?.invalidateGlyphs(forCharacterRange: lines, changeInLength: 0, actualCharacterRange: nil)
        }
        applying = false
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard textView === editor else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)): return editor.continueBlockOnNewline()
        case #selector(NSResponder.insertTab(_:)): return editor.shiftListItems(outdent: false)
        case #selector(NSResponder.insertBacktab(_:)): return editor.shiftListItems(outdent: true)
        default: return false
        }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }
        return store.follow(url)
    }

    // MARK: Scroll spy

    @objc private func scrolled(_ notification: Notification) {
        // Only scrolling moves the clip view; a log growing underneath does not. So this tracks
        // whether the reader chose to stay at the end.
        if store.kind == .log, let clip = notification.object as? NSClipView, clip === readerScroll.contentView {
            let height = clip.documentView?.frame.height ?? 0
            store.followsEnd = clip.bounds.maxY >= height - 40
        }
        if store.mode == .split, (notification.object as? NSView) === editorScroll.contentView, !syncScheduled {
            syncScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.syncScheduled = false
                self?.syncReaderToEditor()
            }
        }
        if (notification.object as? NSView) === readerScroll.contentView { reader.showEarlier(); reader.placePins(); reader.back.moved() }
        // The outline highlight and the footer percentage redraw the window's SwiftUI layer, sidebar
        // included. Updating them on every frame made scrolling stutter, so do it at most 4 times a second.
        guard !spyScheduled else { return }
        spyScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.spyScheduled = false
            self?.updateSpy()
        }
    }

    private func updateSpy() {
        paintWords()
        if let file = store.fileURL, store.kind != .log {
            // Markdown maps the rendered text back to its source; other files read as they are.
            let offset = store.mode == .read ? (store.kind.isMarkdown ? sourceOffsetAtReaderTop() : reader.topVisibleCharacter())
                                             : editor.topVisibleCharacter()
            ReadingPositions.remember(offset, for: file)
        }
        let outline = store.rendered.outline
        guard !outline.isEmpty else { store.setCurrentHeading(nil, progress: progress()); return }
        let heading: Int?
        if store.mode == .read {
            let index = reader.topVisibleCharacter() + 1
            heading = outline.last(where: { $0.range.location <= index })?.id ?? outline.first?.id
        } else {
            let index = editor.topVisibleCharacter() + 1
            heading = outline.last(where: { $0.source <= index })?.id ?? outline.first?.id
        }
        store.setCurrentHeading(heading, progress: progress())
    }

    private func progress() -> Double {
        let scroll = store.mode == .read ? readerScroll : editorScroll
        let top = scroll.contentInsets.top
        let total = (scroll.documentView?.frame.height ?? 0) + top - scroll.contentView.bounds.height
        guard total > 1 else { return 1 }
        return min(1, max(0, (scroll.contentView.bounds.minY + top) / total))
    }

    // MARK: DocumentEditing

    func perform(_ action: FormatAction) {
        container.window?.makeFirstResponder(editor)
        editor.perform(action)
    }

    func toggleTask(at offset: Int) {
        guard let text = editor.textStorage?.mutableString, offset + 2 < text.length, text.character(at: offset) == 91 else { return }
        let checked = text.character(at: offset + 1) != 32
        editor.replace(NSRange(location: offset + 1, length: 1), with: checked ? " " : "x")
        if store.mode == .read { store.renderNow() }
    }

    func insert(_ text: String) {
        let range = editor.selectedRange()
        editor.insertText(text, replacementRange: range)
    }

    func find(_ action: NSTextFinder.Action) {
        let target = visibleText
        container.window?.makeFirstResponder(target)
        let item = NSMenuItem()
        item.tag = action.rawValue
        target.performFindPanelAction(item)
    }
}

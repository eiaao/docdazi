import AppKit

/// What a remark would be about: the place in `text`, and where on the screen that is.
struct NoteTarget {
    let place: NotePlace
    let text: String
    let view: NSView
    let rect: NSRect
}

/// Which lines of its file each part of a reading page shows, and the other way round. Only for pages that show the
/// lines of a file: not for a drawing, a notebook, or JSON laid out for reading.
struct PageLines {
    let page: RenderedDocument
    let kind: DocumentKind
    private let text: TextLines
    private var letters: NSString { page.text.string as NSString }

    init?(_ page: RenderedDocument, _ kind: DocumentKind) {
        guard !PageChanges.isOffPage(kind, page.source) else { return nil }
        self.page = page
        self.kind = kind
        text = TextLines(page.source)
    }

    /// Shown line by line, from this character on: code has a line in front that makes room for its header.
    private var lineByLine: Int? {
        switch kind {
        case .markdown, .table: nil
        case .code: 2
        default: 0
        }
    }

    private func span(_ block: RenderedBlock) -> Range<Int> { text.line(at: block.source.location)..<text.line(at: NSMaxRange(block.source) - 1) + 1 }

    /// The box of code a block is, and the line of the file its first line of code is on.
    private func code(_ block: RenderedBlock) -> (range: NSRange, first: Int)? {
        let blocks = page.text.attribute(.mdBlocks, at: block.rendered.location, effectiveRange: nil) as? MDBlockStack
        guard let box = blocks?.items.last, box.kind == .code, box.range.location == block.rendered.location, let code = box.code else { return nil }
        let lines = span(block)
        // After the fence, where there is one.
        return (box.range, lines.lowerBound + (lines.count > code.components(separatedBy: "\n").count ? 1 : 0))
    }

    private func isTable(_ block: RenderedBlock) -> Bool {
        table(at: block.rendered.location) != nil && PageChanges.isTable(page.source as NSString, text, at: span(block).lowerBound)
    }

    private func table(at offset: Int) -> NSTextTableBlock? {
        guard offset < page.text.length else { return nil }
        return (page.text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock
    }

    // MARK: From the page to the file

    private func block(at offset: Int) -> RenderedBlock? { page.blocks.last { $0.source.length > 0 && NSLocationInRange(offset, $0.rendered) } }

    /// The lines of what is at a place of a Markdown page: of its block, or in code and tables the line itself.
    private func lines(at offset: Int) -> Range<Int> {
        guard let block = block(at: offset) else {
            let line = text.line(at: page.sourceOffset(forRendered: offset))
            return line..<line + 1
        }
        let lines = span(block)
        if let (range, first) = code(block) {
            let line = min(first + letters.substring(with: NSRange(location: range.location, length: offset - range.location)).utf16.count { $0 == 10 }, lines.upperBound - 1)
            return line..<line + 1
        }
        if isTable(block), let row = table(at: offset)?.startingRow { let line = lines.lowerBound + Self.line(ofRow: row); return line..<line + 1 }
        return lines
    }

    /// Rows of a table in Markdown: the head, the line under it, and one line each.
    private static func line(ofRow row: Int) -> Int { row == 0 ? 0 : row + 1 }

    private func heading(above line: Int) -> String {
        let offset = text.characters(of: line..<line + 1).location
        return page.outline.last { $0.source <= offset }?.title ?? ""
    }

    /// What a selection is about; nil when it has nothing to read, or its lines are not known.
    func place(of selection: NSRange) -> NotePlace? {
        let space = CharacterSet.whitespacesAndNewlines
        let first = letters.rangeOfCharacter(from: space.inverted, options: [], range: selection)
        guard first.location != NSNotFound else { return nil }
        let last = letters.rangeOfCharacter(from: space.inverted, options: .backwards, range: selection)
        let own = NSUnionRange(first, last)
        if let start = lineByLine {
            guard own.location >= start else { return nil }
            let shown = TextLines(letters.substring(from: start))
            let lines = shown.line(at: own.location - start)..<shown.line(at: NSMaxRange(own) - 1 - start) + 1
            let quote = letters.substring(with: own)
            return NotePlace(start: lines.lowerBound, end: lines.upperBound, quote: quote, nth: count(quote, before: own.location, in: stretch(lines)))
        }
        if NSMaxRange(own) <= NSMaxRange(letters.paragraphRange(for: NSRange(location: own.location, length: 0))), let cell = place(ofCellAt: own.location) { return cell }
        let lines: Range<Int>
        if case .table = kind {
            guard let a = place(ofCellAt: own.location), let b = place(ofCellAt: NSMaxRange(own) - 1) else { return nil }
            lines = a.start..<b.end
        } else {
            let a = self.lines(at: own.location), b = self.lines(at: NSMaxRange(own) - 1)
            lines = min(a.lowerBound, b.lowerBound)..<max(a.upperBound, b.upperBound)
        }
        let quote = readable(own)
        return NotePlace(start: lines.lowerBound, end: lines.upperBound, quote: quote, nth: count(quote, before: own.location, in: stretch(lines)), heading: heading(above: lines.lowerBound))
    }

    /// A cell of a table whose rows are lines of the file.
    func place(ofCellAt offset: Int) -> NotePlace? {
        guard let cell = table(at: offset) else { return nil }
        let row = cell.startingRow, column = cell.startingColumn
        let top: Int, lines: Range<Int>
        switch kind {
        case .markdown:
            guard let block = block(at: offset), isTable(block) else { return nil }
            top = block.rendered.location
            let line = span(block).lowerBound + Self.line(ofRow: row)
            lines = line..<line + 1
        case .table(let separator):
            top = 0
            let rows = FileTypes.delimitedRows(page.source, separator: separator)
            guard row < rows.count else { return nil }
            lines = rows[row].line..<(row + 1 < rows.count ? rows[row + 1].line : text.count)
        default: return nil
        }
        // Every cell is a paragraph.
        var name = letters.paragraphRange(for: NSRange(location: top, length: 0))
        for _ in 0..<column { name = letters.paragraphRange(for: NSRange(location: NSMaxRange(name), length: 0)) }
        let own = letters.paragraphRange(for: NSRange(location: offset, length: 0))
        var first = own
        for _ in 0..<column { first = letters.paragraphRange(for: NSRange(location: first.location - 1, length: 0)) }
        return NotePlace(start: lines.lowerBound, end: lines.upperBound, quote: readable(own), cell: .init(column: column, name: readable(name), row: readable(first)))
    }

    /// A change; of one where something went the line it was before.
    func place(of change: LineChange) -> NotePlace {
        let lines = change.lines.lowerBound..<max(change.lines.upperBound, change.lines.lowerBound + 1)
        let quote = change.lines.isEmpty ? "" : (page.source as NSString).substring(with: text.characters(of: lines)).trimmingCharacters(in: .whitespacesAndNewlines)
        return NotePlace(start: lines.lowerBound, end: lines.upperBound, quote: Notes.lines(quote), heading: heading(above: lines.lowerBound))
    }

    /// What is selected in the source.
    static func place(of selection: NSRange, inSource source: String, _ outline: [OutlineItem]) -> NotePlace? {
        let quote = (source as NSString).substring(with: selection)
        guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let text = TextLines(source)
        let first = text.line(at: selection.location), last = text.line(at: NSMaxRange(selection) - 1)
        let before = (source as NSString).substring(with: NSRange(location: text.starts[first], length: selection.location - text.starts[first]))
        return NotePlace(start: first, end: last + 1, quote: Notes.lines(quote).trimmingCharacters(in: .whitespacesAndNewlines), nth: before.components(separatedBy: quote).count - 1,
                         heading: outline.last { $0.source <= selection.location }?.title ?? "")
    }

    // MARK: Words

    /// Without the marks in front of list items, pictures, and what only makes room.
    private func readable(_ range: NSRange) -> String {
        WordDiff.written(in: page.text, range).rangeView.map { letters.substring(with: NSRange($0)) }.joined()
            .replacingOccurrences(of: "[\u{FFFC}\u{200B}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^\\S\\n]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " ?\\n\\s*", with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Letters and digits, each with where it is: marks and spaces differ between page and file.
    private static func letters(of text: String, from start: Int = 0) -> (letters: [Unicode.Scalar], at: [Int]) {
        var found: (letters: [Unicode.Scalar], at: [Int]) = ([], [])
        var at = start
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil { found.letters.append(scalar); found.at.append(at) }
            at += UTF16.width(scalar)
        }
        return found
    }

    private func written(_ stretch: [NSRange]) -> (letters: [Unicode.Scalar], at: [Int]) {
        var found: (letters: [Unicode.Scalar], at: [Int]) = ([], [])
        for range in stretch.flatMap({ WordDiff.written(in: page.text, $0).rangeView.map { NSRange($0) } }) {
            let own = Self.letters(of: letters.substring(with: range), from: range.location)
            found.letters += own.letters
            found.at += own.at
        }
        return found
    }

    /// Where some words begin among others, one after another.
    private static func places(of wanted: [Unicode.Scalar], in all: [Unicode.Scalar]) -> [Int] {
        guard !wanted.isEmpty, wanted.count <= all.count else { return [] }
        return (0...all.count - wanted.count).filter { at in all[at] == wanted[0] && all[at..<at + wanted.count].elementsEqual(wanted) }
    }

    /// Which one of the same words in a stretch the one at `offset` is.
    private func count(_ quote: String, before offset: Int, in stretch: [NSRange]) -> Int {
        let all = written(stretch)
        return Self.places(of: Self.letters(of: quote).letters, in: all.letters).count { all.at[$0] < offset }
    }

    // MARK: From the file to the page

    /// What of the page shows some lines.
    func stretch(_ lines: Range<Int>) -> [NSRange] {
        if let start = lineByLine {
            let own = TextLines(letters.substring(from: start)).characters(of: lines)
            return own.length > 0 ? [NSRange(location: own.location + start, length: own.length)] : []
        }
        if case .table(let separator) = kind {
            let rows = FileTypes.delimitedRows(page.source, separator: separator)
            return self.rows(NSRange(location: 0, length: page.text.length)) { row in row < rows.count && lines.contains(rows[row].line) }
        }
        return page.blocks.flatMap { block -> [NSRange] in
            guard block.source.length > 0, case let span = span(block), span.overlaps(lines) else { return [] }
            if let (range, first) = code(block) {
                let own = TextLines(letters.substring(with: range)).characters(of: max(0, lines.lowerBound - first)..<max(0, lines.upperBound - first))
                return [own.length > 0 ? NSRange(location: range.location + own.location, length: own.length) : range]
            }
            if isTable(block) {
                let rows = rows(block.rendered) { lines.contains(span.lowerBound + Self.line(ofRow: $0)) }
                if !rows.isEmpty { return rows }
            }
            return [block.rendered]
        }
    }

    private func rows(_ range: NSRange, _ wanted: (Int) -> Bool) -> [NSRange] {
        PageChanges.cells(of: page.text, in: range).enumerated().filter { wanted($0.offset) }.flatMap(\.element)
    }

    /// The words of a remark in what shows its lines, or nil when they are not found there.
    func words(_ place: NotePlace, in stretch: [NSRange]) -> [NSRange]? {
        let all = written(stretch), wanted = Self.letters(of: place.quote).letters
        let places = Self.places(of: wanted, in: all.letters)
        guard let first = places.isEmpty ? nil : places[min(place.nth, places.count - 1)] else { return nil }
        let last = all.at[first + wanted.count - 1]
        let range = NSRange(location: all.at[first], length: last - all.at[first] + letters.rangeOfComposedCharacterSequence(at: last).length)
        // Not what stands between them, such as the marks in front of list items.
        return stretch.flatMap { own in WordDiff.written(in: page.text, NSIntersectionRange(own, range)).rangeView.map { NSRange($0) } }.filter { $0.length > 0 }
    }
}

/// The remarks on a reading page: words in yellow, a corner on cells of tables, and a number beside each. Worked out
/// away from the main thread.
struct PageNotes: Equatable {
    struct Pin: Equatable { let id: Int, range: NSRange }
    private(set) var words: [NSRange] = []
    private(set) var cells: [NSRange] = []
    private(set) var pins: [Pin] = []

    init() {}

    init(_ notes: [Note], _ places: [Int: FoundNote], on page: RenderedDocument, _ kind: DocumentKind) {
        guard let lines = PageLines(page, kind) else { return }
        for note in notes {
            guard let found = places[note.id], found.standing == .same || found.standing == .changed else { continue }
            let stretch = lines.stretch(found.start..<found.end)
            guard let first = stretch.first else { continue }
            if let cell = note.place.cell {
                if cell.column < stretch.count { cells.append(stretch[cell.column]) }
                pins.append(Pin(id: note.id, range: first))
                continue
            }
            let own = found.quoted ? lines.words(note.place, in: stretch) : nil
            words += own ?? []
            pins.append(Pin(id: note.id, range: own?.first ?? first))
        }
    }
}

/// The number of a remark beside its line. A click shows it in the column.
final class NotePin: NSButton {
    let id: Int
    var isCurrent = false { didSet { if isCurrent != oldValue { needsDisplay = true } } }
    var onShow: (() -> Void)?

    init(_ id: Int, label: String) {
        self.id = id
        super.init(frame: .zero)
        isBordered = false
        title = String(id)
        refusesFirstResponder = true
        setAccessibilityLabel(label)
        toolTip = label
        target = self
        action = #selector(show)
        let width = max(18, ceil(text.size().width) + 9)
        frame.size = NSSize(width: width, height: 18)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var text: NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: MDColors.hex(0x1F2328)])
    }
    @objc private func show() { onShow?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { show() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        MDColors.pin.setFill()
        shape.fill()
        if isCurrent { NSColor.controlAccentColor.setStroke(); shape.lineWidth = 2; shape.stroke() }
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

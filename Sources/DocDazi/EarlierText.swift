import AppKit

/// What stood somewhere before, shown on the reading page where it was: a line that says something was taken out, the
/// earlier text of a place that was opened, rows a table lost, what a cell said.
///
/// None of it is in the text of the page. The layout leaves room above a paragraph (`MDLayoutManager.rooms`) and a view
/// of its own goes there. So finding, copying, running, ticking tasks, printing and every offset work on the text as it
/// is, without knowing about this.
@MainActor
final class EarlierText {
    enum Place: Equatable {
        /// Above the paragraph that begins here; after the last one when that is the end of the page.
        case above(Int)
        /// Above a row of a table, given by its cells, across all of them.
        case row([NSRange])
        /// In a cell of a table that has so many columns.
        case cell(NSRange, columns: Int)
    }

    /// What it was opened with: `LineChange.old`'s first line.
    let key: Int
    /// The changes it is about.
    let places: [Int]
    let place: Place
    /// The line to open it with, where nothing of the page stands for the place itself.
    let title: String?
    let isOpen: Bool
    let label: String?
    /// Set in lines as the page around it, without a box.
    let isPlain: Bool
    /// The first character of what it stands above.
    var start: Int {
        switch place {
        case .above(let character): character
        case .cell(let cell, _): cell.location
        case .row(let cells): cells[0].location
        }
    }
    private let make: () -> NSAttributedString
    private(set) lazy var text = isOpen ? make() : NSAttributedString()

    private lazy var storage = NSTextStorage(attributedString: text)
    private lazy var layout: NSLayoutManager = {
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        return layout
    }()
    private let container: NSTextContainer = {
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        return container
    }()
    private var measured: (width: CGFloat, height: CGFloat)?
    var onToggle: () -> Void = {}
    private(set) lazy var view = EarlierView(self)

    init(key: Int, places: [Int], place: Place, title: String? = nil, isOpen: Bool, label: String? = nil, isPlain: Bool = false, text: @escaping () -> NSAttributedString) {
        self.key = key
        self.places = places
        self.place = place
        self.title = title
        self.isOpen = isOpen
        self.label = label
        self.isPlain = isPlain
        make = text
    }

    // MARK: Size

    static let titleHeight: CGFloat = 26
    private var inset: NSSize {
        switch place {
        case .cell: return NSSize(width: 0, height: 0)
        case .row: return NSSize(width: 0, height: 0)
        case .above: return isPlain ? NSSize(width: 0, height: 2) : NSSize(width: 12, height: 8)
        }
    }
    private var labelHeight: CGFloat { label == nil ? 0 : 17 }
    /// Below it, up to the text it stands above.
    var gap: CGFloat {
        switch place {
        case .above: return isPlain ? 0 : 8
        case .row: return 0
        case .cell: return 2
        }
    }
    /// The height of the title, which takes more lines where the column is narrow.
    private(set) lazy var boxTop: CGFloat = title == nil ? 0 : Self.titleHeight
    var titleText: NSAttributedString {
        NSAttributedString(string: title ?? "", attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.labelColor])
    }
    var titleIndent: CGFloat { if case .row = place { 8 } else { 0 } }
    private func titleHeight(_ width: CGFloat) -> CGFloat {
        let text = titleText
        func height(_ width: CGFloat) -> CGFloat { ceil(text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height) }
        return Self.titleHeight + height(max(40, width - titleIndent - LineButton.around)) - height(.greatestFiniteMagnitude)
    }

    /// How much room it takes in a column of this width.
    func height(_ column: CGFloat) -> CGFloat {
        if let measured, measured.width == column { return measured.height }
        var width = column
        if case .cell(_, let columns) = place { width = column / CGFloat(max(1, columns)) - 28 }
        if title != nil { boxTop = titleHeight(column) }
        var height = boxTop
        if isOpen {
            container.size.width = max(24, width - inset.width * 2)
            layout.ensureLayout(for: container)
            // Rows end with a line break; the empty line after it is not one of them.
            height += labelHeight + ceil(layout.usedRect(for: container).height - layout.extraLineFragmentRect.height) + inset.height * 2
        }
        height += gap
        measured = (column, height)
        return height
    }

    // MARK: Drawing

    /// Words the text now does not have.
    func strike(_ ranges: [NSRange]) {
        for range in ranges where NSMaxRange(range) <= storage.length { Self.strike(range, in: storage) }
        view.needsDisplay = true
    }

    static func strike(_ range: NSRange, in text: NSMutableAttributedString) {
        // Not the line breaks: their background would go on to the edge.
        text.mutableString.enumerateSubstrings(in: range, options: .byLines) { _, line, _, _ in
            text.addAttributes([.backgroundColor: MDColors.gone, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: line)
        }
    }

    fileprivate func draw(in bounds: NSRect) {
        guard isOpen else { return }
        let box = NSRect(x: 0, y: boxTop, width: bounds.width, height: bounds.height - boxTop - gap)
        if case .row = place { MDColors.paper.setFill(); box.fill() }
        if case .cell = place {} else {
            MDColors.goneSoft.setFill()
            NSBezierPath(roundedRect: box, xRadius: label == nil ? 0 : 8, yRadius: label == nil ? 0 : 8).fill()
        }
        var origin = NSPoint(x: inset.width, y: box.minY + inset.height)
        if let label {
            NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]).draw(at: origin)
            origin.y += labelHeight
        }
        let glyphs = layout.glyphRange(for: container)
        layout.drawBackground(forGlyphRange: glyphs, at: origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}

/// Draws an `EarlierText` over the room that was left for it.
final class EarlierView: NSView {
    private unowned let earlier: EarlierText
    private var button: NSButton?
    /// The change gone to last is this one.
    var isHere = false { didSet { if isHere != oldValue { needsDisplay = true } } }
    private var accent: NSColor { (superview as? MDTextView)?.mdLayoutManager?.accent ?? .controlAccentColor }

    fileprivate init(_ earlier: EarlierText) {
        self.earlier = earlier
        super.init(frame: .zero)
        // What is above and below it in the text keeps its place when its height is still to be corrected.
        clipsToBounds = true
        if let title = earlier.title {
            let button = LineButton(title: title, target: self, action: #selector(toggle))
            button.onFocus = { [weak self] has in (self?.superview as? MDTextView)?.back.reach(has ? self?.earlier : nil) }
            button.isBordered = false
            button.alignment = .left
            button.attributedTitle = earlier.titleText
            button.image = Self.triangle
            button.imagePosition = .imageLeading
            button.setAccessibilityLabel(title)
            addSubview(button)
            self.button = button
        }
        setAccessibilityElement(earlier.isOpen)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(earlier.label ?? earlier.title)
        if earlier.isOpen { setAccessibilityValue(earlier.text.string) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private static let triangle = NSImage(size: NSSize(width: 7, height: 8), flipped: false) { _ in
        let path = NSBezierPath()
        path.move(to: .zero)
        path.line(to: NSPoint(x: 6, y: 4))
        path.line(to: NSPoint(x: 0, y: 8))
        path.close()
        NSColor.systemRed.withAlphaComponent(0.85).setFill()
        path.fill()
        return true
    }

    /// The height it is given is the one the title was measured for.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard let button else { return }
        let indent = earlier.titleIndent
        button.frame = NSRect(x: indent, y: 2, width: min(bounds.width - indent, ceil(earlier.titleText.size().width) + LineButton.around), height: earlier.boxTop - 6)
    }

    @objc private func toggle() { earlier.onToggle() }

    override func draw(_ dirtyRect: NSRect) {
        if case .row = earlier.place {
            MDColors.paper.setFill()
            bounds.fill()
        }
        if isHere {
            accent.withAlphaComponent(0.08).setFill()
            bounds.fill()
        }
        earlier.draw(in: bounds)
        if case .row = earlier.place {
            NSColor.separatorColor.setFill()
            NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        }
    }

    // A click on it is not one on the text beneath.
    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
        if let button { addCursorRect(button.frame, cursor: .pointingHand) }
    }
}

final class LineButton: NSButton {
    /// Left and right of the words; on the left is the triangle.
    static let left: CGFloat = 15, around: CGFloat = 20
    var onFocus: (Bool) -> Void = { _ in }
    var words: NSRect { NSRect(x: Self.left, y: 2, width: bounds.width - Self.around, height: bounds.height - 2) }

    /// A button wraps its title by rules of its own; the room is measured for these lines.
    override func draw(_ dirtyRect: NSRect) {
        if let image { image.draw(in: NSRect(x: 3, y: 6, width: image.size.width, height: image.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        attributedTitle.draw(with: words, options: .usesLineFragmentOrigin)
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus(true) }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let left = super.resignFirstResponder()
        if left { onFocus(false) }
        return left
    }
}

extension MarkdownRenderer {
    /// Earlier lines as they read on a page, without boxes, links or anything else that leads somewhere. The characters
    /// are those the page would have, so that both can be compared word by word.
    func earlier(_ lines: ArraySlice<String>) -> NSAttributedString {
        let indent = lines.filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
        let page = render(lines.map { String($0.dropFirst(indent)) }.joined(separator: "\n"))
        let text = NSMutableAttributedString(attributedString: page.text)
        while text.length > 0, text.mutableString.character(at: text.length - 1) == 10 { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) }
        let all = NSRange(location: 0, length: text.length)
        for key in [NSAttributedString.Key.mdBlocks, .link, .toolTip, .mdTask] { text.removeAttribute(key, range: all) }
        text.enumerateAttribute(.foregroundColor, in: all) { value, range, _ in
            if value as? NSColor == .labelColor { text.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range) }
        }
        for heading in page.outline {
            let range = NSIntersectionRange(heading.range, all)
            text.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: .semibold), range: range)
        }
        // The room that boxes and headings have around them on the page.
        text.enumerateAttribute(.paragraphStyle, in: all) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.textBlocks.isEmpty else { return }
            let plain = style.mutableCopy() as! NSMutableParagraphStyle
            plain.paragraphSpacingBefore = 0
            plain.paragraphSpacing = min(plain.paragraphSpacing, size * 0.4)
            plain.tailIndent = 0
            if style.tabStops.isEmpty { plain.headIndent = 0; plain.firstLineHeadIndent = 0 }
            text.addAttribute(.paragraphStyle, value: plain, range: range)
        }
        return text
    }

    /// Rows a table lost.
    func earlier(rows: [[String]]) -> NSAttributedString {
        let table = NSTextTable()
        table.numberOfColumns = max(1, rows.map(\.count).max() ?? 1)
        table.collapsesBorders = true
        table.setValue(100, type: .percentageValueType, for: .width)
        let text = NSMutableAttributedString()
        for (index, row) in rows.enumerated() {
            for column in 0..<table.numberOfColumns {
                let block = NSTextTableBlock(table: table, startingRow: index, rowSpan: 1, startingColumn: column, columnSpan: 1)
                for edge in [NSRectEdge.minY, .maxY] { block.setWidth(size * 0.35, type: .absoluteValueType, for: .padding, edge: edge) }
                for edge in [NSRectEdge.minX, .maxX] { block.setWidth(size * 0.75, type: .absoluteValueType, for: .padding, edge: edge) }
                block.setWidth(1, type: .absoluteValueType, for: .border)
                block.setBorderColor(.separatorColor)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                text.append(NSAttributedString(string: (column < row.count ? row[column] : "") + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: size * 0.92), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue]))
            }
        }
        return text
    }
}

import AppKit

/// "Restore" beside a changed place of the reading page: beside the one the pointer or the keyboard is on, and the one gone
/// to last. Its room is right of the text, so it covers none of it.
@MainActor
final class BackButtons: NSResponder {
    private unowned let text: MDTextView
    private(set) var spots: [PageChanges.Spot] = []
    /// The place gone to last.
    private(set) var here: PageChanges.Spot?
    /// The button had the keyboard focus when its place went, or went off the screen: the next one, or when it is back, has it again.
    private var hadFocus = false
    /// Puts a place back as it was.
    var onBack: (PageChanges.Spot) -> Void = { _ in }
    /// The one under the pointer.
    private(set) var pointed: PageChanges.Spot? { didSet { if pointed != oldValue { update() } } }
    /// The one whose own line has the keyboard focus.
    private var reached: PageChanges.Spot? { didSet { if reached != oldValue { update() } } }
    private lazy var atHere = BackButton { [weak self] in self?.here.map { self?.onBack($0) } }
    private lazy var atPointer = BackButton { [weak self] in (self?.reached ?? self?.pointed).map { self?.onBack($0) } }
    private var area: NSTrackingArea?

    init(_ text: MDTextView) {
        self.text = text
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Places will be marked: their room is there from the first layout on, so the page is not laid out twice.
    var isExpected = false
    /// Right of the text, with the space around the button.
    var room: CGFloat { spots.isEmpty && !isExpected ? 0 : atHere.fittingSize.width + 20 }

    func name(_ title: String, _ label: String, _ tip: String) {
        for button in [atHere, atPointer] where button.label != title || button.toolTip != tip { button.name(title, label, tip) }
    }

    private func update() {
        text.updateInsets()
        if area == nil, !spots.isEmpty {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            text.addTrackingArea(area)
            self.area = area
        }
        place()
        text.needsDisplay = true
    }

    func show(_ spots: [PageChanges.Spot], here: PageChanges.Spot?) {
        guard spots != self.spots || here != self.here else { return }
        let isOther = spots != self.spots
        self.spots = spots
        self.here = here
        if here == nil { hadFocus = false }
        if isOther { pointed = nil; reached = nil }
        update()
    }

    // MARK: Where they are

    /// What of a place is on the screen or near it.
    private func area(of spot: PageChanges.Spot) -> NSRect? {
        if spot.range.length == 0 { return text.earlier.first { $0.title != nil && $0.start == spot.range.location && $0.places.contains(spot.place) && $0.view.superview === text }?.view.frame }
        let shown = NSIntersectionRange(spot.range, text.characters(in: text.visibleRect))
        guard shown.length > 0 else { return nil }
        let cells = text.rects(ofCellsIn: shown)
        return cells.dropFirst().reduce(cells.first ?? text.area(of: shown), NSUnionRect)
    }

    func place() {
        let beside = reached ?? pointed
        for (button, spot) in [(atHere, here), (atPointer, beside == here ? nil : beside)] {
            guard let spot, spots.contains(spot), let area = area(of: spot), let container = text.textContainer else {
                if let window = button.window, window.firstResponder === button {
                    hadFocus = button === atHere && here != nil
                    window.makeFirstResponder(text)
                }
                button.removeFromSuperview()
                continue
            }
            let size = button.fittingSize, top = text.visibleRect.minY + text.coveredTop + 4
            // Beside the first line; of one that began above the screen, at its top.
            let first = min(area.height, text.lineHeight)
            var y = max(area.minY + (first - size.height) / 2, top)
            if area.height > size.height { y = min(y, area.maxY - size.height) }
            var frame = NSRect(origin: NSPoint(x: text.textContainerOrigin.x + container.size.width - container.lineFragmentPadding + 12, y: y.rounded()), size: size)
            for pin in text.subviews where pin is NotePin && pin.frame.intersects(frame) { frame.origin.x = pin.frame.maxX + 4 }
            frame.origin.x = min(frame.origin.x, text.bounds.width - size.width - 4)
            if button.frame != frame { button.frame = frame }
            if button.superview !== text { text.addSubview(button) }
            if button === atHere, hadFocus {
                hadFocus = false
                if text.window?.firstResponder === text { text.window?.makeFirstResponder(button) }
            }
        }
    }

    // MARK: Pointer and keyboard

    /// The place at a point, which may be beside the text.
    func spot(at point: NSPoint) -> PageChanges.Spot? {
        guard !spots.isEmpty, let container = text.textContainer else { return nil }
        let left = text.textContainerOrigin.x + container.lineFragmentPadding, right = left + container.size.width - container.lineFragmentPadding * 2
        guard point.x > left - 18, point.x < right + 8 + room else { return nil }
        if let line = text.earlier.first(where: { $0.view.superview === text && $0.view.frame.minY <= point.y && point.y < $0.view.frame.maxY }) {
            return spot(of: line)
        }
        guard let index = text.characterIndex(near: NSPoint(x: min(max(point.x, left + 1), right - 1), y: point.y)) else { return nil }
        // Those before it begin before it; the last of them may reach here.
        var low = 0, high = spots.count
        while low < high { let middle = (low + high) / 2; if spots[middle].range.location <= index { low = middle + 1 } else { high = middle } }
        guard let found = spots[..<low].last(where: { $0.range.length > 0 }), covers(found.range, index), let area = area(of: found),
              area.minY - 3 <= point.y, point.y <= area.maxY + 3 else { return nil }
        // Several in one paragraph: the one gone to, or the first.
        return here?.range == found.range ? here : spots[..<low].first { $0.range == found.range }
    }

    /// Right of the last words of a line of code the character there is the line break, which is not marked.
    private func covers(_ range: NSRange, _ index: Int) -> Bool {
        NSLocationInRange(index, range) || (index == NSMaxRange(range) && (text.string as NSString).character(at: index) == 10)
    }

    private func spot(of line: EarlierText) -> PageChanges.Spot? {
        if let here, line.places.contains(here.place), here.change.rows.isEmpty, here.range.location == line.start { return here }
        let own = spots.filter { line.places.contains($0.place) }
        return own.first { $0.range.location == line.start } ?? own.first
    }

    /// The page moved under the pointer.
    func moved() {
        if pointed != nil, let window = text.window { pointed = spot(at: text.convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
        place()
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) { pointed = spot(at: text.convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { pointed = nil }

    /// The line that says something was taken out has the keyboard focus, or no longer.
    func reach(_ line: EarlierText?) { reached = line.flatMap(spot(of:)) }

    /// Tab, on the page: on to the button of the place gone to. False when there is none.
    func focus() -> Bool { atHere.superview != nil && text.window?.makeFirstResponder(atHere) == true }
}

/// Reached with Tab whatever the system's setting for that is: it is the way there without a mouse.
final class BackButton: NSButton {
    private let press: () -> Void
    private(set) var label = ""
    private var hovering = false { didSet { needsDisplay = true } }

    init(press: @escaping () -> Void) {
        self.press = press
        super.init(frame: .zero)
        isBordered = false
        focusRingType = .exterior
        target = self
        action = #selector(pressed)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func name(_ title: String, _ label: String, _ tip: String) {
        self.label = title
        self.title = title
        toolTip = tip
        setAccessibilityLabel(label)
        needsDisplay = true
    }

    @objc private func pressed() { press() }
    override func accessibilityPerformPress() -> Bool { press(); return true }

    private var accent: NSColor { (superview as? MDTextView)?.mdLayoutManager?.accent ?? .controlAccentColor }
    private var words: NSAttributedString {
        NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: accent])
    }
    override var fittingSize: NSSize { NSSize(width: ceil(words.size().width) + 18, height: 24) }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76: performClick(nil)
        // Back to the page: the button belongs to it.
        case 48, 53: window?.makeFirstResponder(superview)
        default: super.keyDown(with: event)
        }
    }

    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }
    override func draw(_ dirtyRect: NSRect) {
        MDColors.button.setFill()
        shape.fill()
        if hovering || isHighlighted { accent.withAlphaComponent(isHighlighted ? 0.2 : 0.1).setFill(); shape.fill() }
        NSColor.separatorColor.setStroke()
        shape.stroke()
        let size = words.size()
        words.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

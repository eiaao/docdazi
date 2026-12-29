import AppKit
import Markdown

/// How a page of a long document becomes the next one when one stretch of its text changed: only the blocks there are
/// rendered, and only they are laid out again.
struct PagePatch {
    /// What is replaced on the page, and what with.
    let range: NSRange
    let blocks: NSAttributedString
    /// How much further on in the source the rest is now.
    let shift: Int

    /// `text` is the page, or a copy of it.
    func apply(to text: NSMutableAttributedString) {
        text.beginEditing()
        if shift != 0 {
            let rest = NSRange(location: NSMaxRange(range), length: text.length - NSMaxRange(range))
            for key in [NSAttributedString.Key.mdTask, .mdSource] {
                text.enumerateAttribute(key, in: rest) { value, run, _ in
                    if let offset = value as? Int { text.addAttribute(key, value: offset + shift, range: run) }
                }
            }
        }
        text.replaceCharacters(in: range, with: blocks)
        text.endEditing()
    }
}

extension StringProtocol {
    /// The lines in which two texts differ: from the start of the first to the end of the last, in UTF-16.
    func stretch(differingFrom other: some StringProtocol) -> (own: NSRange, other: NSRange)? {
        var a = String(self), b = String(other)
        let bytes = a.withUTF8 { a in
            b.withUTF8 { b -> (start: Int, end: Int)? in
                let most = Swift.min(a.count, b.count)
                var start = 0, line = 0
                while start < most, a[start] == b[start] { start += 1; if a[start - 1] == 10 { line = start } }
                if start == a.count, start == b.count { return nil }
                var end = 0, tail = 0
                while end < most - line, a[a.count - 1 - end] == b[b.count - 1 - end] {
                    // What follows a line break is whole lines.
                    if a[a.count - 1 - end] == 10 { tail = end }
                    end += 1
                }
                if end == most - line, a.count == end + line || a[a.count - 1 - end] == 10, b.count == end + line || b[b.count - 1 - end] == 10 { tail = end }
                return (line, tail)
            }
        }
        guard let bytes else { return nil }
        func range(_ text: String) -> NSRange {
            let start = text.utf8.index(text.startIndex, offsetBy: bytes.start), end = text.utf8.index(text.endIndex, offsetBy: -bytes.end)
            return NSRange(start..<end, in: text)
        }
        return (range(a), range(b))
    }
}

extension MarkdownRenderer {
    /// The page of `text` from that of a text that differs in one stretch. Nil when only rendering all of it is sure to give the same.
    func render(_ text: String, from page: RenderedDocument) -> (page: RenderedDocument, patch: PagePatch)? {
        // Definitions of links, and pictures from the web, are about the whole document.
        guard page.remoteImages.isEmpty, !page.source.contains("]:"), !text.contains("]:"), !text.hasPrefix("---"), !page.source.hasPrefix("---"),
              let (old, now) = page.source.stretch(differingFrom: text) else { return nil }
        let before = page.source as NSString, after = text as NSString, tops = page.tops
        // The blocks that are touched: from one that has a blank line in front, which no change behind it reaches over ...
        guard var first = tops.lastIndex(where: { $0.source <= old.location }) else { return nil }
        func isAfterBlank(_ offset: Int) -> Bool {
            let line = before.lineRange(for: NSRange(location: offset - 1, length: 0))
            return before.substring(with: line).allSatisfy(\.isWhitespace)
        }
        while first > 0, !isAfterBlank(tops[first].source) { first -= 1 }
        // ... to one that comes after them.
        let next = tops.firstIndex { $0.source >= NSMaxRange(old) && $0.source > tops[first].source }
        // With a neighbour on either side, to see that both are still blocks of their own. The one in front shows something.
        let front = tops[..<first].lastIndex { $0.rendered < tops[first].rendered } ?? 0
        let start = first > 0 ? tops[front].source : 0
        let end = next.map { $0 + 1 < tops.count ? tops[$0 + 1].source : before.length } ?? before.length
        let shift = now.length - old.length
        let piece = part(after.substring(with: NSRange(location: start, length: end + shift - start)))
        let from = first > 0 ? piece.tops.first { $0.source + start >= tops[first].source }?.rendered ?? piece.text.length : 0
        // The one in front took nothing in.
        guard piece.remoteImages.isEmpty, first == 0 || from == tops[first].rendered - tops[front].rendered else { return nil }
        let to: Int
        if let next {
            guard let found = piece.tops.first(where: { $0.source + start == tops[next].source + shift }) else { return nil }
            to = found.rendered
        } else { to = piece.text.length }
        let own = NSRange(location: from, length: to - from)
        let range = NSRange(location: tops[first].rendered, length: (next.map { tops[$0].rendered } ?? page.text.length) - tops[first].rendered)
        let grown = own.length - range.length
        // A heading at the very top has no space above it.
        guard range.location > 0 || (own.length > 0) == (range.length > 0) else { return nil }

        // The pieces are put together: what is in front stays, what comes after moves.
        let blocks = NSMutableAttributedString(attributedString: piece.text.attributedSubstring(from: own))
        let whole = NSRange(location: 0, length: blocks.length)
        for key in [NSAttributedString.Key.mdTask, .mdSource] {
            blocks.enumerateAttribute(key, in: whole) { value, run, _ in if let offset = value as? Int { blocks.addAttribute(key, value: offset + start, range: run) } }
        }
        func move(_ text: NSAttributedString, _ range: NSRange, by distance: Int) {
            var seen = Set<ObjectIdentifier>()
            text.enumerateAttribute(.mdBlocks, in: range) { value, _, _ in
                for box in (value as? MDBlockStack)?.items ?? [] where seen.insert(ObjectIdentifier(box)).inserted { box.range.location += distance }
            }
        }
        move(blocks, whole, by: range.location - own.location)
        if grown != 0 { move(page.text, NSRange(location: NSMaxRange(range), length: page.text.length - NSMaxRange(range)), by: grown) }
        let patch = PagePatch(range: range, blocks: blocks, shift: shift)
        let joined = NSMutableAttributedString(attributedString: page.text)
        patch.apply(to: joined)

        func isIn(_ offset: Int, _ range: NSRange) -> Bool { offset >= range.location && offset < NSMaxRange(range) }
        func join<Item>(_ old: [Item], _ new: [Item], _ place: (Item) -> Int, _ range: NSRange, _ own: NSRange, _ moved: (Item, _ source: Int, _ rendered: Int) -> Item) -> [Item] {
            old.prefix { place($0) < range.location }
                + new.filter { isIn(place($0), own) }.map { moved($0, start, patch.range.location - from) }
                + old.drop { place($0) < NSMaxRange(range) }.map { moved($0, shift, grown) }
        }
        func along(_ range: NSRange, _ distance: Int) -> NSRange { NSRange(location: range.location + distance, length: range.length) }
        var result = RenderedDocument(text: joined, outline: page.outline, source: text, remoteImages: [])
        result.blocks = join(page.blocks, piece.blocks, { $0.rendered.location }, range, own) { RenderedBlock(source: along($0.source, $1), rendered: along($0.rendered, $2)) }
        // By the source: a comment takes no place on the page.
        let lines = NSRange(location: tops[first].source, length: (next.map { tops[$0].source } ?? before.length + 1) - tops[first].source)
        result.tops = join(page.tops, piece.tops, { $0.source }, lines, NSRange(location: lines.location - start, length: lines.length + shift)) { RenderedDocument.Top(source: $0.source + $1, rendered: $0.rendered + $2) }
        result.outline = join(page.outline, piece.outline, { $0.range.location }, range, own) {
            OutlineItem(id: $0.id, title: $0.title, level: $0.level, range: along($0.range, $2), source: $0.source + $1, anchor: $0.anchor)
        }
        // Headings of the same words are told apart by their number.
        let same = page.outline.filter { isIn($0.range.location, range) }.map(\.title) == piece.outline.filter { isIn($0.range.location, own) }.map(\.title)
        result.outline = same ? zip(result.outline, page.outline).map { OutlineItem(id: $1.id, title: $0.title, level: $0.level, range: $0.range, source: $0.source, anchor: $1.anchor) }
            : numbered(result.outline)
        return (result, patch)
    }

    /// The same for a file that is one table, one without colours that is shown line by line, or code that is too long for them.
    func render(file text: String, kind: DocumentKind, from page: RenderedDocument) -> (page: RenderedDocument, patch: PagePatch)? {
        var isCode = false
        switch kind {
        case .text, .log, .table: break
        case .code(let language) where language != "json" && !Self.isColored(page.source) && !Self.isColored(text): isCode = true
        default: return nil
        }
        let next = render(file: text, kind: kind)
        guard let (old, now) = page.text.string.stretch(differingFrom: next.text.string) else { return nil }
        let blocks = NSMutableAttributedString(attributedString: next.text.attributedSubstring(from: now))
        if case .table = kind {
            // Each cell is a paragraph, and stays a cell of the table that is there. Not when rows came or went.
            func styles(_ text: NSAttributedString, _ range: NSRange) -> [(range: NSRange, style: NSParagraphStyle?)] {
                var found: [(range: NSRange, style: NSParagraphStyle?)] = []
                text.enumerateAttribute(.paragraphStyle, in: range) { style, range, _ in found.append((range, style as? NSParagraphStyle)) }
                return found
            }
            let there = styles(page.text, old), come = styles(blocks, NSRange(location: 0, length: blocks.length))
            func place(_ style: NSParagraphStyle?) -> [Int]? { (style?.textBlocks.last as? NSTextTableBlock).map { [$0.startingRow, $0.startingColumn, $0.table.numberOfColumns, style!.alignment.rawValue] } }
            guard there.count == come.count, zip(there, come).allSatisfy({ place($0.style) != nil && place($0.style) == place($1.style) }) else { return nil }
            for (cell, (range, _)) in zip(there, come) { blocks.addAttribute(.paragraphStyle, value: cell.style!, range: range) }
        }
        if isCode {
            // The first and the last line have the room of the box around them. In front of the first is a line of its own.
            guard old.location > 2, NSMaxRange(old) < page.text.length, NSMaxRange(now) < next.text.length,
                  let stack = page.text.attribute(.mdBlocks, at: 2, effectiveRange: nil) as? MDBlockStack, let box = stack.items.last,
                  let code = (next.text.attribute(.mdBlocks, at: 2, effectiveRange: nil) as? MDBlockStack)?.items.last?.code,
                  let before = box.code, !Self.isColored(before), !Self.isColored(code) else { return nil }
            // The box stays, with what is in it now.
            box.code = code
            box.range.length += now.length - old.length
            blocks.addAttribute(.mdBlocks, value: stack, range: NSRange(location: 0, length: blocks.length))
        }
        let patch = PagePatch(range: old, blocks: blocks, shift: 0)
        let joined = NSMutableAttributedString(attributedString: page.text)
        patch.apply(to: joined)
        return (RenderedDocument(text: joined, outline: next.outline, source: text, blocks: next.blocks, tops: next.tops), patch)
    }
}

import AppKit

/// Two versions of a file in one page: the newer one as the app draws it, and in it what stood there before, struck
/// through. Made for looking at Git's history, where neither side need be the file on the disk.
struct ComparedPage {
    /// What a stretch of the page is, by the colour behind it.
    struct Band: Equatable {
        enum Kind: Equatable {
            case gone, new, changed
            var color: NSColor {
                switch self {
                case .gone: return MDColors.goneSoft
                case .new: return MDColors.newSoft
                case .changed: return MDColors.changedCell
                }
            }
        }
        let kind: Kind
        let range: NSRange
        /// In front of a line of a file that is shown line by line.
        var sign = ""
    }

    private(set) var text = NSMutableAttributedString()
    private(set) var bands: [Band] = []
    /// Where something changed, to go to one by one.
    private(set) var places: [NSRange] = []

    /// Whether a file has a page besides its lines.
    static func isLaidOut(_ kind: DocumentKind) -> Bool {
        switch kind {
        case .markdown, .text, .table: return true
        default: return false
        }
    }

    /// A side that is nil was not there. `changes` are those of the lines, and `nil` when nearly all of them are others.
    init(old: String?, new: String?, changes: [LineChange]?, kind: DocumentKind, bySource: Bool, renderer: MarkdownRenderer) {
        // Line breaks of either kind are drawn alike.
        let old = old?.replacingOccurrences(of: "\r\n", with: "\n"), new = new?.replacingOccurrences(of: "\r\n", with: "\n")
        if !bySource {
            switch kind {
            case .markdown:
                addBlocks(old.map(renderer.render), new.map(renderer.render))
                finish()
                return
            case .table where Self.fits(old, kind) && Self.fits(new, kind):
                addTable(old.map { renderer.render(file: $0, kind: kind) }, new.map { renderer.render(file: $0, kind: kind) })
                finish()
                return
            default: break
            }
        }
        addLines(old, new, changes, kind: kind, size: renderer.size, withWords: kind == .text && !bySource)
    }

    // MARK: Matching

    enum Step: Equatable { case same(Int, Int), changed(Int, Int), gone(Int), new(Int) }

    /// Which of the old is which of the new, in the order both have. `isLike` says what may be the same thing, changed.
    static func match(_ old: [String], _ new: [String], isLike: (Int, Int) -> Bool) -> [Step] {
        var steps: [Step] = []
        func pair(_ a: Range<Int>, _ b: Range<Int>) {
            var from = b.lowerBound
            for index in a {
                // Far apart they are hardly the same, and looking further takes long in a long file.
                guard let at = (from..<min(b.upperBound, from + 40)).first(where: { old[index] == new[$0] || isLike(index, $0) }) else { steps.append(.gone(index)); continue }
                steps += (from..<at).map(Step.new)
                steps.append(old[index] == new[at] ? .same(index, at) : .changed(index, at))
                from = at + 1
            }
            steps += (from..<b.upperBound).map(Step.new)
        }
        func compare(_ a: Range<Int>, _ b: Range<Int>) {
            var (a, b) = (a, b)
            while let i = a.first, let j = b.first, old[i] == new[j] {
                steps.append(.same(i, j))
                (a, b) = (i + 1..<a.upperBound, j + 1..<b.upperBound)
            }
            var end: [Step] = []
            while let i = a.last, let j = b.last, old[i] == new[j] {
                end.append(.same(i, j))
                (a, b) = (a.lowerBound..<i, b.lowerBound..<j)
            }
            // What is there once on each side stands for itself, as far as the order is kept.
            func once(_ list: [String], _ range: Range<Int>) -> [String: Int] { Dictionary(range.map { (list[$0], $0) }, uniquingKeysWith: { _, _ in -1 }).filter { $0.value >= 0 } }
            let before = once(old, a), after = once(new, b)
            let known = rising(before.compactMap { text, i in after[text].map { (i, $0) } }.sorted { $0.0 < $1.0 })
            if known.isEmpty { pair(a, b) } else {
                var (i, j) = (a.lowerBound, b.lowerBound)
                for (x, y) in known {
                    compare(i..<x, j..<y)
                    steps.append(.same(x, y))
                    (i, j) = (x + 1, y + 1)
                }
                compare(i..<a.upperBound, j..<b.upperBound)
            }
            steps += end.reversed()
        }
        compare(old.indices, new.indices)
        return steps
    }

    /// The longest run whose second numbers rise too.
    private static func rising(_ pairs: [(Int, Int)]) -> [(Int, Int)] {
        var ends: [Int] = [], before = Array(repeating: -1, count: pairs.count)
        for (index, pair) in pairs.enumerated() {
            var low = 0, high = ends.count
            while low < high {
                let middle = (low + high) / 2
                if pairs[ends[middle]].1 < pair.1 { low = middle + 1 } else { high = middle }
            }
            if low > 0 { before[index] = ends[low - 1] }
            if low == ends.count { ends.append(index) } else { ends[low] = index }
        }
        var run: [(Int, Int)] = [], at = ends.last ?? -1
        while at >= 0 {
            run.append(pairs[at])
            at = before[at]
        }
        return run.reversed()
    }

    /// How many words two texts share, of all they have.
    private static func likeness(_ a: [String: Int], _ b: [String: Int]) -> Double {
        let shared = a.reduce(0) { $0 + min($1.value, b[$1.key] ?? 0) }, sizes = [a, b].map { $0.values.reduce(0, +) }, all = sizes[0] + sizes[1] - shared
        // One that only grew, or lost a part, is the same however much that was.
        if shared >= 4, shared == sizes.min() { return 1 }
        return all == 0 ? 0 : Double(shared) / Double(all)
    }

    private static func counted(_ text: NSAttributedString) -> [String: Int] {
        WordDiff.words(in: text, NSRange(location: 0, length: text.length)).reduce(into: [:]) { if $1.text != " " { $0[$1.text, default: 0] += 1 } }
    }

    /// Less than this in common, and one stands below the other instead of the words being compared.
    private static let alike = 0.34

    // MARK: Putting the page together

    private mutating func add(_ piece: NSAttributedString) -> NSRange {
        let start = text.length
        text.append(piece)
        return NSRange(location: start, length: piece.length)
    }

    /// Without the line break at its end, whose line is the next one. One that ends a table cell stays: a cell without it
    /// has no place on the page.
    private func trimmed(_ range: NSRange) -> NSRange {
        func isCell(_ at: Int) -> Bool { (text.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.last is NSTextTableBlock }
        var range = range
        while range.length > 1, text.mutableString.character(at: NSMaxRange(range) - 1) == 10, !isCell(NSMaxRange(range) - 1) { range.length -= 1 }
        return range
    }

    private func isBlank(_ start: Int, _ end: Int) -> Bool {
        end <= start || text.mutableString.substring(with: NSRange(location: start, length: end - start)).allSatisfy(\.isWhitespace)
    }

    /// Whether all of the last place went or came.
    private var isLastWhole = false

    /// Blocks that went or came without anything between them are one place.
    private mutating func addPlace(_ range: NSRange, joins: Bool = false) {
        if joins, isLastWhole, let last = places.last, isBlank(NSMaxRange(last), range.location) { places[places.count - 1] = NSUnionRange(last, range) } else { places.append(range) }
        isLastWhole = joins
    }

    private mutating func addWhole(_ piece: NSAttributedString, _ kind: Band.Kind) {
        let piece = NSMutableAttributedString(attributedString: piece)
        if kind == .gone { Self.strike(piece) }
        let range = trimmed(add(piece))
        bands.append(Band(kind: kind, range: range))
        addPlace(range, joins: true)
    }

    /// Words that went. What marks a list item is not struck through.
    private static func strike(_ piece: NSMutableAttributedString) {
        let all = NSRange(location: 0, length: piece.length)
        for part in WordDiff.written(in: piece, all).rangeView {
            piece.mutableString.enumerateSubstrings(in: NSRange(part), options: .byLines) { _, line, _, _ in
                piece.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor], range: line)
            }
        }
    }

    /// The new text with the words that went in front of those that came. Nil when no word differs.
    private static func words(_ old: NSAttributedString, _ new: NSAttributedString) -> NSAttributedString? {
        let before = WordDiff.words(in: old, NSRange(location: 0, length: old.length)), now = WordDiff.words(in: new, NSRange(location: 0, length: new.length))
        guard let places = WordDiff.places(before, now), !places.isEmpty else { return nil }
        let text = NSMutableAttributedString(attributedString: new)
        for place in places.reversed() {
            for range in WordDiff.ranges([place.now], of: now) { text.addAttribute(.backgroundColor, value: MDColors.new, range: range) }
            guard !place.old.isEmpty else { continue }
            let at = now[place.now.lowerBound].range.location
            // Alone they keep the space that went with them.
            let own = place.now.isEmpty ? place.old : place.old.lowerBound..<(before[place.old].lastIndex { $0.text != " " }.map { $0 + 1 } ?? place.old.lowerBound)
            let went = NSMutableAttributedString()
            for word in before[own] { went.append(word.range.length > 0 && word.text != " " ? old.attributedSubstring(from: word.range) : NSAttributedString(string: " ", attributes: old.attributes(at: min(word.range.location, old.length - 1), effectiveRange: nil))) }
            guard went.length > 0 else { continue }
            let all = NSRange(location: 0, length: went.length), around = new.attributes(at: min(at, new.length - 1), effectiveRange: nil)
            went.addAttributes([.backgroundColor: MDColors.gone, .strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor], range: all)
            // It belongs to the paragraph it is put in.
            for key in [NSAttributedString.Key.paragraphStyle, .mdBlocks] {
                if let value = around[key] { went.addAttribute(key, value: value, range: all) } else { went.removeAttribute(key, range: all) }
            }
            text.insert(went, at: at)
        }
        return text
    }

    /// What draws boxes and bars knows its place in the page it was made for; here it is another.
    private mutating func finish() {
        let all = NSRange(location: 0, length: text.length)
        var copies: [ObjectIdentifier: MDBlockDecoration] = [:], runs: [(NSRange, MDBlockStack)] = []
        text.enumerateAttribute(.mdBlocks, in: all) { value, range, _ in
            guard let stack = value as? MDBlockStack else { return }
            runs.append((range, MDBlockStack(stack.items.map { item in
                let id = ObjectIdentifier(item)
                if let copy = copies[id] { copy.range = NSUnionRange(copy.range, range); return copy }
                let copy = MDBlockDecoration(item.kind)
                (copy.indent, copy.padTop, copy.padBottom, copy.color, copy.label, copy.range) = (item.indent, item.padTop, item.padBottom, item.color, item.label, range)
                copies[id] = copy
                return copy
            })))
        }
        for (range, stack) in runs { text.addAttribute(.mdBlocks, value: stack, range: range) }
        // Links would lead to the files as they are now.
        text.enumerateAttribute(.link, in: all) { value, range, _ in
            guard value != nil else { return }
            text.removeAttribute(.link, range: range)
            text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        }
        for key in [NSAttributedString.Key.mdTask, .toolTip] { text.removeAttribute(key, range: all) }
    }

    // MARK: Markdown

    /// A block of a page with what is drawn for it, and its lines in the file.
    private struct Piece {
        let text: NSAttributedString
        let source: String
        let isTable: Bool
        /// Shown line by line in a box: code, or what stands at the head of a file.
        let isCode: Bool
        /// What it says, whatever number a list gives it.
        let key: String
        let words: [String: Int]
        var isTask: Bool { source.range(of: #"^\s*(?:[-*+]|\d+[.)])\s+\[[ xX]\]\s"#, options: .regularExpression) != nil }
        var isDone: Bool { source.range(of: #"^\s*(?:[-*+]|\d+[.)])\s+\[[xX]\]\s"#, options: .regularExpression) != nil }
    }

    private static func pieces(_ page: RenderedDocument) -> [Piece] {
        let source = page.source as NSString, lines = TextLines(page.source)
        let blocks = page.blocks.filter { $0.rendered.length > 0 }.sorted { $0.rendered.location < $1.rendered.location }
        var pieces: [Piece] = [], from = 0
        for (index, block) in blocks.enumerated() {
            // What no block claims, such as the title of an alert, goes with the one after it.
            let end = index == blocks.count - 1 ? page.text.length : NSMaxRange(block.rendered)
            guard end > from else { continue }
            let text = page.text.attributedSubstring(from: NSRange(location: from, length: end - from))
            from = end
            let line = source.lineRange(for: NSRange(location: min(block.source.location, source.length), length: 0))
            let own = source.substring(with: NSUnionRange(line, block.source))
            let isTable = PageChanges.isTable(source, lines, at: lines.line(at: block.source.location))
            let boxes = (text.attribute(.mdBlocks, at: text.length - 1, effectiveRange: nil) as? MDBlockStack)?.items ?? []
            let key = own.replacingOccurrences(of: #"^[ \t>]*(?:[-*+]|\d+[.)])[ \t]+"#, with: "- ", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            pieces.append(Piece(text: text, source: own, isTable: isTable, isCode: boxes.last?.kind == .code, key: key, words: counted(text)))
        }
        return pieces
    }

    private mutating func addBlocks(_ old: RenderedDocument?, _ new: RenderedDocument?) {
        let before = old.map(Self.pieces) ?? [], now = new.map(Self.pieces) ?? []
        let steps = Self.match(before.map(\.key), now.map(\.key)) { a, b in
            let a = before[a], b = now[b]
            guard a.isTable == b.isTable, a.isCode == b.isCode, a.isTask == b.isTask, a.isDone == b.isDone else { return false }
            return Self.likeness(a.words, b.words) > Self.alike
        }
        for step in steps {
            switch step {
            case .same(_, let b): _ = add(now[b].text)
            case .gone(let a): addWhole(before[a].text, .gone)
            case .new(let b): addWhole(now[b].text, .new)
            case .changed(let a, let b):
                let (a, b) = (before[a], now[b])
                if a.isTable { addTable(a.text, b.text) }
                else if a.isCode { addCode(a.text, b.text) }
                else if let words = Self.words(a.text, b.text) { addPlace(trimmed(add(words))) }
                else if a.text.string.contains("\u{FFFC}") || b.text.string.contains("\u{FFFC}") || a.words != b.words {
                    // Another drawing, or too many words to be compared.
                    addWhole(a.text, .gone)
                    addWhole(b.text, .new)
                } else {
                    // Nothing of it is on the page, such as the address of a link.
                    let range = trimmed(add(b.text))
                    bands.append(Band(kind: .changed, range: range))
                    addPlace(range)
                }
            }
        }
    }

    /// Code in a box: its lines.
    private mutating func addCode(_ old: NSAttributedString, _ new: NSAttributedString) {
        func lines(_ text: NSAttributedString) -> [NSAttributedString] {
            var lines: [NSAttributedString] = []
            (text.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byLines, .substringNotRequired]) { _, _, line, _ in lines.append(text.attributedSubstring(from: line)) }
            return lines
        }
        let before = lines(old), now = lines(new)
        let steps = Self.match(before.map(\.string), now.map(\.string)) { _, _ in false }
        guard let first = new.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
              let last = new.attribute(.paragraphStyle, at: new.length - 1, effectiveRange: nil) as? NSParagraphStyle,
              let boxes = new.attribute(.mdBlocks, at: 0, effectiveRange: nil) else { addWhole(old, .gone); addWhole(new, .new); return }
        for (index, step) in steps.enumerated() {
            let line: NSAttributedString, kind: Band.Kind?
            switch step {
            case .same(_, let b), .changed(_, let b): (line, kind) = (now[b], nil)
            case .gone(let a): (line, kind) = (before[a], .gone)
            case .new(let b): (line, kind) = (now[b], .new)
            }
            // The box has its room above the first line and below the last.
            let style = first.mutableCopy() as! NSMutableParagraphStyle
            if index > 0 { style.paragraphSpacingBefore = 0 }
            style.paragraphSpacing = index == steps.count - 1 ? last.paragraphSpacing : 0
            let range = add(line)
            text.addAttributes([.paragraphStyle: style, .mdBlocks: boxes], range: range)
            guard let kind else { continue }
            let own = trimmed(range)
            bands.append(Band(kind: kind, range: own, sign: kind == .gone ? "−" : "+"))
            addPlace(own, joins: true)
        }
    }

    // MARK: Tables

    /// The page has the first rows of a long table only.
    private static func fits(_ text: String?, _ kind: DocumentKind) -> Bool {
        guard let text, case .table(let separator) = kind else { return true }
        // Counting line breaks is enough for nearly every file.
        return text.utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 } <= 1000 || FileTypes.delimitedRows(text, separator: separator).count <= 1001
    }

    private mutating func addTable(_ old: RenderedDocument?, _ new: RenderedDocument?) {
        switch (old?.text, new?.text) {
        case (let old?, let new?) where old.length > 0 && new.length > 0: addTable(old, new)
        case (let old, let new):
            if let old, old.length > 0 { addWhole(old, .gone) }
            if let new, new.length > 0 { addWhole(new, .new) }
        }
    }

    /// In the first rows of both, the two that have the most cells in common: mostly the names of the columns, whatever
    /// stands above them.
    private static func closestRows(_ old: [[String]], _ new: [[String]]) -> (old: Int, new: Int) {
        func kinds(_ rows: [[String]]) -> [Set<String>] { rows.prefix(30).map { Set($0.filter { !$0.isEmpty }) } }
        let others = kinds(new)
        var best = (old: 0, new: 0), most = 0
        for (i, cells) in kinds(old).enumerated() {
            for (j, other) in others.enumerated() {
                let score = cells.intersection(other).count
                if score > most || score > 0 && score == most && i + j < best.old + best.new { (best, most) = ((i, j), score) }
            }
        }
        return best
    }

    /// The columns of both tables in one order. One that both have is `changed`, whether it has the same name or not.
    private static func columns(_ old: [[String]], _ new: [[String]], _ closest: (old: Int, new: Int)) -> [Step] {
        /// Whether most of what stood in a column of the old table stands in one of the new.
        func holdsTheSame(_ a: Int, _ b: Int) -> Bool {
            let cells = old.map { $0[a] }.filter { !$0.isEmpty }
            var left = new.reduce(into: [String: Int]()) { $0[$1[b], default: 0] += 1 }
            let same = cells.filter { cell in
                guard let count = left[cell], count > 0 else { return false }
                left[cell] = count - 1
                return true
            }
            return same.count * 2 > cells.count
        }
        // A blank is like no other.
        func names(_ row: [String], _ side: String) -> [String] { row.enumerated().map { $1.isEmpty ? "\0\(side)\($0)" : $1 } }
        var steps: [Step] = [], went: [Int] = [], came: [Int] = []
        func settle() {
            // As many as before in the same place are those, with other names or cells. Else what they hold has to tell.
            var from = 0
            for a in went {
                guard let to = went.count == came.count ? from : came.indices.dropFirst(from).first(where: { holdsTheSame(a, came[$0]) }) else { steps.append(.gone(a)); continue }
                steps += came[from..<to].map(Step.new) + [.changed(a, came[to])]
                from = to + 1
            }
            steps += came.dropFirst(from).map(Step.new)
            (went, came) = ([], [])
        }
        for step in match(names(old[closest.old], "a"), names(new[closest.new], "b"), isLike: { _, _ in false }) {
            switch step {
            case .same(let a, let b), .changed(let a, let b): settle(); steps.append(.changed(a, b))
            case .gone(let a): went.append(a)
            case .new(let b): came.append(b)
            }
        }
        settle()
        return steps
    }

    /// Both in one table: rows and columns that went stay where they were, a cell that says something else has the old above the new.
    private mutating func addTable(_ old: NSAttributedString, _ new: NSAttributedString) {
        let before = PageChanges.cells(of: old, in: NSRange(location: 0, length: old.length)), now = PageChanges.cells(of: new, in: NSRange(location: 0, length: new.length))
        guard let oldHead = before.first, let newHead = now.first else { addWhole(old, .gone); addWhole(new, .new); return }
        func says(_ page: NSAttributedString, _ cell: NSRange) -> String { (page.string as NSString).substring(with: cell).trimmingCharacters(in: .whitespacesAndNewlines) }
        let was = before.map { $0.map { says(old, $0) } }, says = now.map { $0.map { says(new, $0) } }
        let closest = Self.closestRows(was, says), columns = Self.columns(was, says, closest)
        // Rows are the same or not by the columns both have.
        let both = columns.compactMap { step -> (Int, Int)? in if case .changed(let a, let b) = step { return (a, b) } else { return nil } }
        let left = was.map { row in both.map { row[$0.0] } }, right = says.map { row in both.map { row[$0.1] } }
        // With nothing put above or taken away there, the first row is the first row, whatever it says.
        let first = closest.old == closest.new ? 1 : 0
        let rows = (first == 1 ? [Step.changed(0, 0)] : []) + Self.match(left.dropFirst(first).map { $0.joined(separator: "\t") }, right.dropFirst(first).map { $0.joined(separator: "\t") }) { a, b in
            let a = left[a + first], b = right[b + first]
            if let name = a.first, !name.isEmpty, name == b.first { return true }
            // Another name for the same row.
            return a.count > 1 && zip(a, b).filter { $0 == $1 && !$0.isEmpty }.count * 2 >= a.count
        }.map { step in
            switch step {
            case .same(let a, let b), .changed(let a, let b): return .changed(a + first, b + first)
            case .gone(let a): return .gone(a + first)
            case .new(let b): return .new(b + first)
            }
        }
        // A column that went or came is gone to where it first says something.
        var seen: Set<Int> = []
        let grid = Grid(new, rows: now, columns: columns.count)
        for (row, step) in rows.enumerated() {
            var own: NSRange?
            for (column, side) in columns.enumerated() {
                let cell: NSMutableAttributedString, kind: Band.Kind?
                var isPlace = false
                func part(_ page: NSAttributedString, _ range: NSRange) -> NSMutableAttributedString { NSMutableAttributedString(attributedString: page.attributedSubstring(from: range)) }
                func empty() -> NSMutableAttributedString { NSMutableAttributedString(string: " \n", attributes: new.attributes(at: newHead[0].location, effectiveRange: nil)) }
                switch (step, side) {
                case (.gone(let a), .same(let c, _)), (.gone(let a), .changed(let c, _)), (.gone(let a), .gone(let c)):
                    (cell, kind) = (part(old, before[a][c]), .gone)
                    Self.strike(cell)
                case (.gone, .new): (cell, kind) = (empty(), .gone)
                case (.new(let b), .same(_, let c)), (.new(let b), .changed(_, let c)), (.new(let b), .new(let c)): (cell, kind) = (part(new, now[b][c]), .new)
                case (.new, .gone): (cell, kind) = (empty(), .new)
                case (.same(let a, _), .gone(let c)), (.changed(let a, _), .gone(let c)):
                    cell = part(old, before[a][c])
                    // A row that did not go so far, such as a title.
                    guard !was[a][c].isEmpty else { kind = nil; break }
                    kind = .gone
                    Self.strike(cell)
                    isPlace = seen.insert(column).inserted
                case (.same(_, let b), .new(let c)), (.changed(_, let b), .new(let c)):
                    cell = part(new, now[b][c])
                    guard !says[b][c].isEmpty else { kind = nil; break }
                    kind = .new
                    isPlace = seen.insert(column).inserted
                case (.same(let a, let b), .same(let c, let d)), (.same(let a, let b), .changed(let c, let d)), (.changed(let a, let b), .same(let c, let d)), (.changed(let a, let b), .changed(let c, let d)):
                    cell = part(new, now[b][d])
                    guard was[a][c] != says[b][d] else { kind = nil; break }
                    (kind, isPlace) = (.changed, true)
                    guard !was[a][c].isEmpty else { break }
                    let went = part(old, before[a][c])
                    went.deleteCharacters(in: NSRange(location: went.length - 1, length: 1))
                    Self.strike(went)
                    let all = NSRange(location: 0, length: went.length)
                    went.enumerateAttribute(.font, in: all) { font, range, _ in
                        if let font = font as? NSFont { went.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor, size: font.pointSize * 0.88) ?? font, range: range) }
                    }
                    went.append(NSAttributedString(string: "\u{2028}", attributes: went.attributes(at: 0, effectiveRange: nil).filter { $0.key != .strikethroughStyle }))
                    cell.insert(went, at: 0)
                }
                let range = add(cell)
                text.addAttribute(.paragraphStyle, value: grid.style(cell, row: row, column: column), range: range)
                if let kind { bands.append(Band(kind: kind, range: range)) }
                if isPlace { addPlace(range) }
                own = own.map { NSUnionRange($0, range) } ?? range
            }
            switch step {
            case .gone, .new: if let own { addPlace(own, joins: true) }
            default: break
            }
        }
        let end = now[now.count - 1].last.map(NSMaxRange) ?? new.length
        if end < new.length { _ = add(new.attributedSubstring(from: NSRange(location: end, length: new.length - end))) }
    }

    /// The looks of a table, for one with other rows and columns.
    private struct Grid {
        private let table = NSTextTable()
        private let colors: [NSColor?]

        init(_ page: NSAttributedString, rows: [[NSRange]], columns: Int) {
            func block(_ row: Int) -> NSTextTableBlock? {
                row < rows.count ? (page.attribute(.paragraphStyle, at: rows[row][0].location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock : nil
            }
            colors = (0..<3).map { block($0)?.backgroundColor }
            table.numberOfColumns = columns
            guard let known = block(0)?.table else { return }
            table.layoutAlgorithm = known.layoutAlgorithm
            table.collapsesBorders = known.collapsesBorders
            table.hidesEmptyCells = known.hidesEmptyCells
            table.setValue(known.contentWidth, type: known.contentWidthValueType, for: .width)
            table.setWidth(known.width(for: .margin, edge: .minX), type: known.widthValueType(for: .margin, edge: .minX), for: .margin, edge: .minX)
        }

        func style(_ cell: NSAttributedString, row: Int, column: Int) -> NSParagraphStyle {
            let style = (cell.attribute(.paragraphStyle, at: cell.length - 1, effectiveRange: nil) as! NSParagraphStyle).mutableCopy() as! NSMutableParagraphStyle
            let known = style.textBlocks.last as! NSTextTableBlock
            let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
            for layer in [NSTextBlock.Layer.padding, .border] {
                for edge in [NSRectEdge.minX, .minY, .maxX, .maxY] { block.setWidth(known.width(for: layer, edge: edge), type: known.widthValueType(for: layer, edge: edge), for: layer, edge: edge) }
            }
            block.setBorderColor(.separatorColor)
            block.backgroundColor = colors[row == 0 ? 0 : 2 - row % 2]
            block.verticalAlignment = known.verticalAlignment
            style.textBlocks = [block]
            return style
        }
    }

    // MARK: Lines

    /// The file as it is written: all lines of the new text, and between them those that went.
    private mutating func addLines(_ old: String?, _ new: String?, _ changes: [LineChange]?, kind: DocumentKind, size: CGFloat, withWords: Bool) {
        func side(_ whole: String?) -> [NSAttributedString] {
            guard var whole, !whole.isEmpty else { return [] }
            if whole.hasSuffix("\n") { whole.removeLast() }
            let style = NSMutableParagraphStyle()
            style.lineSpacing = size * (withWords ? 0.3 : 0.22)
            let font = withWords ? NSFont.systemFont(ofSize: size) : NSFont.monospacedSystemFont(ofSize: size * 0.8, weight: .regular)
            if !withWords {
                (style.headIndent, style.firstLineHeadIndent) = (14, 14)
                style.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width * 4
                style.tabStops = []
            }
            let text = NSMutableAttributedString(string: whole + "\n", attributes: [.font: font, .foregroundColor: withWords ? NSColor.labelColor : MDColors.codeText, .paragraphStyle: style])
            if let language = kind.language, text.length < 200_000 { SyntaxHighlighter.highlight(text, range: NSRange(location: 0, length: text.length - 1), language: language) }
            let lines = TextLines(text.string)
            return (0..<lines.count).map { line in
                let start = lines.starts[line], end = line + 1 < lines.starts.count ? lines.starts[line + 1] : lines.length
                return text.attributedSubstring(from: NSRange(location: start, length: end - start))
            }
        }
        let before = side(old), now = side(new)
        let changes = old == nil || new == nil ? [LineChange(lines: now.indices, old: before.indices)] : changes ?? [LineChange(lines: now.indices, old: before.indices)]
        var at = 0
        func isPart(_ lines: Range<Int>, of count: Int) -> Range<Int> { min(lines.lowerBound, count)..<min(lines.upperBound, count) }
        for change in changes {
            let went = isPart(change.old, of: before.count), came = isPart(change.lines, of: now.count)
            if at < came.lowerBound { for line in now[at..<came.lowerBound] { _ = add(line) } }
            at = max(at, came.upperBound)
            let start = text.length
            let steps = withWords ? Self.match(before[went].map(\.string), now[came].map(\.string)) { a, b in
                Self.likeness(Self.counted(before[went.lowerBound + a]), Self.counted(now[came.lowerBound + b])) > Self.alike
            } : went.indices.map { .gone($0 - went.lowerBound) } + came.indices.map { .new($0 - came.lowerBound) }
            for step in steps {
                switch step {
                case .same(_, let b): _ = add(now[came.lowerBound + b])
                case .changed(let a, let b): _ = add(Self.words(before[went.lowerBound + a], now[came.lowerBound + b]) ?? now[came.lowerBound + b])
                case .gone(let a):
                    let line = NSMutableAttributedString(attributedString: before[went.lowerBound + a])
                    if withWords { Self.strike(line) }
                    bands.append(Band(kind: .gone, range: add(line), sign: withWords ? "" : "−"))
                case .new(let b): bands.append(Band(kind: .new, range: add(now[came.lowerBound + b]), sign: withWords ? "" : "+"))
                }
            }
            if text.length > start { places.append(trimmed(NSRange(location: start, length: text.length - start))) }
        }
        if at < now.count { for line in now[at...] { _ = add(line) } }
    }
}

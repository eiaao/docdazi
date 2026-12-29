import AppKit
import Markdown

/// How a run of lines differs from what was seen last. `hidden`: it changed, but nothing of it is on the page,
/// such as the address of a link.
enum LineChangeKind: Equatable {
    case added, modified, deleted, hidden
}

/// A run of changed lines in the current text, and the lines that stood there. A deletion covers no lines; it sits
/// just before `lines.lowerBound`.
struct LineChange: Equatable {
    let kind: LineChangeKind
    let lines: Range<Int>
    let old: Range<Int>
    /// The rows of a table it is made of, when each can go back by itself.
    var rows: [LineChange] = []

    init(lines: Range<Int>, old: Range<Int>) {
        kind = lines.isEmpty ? .deleted : old.isEmpty ? .added : .modified
        self.lines = lines
        self.old = old
    }

    init(_ change: Compared.Change) {
        self.init(lines: change.start..<change.end, old: change.oldStart..<change.oldEnd)
        rows = change.rows?.map(LineChange.init) ?? []
    }
}

/// What the helper found about one version of a document's text.
struct LineResult: Equatable {
    /// The version of the text it is about, and how often that had been read from the disk.
    let textVersion: Int
    let reads: Int
    let state: SeenState
    var from: String?
    var why: Unshown?
    /// The text seen last, when it is kept.
    var old: String?
    var changes: [LineChange] = []
    var rewritten = false
}

extension LineResult {
    /// Nil when there is nothing to look at.
    init?(_ found: Compared, textVersion: Int, reads: Int) {
        guard found.state != .same, found.state != .unknown else { return nil }
        self.init(textVersion: textVersion, reads: reads, state: found.state, from: found.from, why: found.why, old: found.old,
                  changes: found.changes.map(LineChange.init), rewritten: found.rewritten)
    }
}

/// A change placed in a text view: the characters of its lines, or where a deletion was.
struct LineMark: Equatable {
    let kind: LineChangeKind
    let range: NSRange
}

/// Where each line of a text starts, in UTF-16 offsets (the unit of NSRange). Lines end at "\n";
/// a final newline ends the last line rather than starting an empty one.
struct TextLines {
    let starts: [Int]
    let length: Int
    let count: Int

    init(_ text: String) {
        let ns = text as NSString
        var starts = [0]
        var location = 0
        while true {
            let newline = ns.range(of: "\n", options: .literal, range: NSRange(location: location, length: ns.length - location))
            guard newline.location != NSNotFound else { break }
            location = newline.location + 1
            starts.append(location)
        }
        self.starts = starts
        length = ns.length
        count = starts.last == length ? starts.count - 1 : starts.count
    }

    /// The characters of the change's lines without their final newline; an empty line is its newline, so it can be drawn.
    /// A deletion is the empty range where its marker goes. Lines past the end are clamped to it.
    func characters(of lines: Range<Int>) -> NSRange {
        let first = min(lines.lowerBound, count), end = min(lines.upperBound, count)
        let start = first < starts.count ? starts[first] : length
        guard end > first else { return NSRange(location: start, length: 0) }
        var stop = end < starts.count ? starts[end] - 1 : length
        if stop == starts[end - 1], end < starts.count { stop += 1 }
        return NSRange(location: start, length: stop - start)
    }

    /// The line a character is on.
    func line(at offset: Int) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }
}

/// The changes on the reading page: which part of it each belongs to. Worked out away from the main thread.
struct PageChanges {
    /// What one bar goes beside: changes that touch the same block are together.
    struct Group {
        var kind: LineChangeKind
        /// Indexes into the changes.
        var places: [Int]
        /// What it covers on the page. For what was taken out, or is not on the page, the empty range where that was.
        var range: NSRange
        /// The earlier lines of all it covers.
        var old: Range<Int>
        /// The lines of the text it covers.
        var lines: Range<Int>
        /// Its words are compared; a table does that by cell.
        var hasWords: Bool
        /// The earlier text of a place is the same until the file is seen, so the line it was at names it.
        var key: Int
    }

    /// A table cell that says something else now.
    struct Cell: Equatable { let range: NSRange, was: String, now: String, place: Int, key: Int, columns: Int }
    /// Table rows that went, before what is at `location` now: the row with these cells, or what comes after the table.
    struct Cut: Equatable { let location: Int, cells: [NSRange], rows: [[String]], place: Int, key: Int }

    /// What goes back by itself: a place, or a row of a table.
    struct Spot: Equatable {
        /// What is pointed at. Empty where something was taken out: there the line that says so stands for it.
        let range: NSRange
        /// The change it is of, as an index.
        let place: Int
        /// The lines, and what stood there.
        let change: LineChange
    }

    private(set) var groups: [Group] = []
    /// In the order of the page.
    private(set) var spots: [Spot] = []
    private(set) var newRows: [NSRange] = []
    private(set) var cells: [Cell] = []
    private(set) var cuts: [Cut] = []
    /// The page shows the file line by line, so whole lines get a colour.
    private(set) var byLine = false
    /// The page has no lines of the file to mark: a drawing, a notebook, JSON laid out for reading.
    private(set) var offPage = false
    /// Where each place begins on the page.
    private(set) var targets: [Int: NSRange] = [:]

    static func isOffPage(_ kind: DocumentKind, _ text: String) -> Bool {
        switch kind {
        case .svg, .notebook, .viewer: return true
        case .code(language: "json"): return FileTypes.prettyJSON(text) != text
        default: return false
        }
    }

    init() {}

    init(_ result: LineResult, on page: RenderedDocument, kind: DocumentKind) {
        guard !result.changes.isEmpty else { return }
        guard !Self.isOffPage(kind, page.source) else { offPage = true; return }
        let old = (result.old ?? "").components(separatedBy: "\n")
        switch kind {
        case .markdown: drawBlocks(result.changes, page, old: old)
        case .table(let separator): offPage = !drawTable(result, page, separator: separator)
        default: drawLines(result.changes, page, kind: kind)
        }
        for group in groups { for place in group.places where targets[place] == nil { targets[place] = group.range } }
        // Several in one paragraph go back one after the other.
        let known = Set(spots.map(\.place))
        for group in groups { for place in group.places where !known.contains(place) { spots.append(Spot(range: group.range, place: place, change: result.changes[place])) } }
        spots.sort { ($0.range.location, $0.place) < ($1.range.location, $1.place) }
    }

    /// What goes back at a place that was gone to: of a table the row it was gone to by.
    func spot(of place: Int) -> Spot? {
        let own = spots.filter { $0.place == place }
        guard let target = targets[place] else { return own.first }
        return own.first { $0.range == target || NSIntersectionRange($0.range, target).length > 0 } ?? own.first
    }

    func group(of place: Int) -> Group? { groups.first { $0.places.contains(place) } }

    var marks: [LineMark] { groups.map { LineMark(kind: $0.kind, range: $0.range) } }

    // MARK: Markdown

    /// Changes in terms of blocks, given as their lines in order. Changes that touch the same block are one group, `added`
    /// only when all of its blocks are new. What was taken out between blocks sits before one, or after the last.
    static func groups(_ changes: [LineChange], blocks: [Range<Int>]) -> [(kind: LineChangeKind, blocks: Range<Int>, places: [Int])] {
        var groups: [(kind: LineChangeKind, blocks: Range<Int>, places: [Int])] = []
        var first = 0
        for (place, change) in changes.enumerated() {
            let start = change.lines.lowerBound, end = change.lines.upperBound
            // Blocks that end before this change cannot meet it or any later one.
            while first < blocks.count, blocks[first].upperBound <= start { first += 1 }
            var last = first
            if start == end { if first < blocks.count, blocks[first].lowerBound < start { last += 1 } }
            else { while last < blocks.count, blocks[last].lowerBound < end { last += 1 } }
            if last == first {
                groups.append((start == end ? .deleted : .hidden, first..<first, [place]))
            } else if let together = groups.last, together.blocks.upperBound > first, !together.blocks.isEmpty {
                groups[groups.count - 1] = (.modified, together.blocks.lowerBound..<max(last, together.blocks.upperBound), together.places + [place])
            } else {
                let added = change.kind == .added && blocks[first..<last].allSatisfy { start <= $0.lowerBound && $0.upperBound <= end }
                groups.append((added ? .added : .modified, first..<last, [place]))
            }
        }
        return groups
    }

    /// The lines the text now at `lines` had before; `places` are the changes that touch it.
    static func oldLines(_ changes: [LineChange], _ places: [Int], _ lines: Range<Int>) -> Range<Int> {
        let first = changes[places[0]], last = changes[places[places.count - 1]]
        let start = first.lines.lowerBound <= lines.lowerBound ? first.old.lowerBound : first.old.lowerBound - (first.lines.lowerBound - lines.lowerBound)
        let end = last.lines.upperBound >= lines.upperBound ? last.old.upperBound : last.old.upperBound + (lines.upperBound - last.lines.upperBound)
        return start..<max(start, end)
    }

    private mutating func drawBlocks(_ changes: [LineChange], _ page: RenderedDocument, old: [String]) {
        let text = TextLines(page.source)
        let blocks = page.blocks.filter { $0.source.length > 0 }.sorted { $0.source.location < $1.source.location }
        let spans = blocks.map { text.line(at: $0.source.location)..<text.line(at: NSMaxRange($0.source) - 1) + 1 }
        let pageLines = PageLines(page, .markdown)
        for group in Self.groups(changes, blocks: spans) {
            let key = changes[group.places[0]].old.lowerBound
            guard !group.blocks.isEmpty else {
                let next = group.blocks.lowerBound
                let place = next < blocks.count ? blocks[next].rendered.location : page.text.length
                let change = changes[group.places[0]]
                groups.append(Group(kind: group.kind, places: group.places, range: NSRange(location: place, length: 0), old: change.old,
                                    lines: change.lines, hasWords: false, key: key))
                continue
            }
            let covered = blocks[group.blocks].reduce(blocks[group.blocks.lowerBound].rendered) { NSUnionRange($0, $1.rendered) }
            let lines = spans[group.blocks.lowerBound].lowerBound..<spans[group.blocks.upperBound - 1].upperBound
            var drawn = Group(kind: group.kind, places: group.places, range: covered, old: 0..<0, lines: lines, hasWords: false, key: key)
            if group.kind != .added {
                drawn.old = Self.oldLines(changes, group.places, lines)
                drawn.hasWords = !(group.blocks.count == 1 && drawRows(changes, group.places, page, covered, text, from: lines.lowerBound, old: old, key: key))
                // In a box of code each stretch of lines.
                if group.blocks.count == 1, let box = pageLines?.code(blocks[group.blocks.lowerBound]) {
                    let shown = TextLines((page.text.string as NSString).substring(with: box.range))
                    for place in group.places {
                        let own = changes[place].lines
                        guard !own.isEmpty, own.lowerBound >= box.first, own.upperBound - box.first <= shown.count else { continue }
                        let range = shown.characters(of: own.lowerBound - box.first..<own.upperBound - box.first)
                        spots.append(Spot(range: NSRange(location: box.range.location + range.location, length: range.length), place: place, change: changes[place]))
                    }
                }
            }
            groups.append(drawn)
        }
    }

    // MARK: Tables

    /// The cells of a table on the page, by row.
    static func cells(of page: NSAttributedString, in range: NSRange) -> [[NSRange]] {
        var rows: [[NSRange]] = []
        page.enumerateAttribute(.paragraphStyle, in: range) { value, cell, _ in
            guard let block = (value as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock else { return }
            if block.startingRow == rows.count { rows.append([]) }
            rows[rows.count - 1].append(cell)
        }
        return rows
    }

    /// Rows by their first cell where that names them on both sides, in their order; otherwise one by one when as many came as went.
    static func pairRows(_ old: [[String]], _ now: [[String]]) -> [(old: Int, now: Int)] {
        func once(_ rows: [[String]]) -> [String: Int] {
            Dictionary(rows.enumerated().map { ($1.first ?? "", $0) }, uniquingKeysWith: { _, _ in -1 })
        }
        let before = once(old), after = once(now)
        var pairs: [(old: Int, now: Int)] = []
        var from = 0
        for (index, row) in now.enumerated() {
            let name = row.first ?? ""
            guard after[name] != -1, let at = before[name], at >= from else { continue }
            pairs.append((at, index))
            from = at + 1
        }
        if pairs.isEmpty, old.count == now.count { return now.indices.map { ($0, $0) } }
        return pairs
    }

    /// What is written in the cells of some lines of a table, as it reads on the page.
    private static func rows(_ lines: ArraySlice<String>, columns: Int) -> [[String]] {
        let head = "|" + String(repeating: " |", count: columns) + "\n|" + String(repeating: " --- |", count: columns) + "\n"
        guard let table = Document(parsing: head + lines.joined(separator: "\n"), options: [.disableSmartOpts]).child(at: 0) as? Table else { return [] }
        func read(_ node: Markup) -> String {
            switch node {
            case let text as Markdown.Text: return text.string
            case let code as InlineCode: return code.code
            case is SoftBreak, is LineBreak: return " "
            default: return node.children.map(read).joined()
            }
        }
        return table.body.children.map { row in row.children.map { read($0).trimmingCharacters(in: .whitespaces) } }
    }

    /// A table that begins at this line is written in Markdown, not in HTML.
    static func isTable(_ source: NSString, _ text: TextLines, at line: Int) -> Bool {
        let second = source.substring(with: text.characters(of: line + 1..<line + 2))
        return second.contains("-") && second.allSatisfy { "|:- \t\r>".contains($0) }
    }

    /// Rows of a table in Markdown. False when it is none, or its first two lines changed: then it is another table.
    private mutating func drawRows(_ changes: [LineChange], _ places: [Int], _ page: RenderedDocument, _ range: NSRange, _ text: TextLines,
                                   from start: Int, old: [String], key: Int) -> Bool {
        let source = page.source as NSString
        guard places.allSatisfy({ changes[$0].lines.lowerBound >= start + 2 }), Self.isTable(source, text, at: start) else { return false }
        let table = Self.cells(of: page.text, in: range)
        guard let columns = table.first?.count else { return false }
        for place in places {
            let change = changes[place]
            let rows = min(change.lines.lowerBound - start - 1, table.count)..<min(change.lines.upperBound - start - 1, table.count)
            let now = source.substring(with: text.characters(of: change.lines)).replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            compareRows(place, key, old: Self.rows(old[change.old], columns: columns), now: Self.rows(now[...], columns: columns), rows: rows, table)
            addRows(change, place, rows, table) { $0 - start - 1 }
        }
        return true
    }

    /// False when the columns are others: no row can be found again.
    private mutating func drawTable(_ result: LineResult, _ page: RenderedDocument, separator: Character) -> Bool {
        let table = Self.cells(of: page.text, in: NSRange(location: 0, length: page.text.length))
        // Of a long table only the beginning is on the page: no more than that is read, and of the old one as far as the changes there reach.
        let now = FileTypes.delimitedRows(page.source, separator: separator) { rows, _ in rows > table.count }
        let reach = now.count <= table.count ? .max : result.changes.last { $0.lines.lowerBound <= now[table.count].line }?.old.upperBound ?? 0
        let old = FileTypes.delimitedRows(result.old ?? "", separator: separator) { rows, line in rows > 0 && line > reach }
        guard !table.isEmpty, let before = old.first, before.cells.count == now.first?.cells.count else { return false }
        /// The rows a stretch of lines belongs to: one may take several.
        func within(_ list: [(line: Int, cells: [String])], _ lines: Range<Int>) -> Range<Int> {
            let last = list.firstIndex { $0.line >= lines.upperBound } ?? list.count
            guard !lines.isEmpty else { return last..<last }
            let first = list.lastIndex { $0.line <= lines.lowerBound } ?? 0
            return min(first, last)..<last
        }
        for (place, change) in result.changes.enumerated() {
            let rows = within(now, change.lines), earlier = within(old, change.old)
            guard rows.upperBound <= table.count else { continue }
            let key = change.old.lowerBound
            let known = cuts.count
            compareRows(place, key, old: old[earlier].map(\.cells), now: now[rows].map(\.cells), rows: rows, table)
            addRows(change, place, rows, table) { line in now.firstIndex { $0.line >= line } ?? now.count }
            let own = rows.compactMap { Self.span(of: table[$0]) }
            let range = own.dropFirst().reduce(own.first ?? NSRange(location: cuts.count > known ? cuts[known].location : 0, length: 0), NSUnionRange)
            groups.append(Group(kind: change.kind, places: [place], range: range, old: change.old, lines: change.lines, hasWords: false, key: key))
        }
        return true
    }

    private static func span(of row: [NSRange]) -> NSRange? { row.first.map { NSUnionRange($0, row[row.count - 1]) } }

    /// `rows` of the table on the page are `now`; `old` stood there before.
    private mutating func compareRows(_ place: Int, _ key: Int, old: [[String]], now: [[String]], rows: Range<Int>, _ table: [[NSRange]]) {
        let pairs = Self.pairRows(old, now)
        let known = Dictionary(uniqueKeysWithValues: pairs.map { ($0.now, $0.old) })
        func target(_ range: NSRange) { if targets[place] == nil { targets[place] = range } }
        for (index, row) in rows.enumerated() where index < now.count {
            guard let before = known[index] else {
                if let span = Self.span(of: table[row]) { newRows.append(span); target(span) }
                continue
            }
            for (column, cell) in table[row].enumerated() {
                let was = column < old[before].count ? old[before][column] : "", says = column < now[index].count ? now[index][column] : ""
                guard was != says else { continue }
                cells.append(Cell(range: cell, was: was, now: says, place: place, key: key, columns: table[row].count))
                target(cell)
            }
        }
        // Rows that went, by the row that stands where they were.
        let kept = Set(pairs.map(\.old))
        var gone: [Int: [[String]]] = [:]
        for index in old.indices where !kept.contains(index) {
            gone[pairs.first { $0.old > index }?.now ?? now.count, default: []].append(old[index])
        }
        for (at, lost) in gone.sorted(by: { $0.key < $1.key }) {
            // Rows above the first of the body are the head's.
            let row = max(1, rows.lowerBound + at)
            let location = row < table.count ? table[row][0].location : NSMaxRange(table[table.count - 1].last!)
            cuts.append(Cut(location: location, cells: row < table.count ? table[row] : [], rows: lost, place: place, key: key))
            target(NSRange(location: location, length: 0))
        }
    }

    /// What goes back by itself of a place in a table. `row`: the one that begins at a line, or after it.
    private mutating func addRows(_ change: LineChange, _ place: Int, _ rows: Range<Int>, _ table: [[NSRange]], row: (Int) -> Int) {
        func range(_ change: LineChange, _ first: Int, _ end: Int) -> NSRange {
            let own = table[min(first, table.count)..<min(max(first, end), table.count)].compactMap(Self.span)
            // Where rows went the line that says so stands above the next one, or after the last.
            return change.lines.isEmpty || own.isEmpty ? NSRange(location: max(1, first) < table.count ? table[max(1, first)][0].location : NSMaxRange(table[table.count - 1].last!), length: 0)
                : own.dropFirst().reduce(own[0], NSUnionRange)
        }
        guard !change.rows.isEmpty else { spots.append(Spot(range: range(change, rows.lowerBound, rows.upperBound), place: place, change: change)); return }
        for own in change.rows { spots.append(Spot(range: range(own, row(own.lines.lowerBound), row(own.lines.upperBound)), place: place, change: own)) }
    }

    // MARK: Plain text and code

    private mutating func drawLines(_ changes: [LineChange], _ page: RenderedDocument, kind: DocumentKind) {
        byLine = true
        // Code has a line in front that makes room for its header, and one line break at its end.
        let start = kind == .text ? 0 : 2
        let shown = start == 0 ? page.source : (page.text.string as NSString).substring(from: 2)
        let lines = TextLines(shown)
        for (place, change) in changes.enumerated() {
            var range = lines.characters(of: change.lines)
            range.location += start
            // Past the end of the page: blank lines at the end of code are left out there.
            guard change.lines.isEmpty || range.length > 0 else { continue }
            groups.append(Group(kind: change.kind, places: [place], range: range, old: change.old, lines: change.lines,
                                hasWords: change.kind == .modified && changes.count <= Self.mostPlaces, key: change.old.lowerBound))
        }
    }

    /// In a file shown line by line, words are compared up to this many places; lines always have their colour.
    private static let mostPlaces = 500
}

/// Which words of a text the other does not have.
enum WordDiff {
    struct Word: Equatable {
        let text: String
        let range: NSRange
        static func == (a: Word, b: Word) -> Bool { a.text == b.text }
    }

    /// Texts that differ in more words than this are not compared word by word.
    static let mostWords = 3_000

    private static let pattern = try! NSRegularExpression(pattern: #"[\p{Script=Latin}\p{M}\p{N}_]+(?:\.\p{N}+)*|\s+|."#, options: [.dotMatchesLineSeparators])

    /// The characters of a page without the marks in front of list items.
    static func written(in page: NSAttributedString, _ range: NSRange) -> IndexSet {
        let text = page.string as NSString
        var written = IndexSet(integersIn: range.location..<NSMaxRange(range))
        var line = range.location
        while line < NSMaxRange(range) {
            let paragraph = text.paragraphRange(for: NSRange(location: line, length: 0))
            if text.character(at: paragraph.location) == 9, (page.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle)?.tabStops.count == 2 {
                let end = text.range(of: "\t", range: NSRange(location: paragraph.location + 1, length: paragraph.length - 1))
                written.remove(integersIn: paragraph.location...end.location)
            }
            line = NSMaxRange(paragraph)
        }
        return written
    }

    /// The words of a page, spaces and Chinese characters one by one. A formula is one word; the marks in front of list
    /// items, and pictures, are none.
    static func words(in page: NSAttributedString, _ range: NSRange) -> [Word] {
        let text = page.string as NSString
        var words: [Word] = []
        let written = written(in: page, range)
        // Line breaks between blocks are written in one place and not in another.
        func add(_ word: String, _ range: NSRange) {
            if word != " " || words.last?.text != " " { words.append(Word(text: word, range: range)) }
        }
        for part in written.rangeView {
            pattern.enumerateMatches(in: page.string, range: NSRange(part)) { match, _, _ in
                guard let found = match?.range else { return }
                let word = text.substring(with: found)
                if word == "\u{FFFC}" {
                    if let formula = page.attribute(.mdFormula, at: found.location, effectiveRange: nil) as? String { add("$\(formula)$", found) }
                } else {
                    let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
                    add(trimmed.isEmpty || trimmed == "\u{200B}" ? " " : trimmed, found)
                }
            }
        }
        add(" ", NSRange(location: NSMaxRange(range), length: 0))
        return words
    }

    /// Stretches of words each side has alone; nil when that is too much to be worked out.
    static func compare(_ old: [Word], _ now: [Word]) -> (old: [Range<Int>], now: [Range<Int>])? {
        places(old, now).map { places in (places.map(\.old).filter { !$0.isEmpty }, places.map(\.now).filter { !$0.isEmpty }) }
    }

    /// Where words differ: those that stood there, and those that stand there now. One side may be empty.
    static func places(_ old: [Word], _ now: [Word]) -> [(old: Range<Int>, now: Range<Int>)]? {
        var start = 0, oldEnd = old.count, nowEnd = now.count
        while start < oldEnd, start < nowEnd, old[start] == now[start] { start += 1 }
        while oldEnd > start, nowEnd > start, old[oldEnd - 1] == now[nowEnd - 1] { oldEnd -= 1; nowEnd -= 1 }
        guard oldEnd - start + nowEnd - start <= mostWords * 2 else { return nil }
        var numbers: [String: Int] = [:]
        func numbered(_ words: ArraySlice<Word>) -> [Int] {
            words.map { word in numbers[word.text] ?? { numbers[word.text] = numbers.count; return numbers.count - 1 }() }
        }
        let difference = numbered(now[start..<nowEnd]).difference(from: numbered(old[start..<oldEnd]))
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(start + offset)
            case .insert(let offset, _, _): inserted.insert(start + offset)
            }
        }
        guard !difference.isEmpty else { return [] }
        var places: [(old: Range<Int>, now: Range<Int>)] = []
        func add(_ old: Range<Int>, _ now: Range<Int>) {
            guard !old.isEmpty || !now.isEmpty else { return }
            if let last = places.last, last.old.upperBound == old.lowerBound, last.now.upperBound == now.lowerBound {
                places[places.count - 1] = (last.old.lowerBound..<old.upperBound, last.now.lowerBound..<now.upperBound)
            } else { places.append((old, now)) }
        }
        var a = start, b = start, changed = false
        while a < oldEnd || b < nowEnd {
            var (nextA, nextB) = (a, b)
            while removed.contains(nextA) { nextA += 1 }
            while inserted.contains(nextB) { nextB += 1 }
            add(a..<nextA, b..<nextB)
            if nextA > a || nextB > b { changed = true }
            (a, b) = (nextA, nextB)
            var same = 0
            while a + same < oldEnd, b + same < nowEnd, !removed.contains(a + same), !inserted.contains(b + same) { same += 1 }
            // One or two words that stayed between two changes read better as part of them.
            if changed, same <= 2, a + same < oldEnd || b + same < nowEnd { add(a..<a + same, b..<b + same) }
            (a, b) = (a + same, b + same)
        }
        return places
    }

    /// The characters of stretches of words, without the spaces at their ends and what no word is about.
    static func ranges(_ stretches: [Range<Int>], of words: [Word]) -> [NSRange] {
        stretches.flatMap { stretch in
            let own = words[stretch].drop { $0.text == " " }
            guard let last = own.lastIndex(where: { $0.text != " " }) else { return [NSRange]() }
            return own[...last].reduce(into: []) { ranges, word in
                if let before = ranges.last, NSMaxRange(before) == word.range.location { ranges[ranges.count - 1].length += word.range.length } else { ranges.append(word.range) }
            }
        }
    }
}

import Foundation

/// Tells where a place in `before` is in `after`, in UTF-16: at the same words. The Windows app does the same (caret.js).
func follower(from before: String, to after: String) -> (Int) -> Int {
    let before = before as NSString, after = after as NSString
    let (from, same) = common(before, after)
    // The lines that are not the same, whole.
    let start = lineStart(before, from), end = lineEnd(before, before.length - same), grown = after.length - before.length
    return { place in
        if place < start { return place }
        if place > end { return place + grown }
        func lines(_ text: NSString, to end: Int) -> [NSString] {
            text.substring(with: NSRange(location: start, length: end - start)).components(separatedBy: "\n").map { $0 as NSString }
        }
        func top(of line: Int, in lines: [NSString]) -> Int { lines[..<line].reduce(0) { $0 + $1.length + 1 } }
        func once(_ lines: [NSString]) -> [NSString: Int] {
            Dictionary(lines.enumerated().map { ($1, $0) }, uniquingKeysWith: { _, _ in -1 }).filter { $0.value >= 0 }
        }
        let old = lines(before, to: end), now = lines(after, to: end + grown)
        let inOld = once(old), inNow = once(now)
        let line = before.substring(with: NSRange(location: start, length: place - start)).components(separatedBy: "\n").count - 1
        // Counted from the nearest line above, or itself, that is there once in both.
        var to = line
        for i in stride(from: line, through: 0, by: -1) where old[i].length > 0 && inOld[old[i]] != nil {
            guard let at = inNow[old[i]] else { continue }
            to = at + line - i
            break
        }
        to = min(to, now.count - 1)
        return start + top(of: to, in: now) + along(old[line], now[to], place - start - top(of: line, in: old))
    }
}

/// Within one line that is now another: what stands on either side stays there.
private func along(_ before: NSString, _ after: NSString, _ column: Int) -> Int {
    let (from, same) = common(before, after)
    if column <= from { return column }
    if column >= before.length - same { return column + after.length - before.length }
    let at = min(column, after.length - same)
    let isInCharacter = at > 0 && at < after.length && UTF16.isLeadSurrogate(after.character(at: at - 1)) && UTF16.isTrailSurrogate(after.character(at: at))
    return isInCharacter ? at - 1 : at
}

/// How much two texts have in common at the beginning, and at the end after that.
private func common(_ before: NSString, _ after: NSString) -> (from: Int, same: Int) {
    func units(_ text: NSString) -> [unichar] {
        [unichar](unsafeUninitializedCapacity: text.length) { buffer, count in
            if let into = buffer.baseAddress { text.getCharacters(into, range: NSRange(location: 0, length: text.length)) }
            count = text.length
        }
    }
    let a = units(before), b = units(after), most = min(a.count, b.count)
    var from = 0
    while from < most, a[from] == b[from] { from += 1 }
    var same = 0
    while same < most - from, a[a.count - 1 - same] == b[b.count - 1 - same] { same += 1 }
    return (from, same)
}

private func lineStart(_ text: NSString, _ place: Int) -> Int {
    let found = text.range(of: "\n", options: [.backwards, .literal], range: NSRange(location: 0, length: place))
    return found.location == NSNotFound ? 0 : found.location + 1
}

private func lineEnd(_ text: NSString, _ place: Int) -> Int {
    let found = text.range(of: "\n", options: .literal, range: NSRange(location: place, length: text.length - place))
    return found.location == NSNotFound ? text.length : found.location
}

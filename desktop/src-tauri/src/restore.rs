//! What a file holds after something in it went back to how it was seen last (seen/steps.rs writes it). Lines outside
//! of that stay byte for byte, with the endings they have; what comes back takes the endings of what it replaces.

use crate::compare::{self, Change};
use crate::encoding::{self, Encoding};
use std::collections::HashMap;

const MARK: char = '\u{feff}';

/// A text as it is on disk, cut in lines: each with its ending, the last one without. `text.split('\n')` of the
/// same text with `\n` only has as many.
struct Raw<'a> {
    mark: bool,
    lines: Vec<(&'a str, &'static str)>,
}

impl<'a> Raw<'a> {
    fn of(text: &'a str) -> Self {
        let body = text.strip_prefix(MARK).unwrap_or(text);
        // No line break follows the last one: a `\r` there is part of it.
        let (whole, last) = body.rfind('\n').map_or(("", body), |at| (&body[..=at], &body[at + 1..]));
        let mut lines: Vec<_> = whole.split_terminator('\n').map(|line| line.strip_suffix('\r').map_or((line, "\n"), |line| (line, "\r\n"))).collect();
        lines.push((last, ""));
        Raw { mark: body.len() < text.len(), lines }
    }

    fn text(mut self, ending: &'static str) -> String {
        // A line that came to stand before others ends as the one above it, or below.
        let last = self.lines.len() - 1;
        let mut known = self.lines.iter().map(|line| line.1).find(|end| !end.is_empty()).unwrap_or(ending);
        for line in &mut self.lines[..last] {
            if line.1.is_empty() { line.1 = known } else { known = line.1 }
        }
        self.lines[last].1 = "";
        self.lines.iter().fold(String::from(if self.mark { "\u{feff}" } else { "" }), |text, (line, end)| text + line + end)
    }
}

/// `now` with its lines `change.start..change.end` as they were in `old`, which has `\n` only and no mark.
/// `ending`: of a line where `now` has none to go by.
pub fn place_back(old: &str, now: &str, change: &Change, ending: &'static str) -> String {
    let mut raw = Raw::of(now);
    let old: Vec<&str> = old.split('\n').skip(change.old_start).take(change.old_end - change.old_start).collect();
    let ends: Vec<&'static str> = raw.lines[change.start..change.end].iter().map(|line| line.1).collect();
    raw.lines.splice(change.start..change.end, old.into_iter().enumerate().map(|(i, line)| (line, ends.get(i).copied().unwrap_or(""))));
    if raw.lines.is_empty() {
        raw.lines.push(("", ""));
    }
    raw.text(ending)
}

/// All of `old`, each line with the ending it has in `now`, as far as it is there.
pub fn all_back(old: &str, now: &str, ending: &'static str) -> String {
    let raw = Raw::of(now);
    let plain = plain(now);
    let mut lines: Vec<(&str, &'static str)> = Vec::new();
    let mut from = 0;
    let old: Vec<&str> = old.split('\n').collect();
    for change in compare::with_edges(&old.join("\n"), &plain).1.iter().chain([&Change { start: raw.lines.len(), end: raw.lines.len(), old_start: old.len(), old_end: old.len() }]) {
        let at = lines.len();
        lines.extend(old[at..change.old_start].iter().zip(&raw.lines[from..change.start]).map(|(line, now)| (*line, now.1)));
        lines.extend(old[change.old_start..change.old_end].iter().enumerate().map(|(i, line)| (*line, raw.lines[change.start..change.end].get(i).map_or("", |now| now.1))));
        from = change.end;
    }
    Raw { mark: raw.mark, lines }.text(ending)
}

/// As seen.rs keeps and compares it.
pub fn plain(text: &str) -> String {
    text.strip_prefix(MARK).unwrap_or(text).replace("\r\n", "\n")
}

/// How a text was stored: enough to have its bytes again.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Stored {
    pub encoding: Encoding,
    pub mark: bool,
    pub ending: &'static str,
}

impl Stored {
    pub fn bytes(&self, plain: &str) -> Option<Vec<u8>> {
        let text = if self.ending == "\n" { plain.to_string() } else { plain.replace('\n', self.ending) };
        self.encoding.encode(&if self.mark { format!("{MARK}{text}") } else { text })
    }

    /// Found again by the hash of the bytes. None when its line endings were not all the same.
    pub fn found(plain: &str, hash: &str) -> Option<Stored> {
        let kinds = [(Encoding::Utf8, false), (Encoding::Utf8, true), (Encoding::Gbk, false), (Encoding::Gb18030, false), (Encoding::Utf16Le, false), (Encoding::Utf16Be, false)];
        kinds.into_iter().flat_map(|(encoding, mark)| ["\n", "\r\n"].map(|ending| Stored { encoding, mark, ending })).find(|stored| stored.bytes(plain).is_some_and(|bytes| crate::disk::hash(&bytes) == hash))
    }
}

/// Which lines of a text with both kinds of line endings have which: how many with `\n`, then with `\r\n`, and so on.
pub fn runs(text: &str) -> Option<Vec<u32>> {
    let raw = Raw::of(text);
    let mut runs = vec![0u32];
    for (_, end) in &raw.lines[..raw.lines.len() - 1] {
        if (*end == "\r\n") != (runs.len() % 2 == 0) {
            runs.push(0);
        }
        *runs.last_mut().expect("one at least") += 1;
    }
    (runs.len() > 2 || (runs.len() == 2 && runs[0] > 0)).then_some(runs)
}

pub fn with_runs(plain: &str, mark: bool, runs: &[u32]) -> String {
    let mut ends = runs.iter().enumerate().flat_map(|(i, count)| std::iter::repeat_n(if i % 2 == 0 { "\n" } else { "\r\n" }, *count as usize));
    let lines = plain.split('\n').map(|line| (line, ends.next().unwrap_or(""))).collect();
    Raw { mark, lines }.text("\n")
}

/// The text of a file, the encoding to write it in, and the ending of a line where it has none itself. `known`: how
/// it was stored when it was seen last; that counts where the bytes themselves leave it open.
pub fn read(bytes: &[u8], wanted: Option<Encoding>, known: impl FnOnce() -> Option<Stored>) -> Option<(String, Encoding, &'static str)> {
    let of = |encoding: Encoding| encoding.decode(bytes).filter(|text| encoding.encode(text).as_deref() == Some(bytes)).map(|text| (text, encoding));
    let (text, encoding) = wanted.and_then(of).or_else(|| encoding::decode(bytes))?;
    let open = bytes.is_ascii();
    let stored = if open || !text.contains('\n') { known() } else { None };
    let ending = stored.map_or("\n", |stored| stored.ending);
    let encoding = stored.map(|stored| stored.encoding).filter(|other| bytes.is_empty() || open && other.encode(&text).as_deref() == Some(bytes)).unwrap_or(encoding);
    let text = if bytes.is_empty() && stored.is_some_and(|stored| stored.mark) { MARK.to_string() } else { text };
    Some((text, encoding, ending))
}

// ---------------------------------------------------------------- tables

struct Record {
    line: usize,
    first: String,
    blank: bool,
}

/// The records of a CSV and the line each begins at, as fileTypes.js cuts them. None when a quote is never closed: what
/// looks like one record is then the rest of the file.
fn records(text: &str, separator: char) -> Option<Vec<Record>> {
    if text.contains('\r') {
        return None;
    }
    let mut out = Vec::new();
    let mut record = Record { line: 0, first: String::new(), blank: true };
    let (mut line, mut empty, mut quoted, mut column) = (0, true, false, 0);
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        line += usize::from(c == '\n');
        if quoted && c == '"' && chars.peek() != Some(&'"') {
            quoted = false;
            continue;
        }
        if quoted && c == '"' {
            chars.next();
        } else if !quoted {
            if c == '"' && empty {
                quoted = true;
                continue;
            }
            if c == separator {
                (column, empty, record.blank) = (column + 1, true, false);
                continue;
            }
            if c == '\n' {
                out.push(std::mem::replace(&mut record, Record { line, first: String::new(), blank: true }));
                (column, empty) = (0, true);
                continue;
            }
        }
        (empty, record.blank) = (false, false);
        if column == 0 {
            record.first.push(c);
        }
    }
    out.push(record);
    (!quoted).then_some(out)
}

/// The rows of a Markdown table: one for each line.
fn lines_as_records(lines: &[&str], from: usize) -> Vec<Record> {
    lines
        .iter()
        .enumerate()
        .map(|(i, line)| {
            let line = line.trim();
            let cells = line.strip_prefix('|').unwrap_or(line);
            let end = cells.char_indices().scan(false, |escaped, (at, c)| {
                let here = (at, c, *escaped);
                *escaped = c == '\\' && !*escaped;
                Some(here)
            });
            let end = end.into_iter().find(|&(_, c, escaped)| c == '|' && !escaped).map_or(cells.len(), |(at, ..)| at);
            Record { line: from + i, first: cells[..end].trim().to_string(), blank: line.is_empty() }
        })
        .collect()
}

/// Rows by their first cell where that names them on both sides, in their order; otherwise one by one when as many
/// came as went. Rows that went between two that stayed are one.
fn pair(old: &[Record], old_end: usize, now: &[Record], now_end: usize, at: (usize, usize)) -> Vec<Change> {
    let ends = |records: &[Record], i: usize, end: usize| records.get(i + 1).map_or(end, |next| next.line);
    let (old_at, now_at): (Vec<usize>, Vec<usize>) = ((0..old.len()).filter(|&i| !old[i].blank).collect(), (0..now.len()).filter(|&i| !now[i].blank).collect());
    let mut named: HashMap<&str, (Vec<usize>, usize)> = HashMap::new();
    for (i, &at) in old_at.iter().enumerate() {
        named.entry(&old[at].first).or_default().0.push(i);
    }
    for &at in &now_at {
        named.entry(&now[at].first).or_default().1 += 1;
    }
    let mut pairs: Vec<(usize, usize)> = Vec::new();
    for (i, &at) in now_at.iter().enumerate() {
        if let (&[was], 1) = (&named[now[at].first.as_str()].0[..], named[now[at].first.as_str()].1) {
            if pairs.last().is_none_or(|last| last.0 < was) {
                pairs.push((was, i));
            }
        }
    }
    if pairs.is_empty() && old_at.len() == now_at.len() {
        pairs = (0..now_at.len()).map(|i| (i, i)).collect();
    }
    let was = |i: usize| (old[old_at[i]].line, ends(old, old_at[i], old_end));
    let is = |i: usize| (now[now_at[i]].line, ends(now, now_at[i], now_end));
    let mut rows = Vec::new();
    let (mut a, mut b) = (0, 0);
    for (x, y) in pairs.iter().copied().chain([(old_at.len(), now_at.len())]) {
        let before = if a > 0 { was(a - 1).1 } else if x > 0 { was(0).0 } else { at.0 };
        rows.extend((b..y).map(|i| Change { start: is(i).0, end: is(i).1, old_start: before, old_end: before }));
        if a < x {
            // Where the next one that stayed begins, or after the last.
            let start = if y < now_at.len() { is(y).0 } else if y > 0 { is(y - 1).1 } else { at.1 };
            rows.push(Change { start, end: start, old_start: was(a).0, old_end: was(x - 1).1 });
        }
        if x < old_at.len() && y < now_at.len() {
            rows.push(Change { start: is(y).0, end: is(y).1, old_start: was(x).0, old_end: was(x).1 });
        }
        (a, b) = (x + 1, y + 1);
    }
    rows
}

/// The rows of each place, when it is in a table and they are not simply the place itself: each can go back alone.
/// `edges` as `compare::with_edges` gives them, `separator` that of a CSV. In a Markdown file whether the lines are
/// those of a table is for the page to say; without a `|` they are not.
pub fn rows(old: &str, now: &str, changes: &[Change], edges: &[Change], separator: Option<char>) -> Vec<Vec<Change>> {
    let none = || vec![Vec::new(); changes.len()];
    let (old_lines, now_lines): (Vec<&str>, Vec<&str>) = (old.split('\n').collect(), now.split('\n').collect());
    let Some(separator) = separator else {
        let piped = |lines: &[&str]| lines.is_empty() || lines.iter().any(|line| line.contains('|'));
        return changes
            .iter()
            .map(|c| {
                let (was, is) = (&old_lines[c.old_start..c.old_end], &now_lines[c.start..c.end]);
                if c.start == c.end || was.len().max(is.len()) < 2 || !piped(was) || !piped(is) {
                    return Vec::new();
                }
                pair(&lines_as_records(was, c.old_start), c.old_end, &lines_as_records(is, c.start), c.end, (c.old_start, c.start))
            })
            .collect();
    };
    let (Some(old_records), Some(now_records)) = (records(old, separator), records(now, separator)) else { return none() };
    let begins = |records: &[Record], line: usize, count: usize| line == count || records.binary_search_by_key(&line, |r| r.line).is_ok();
    changes
        .iter()
        .map(|c| {
            let own = edges.iter().position(|e| e.start <= c.start && c.end <= e.end && e.old_start <= c.old_start && c.old_end <= e.old_end).expect("a place is in one");
            let (mut first, mut last) = (own, own);
            let mut wide = edges[own];
            // A change inside of a record takes all of it, on both sides.
            while !begins(&now_records, wide.start, now_lines.len()) || !begins(&old_records, wide.old_start, old_lines.len()) {
                if first > 0 && (edges[first - 1].end == wide.start || edges[first - 1].old_end == wide.old_start) {
                    first -= 1;
                    (wide.start, wide.old_start) = (edges[first].start, edges[first].old_start);
                } else {
                    (wide.start, wide.old_start) = (wide.start - 1, wide.old_start - 1);
                }
            }
            while !begins(&now_records, wide.end, now_lines.len()) || !begins(&old_records, wide.old_end, old_lines.len()) {
                if edges.get(last + 1).is_some_and(|next| next.start == wide.end || next.old_start == wide.old_end) {
                    last += 1;
                    (wide.end, wide.old_end) = (edges[last].end, edges[last].old_end);
                } else {
                    (wide.end, wide.old_end) = (wide.end + 1, wide.old_end + 1);
                }
            }
            let within = |records: &[Record], start: usize, end: usize| {
                let (from, to) = (records.partition_point(|r| r.line < start), records.partition_point(|r| r.line < end));
                from..to
            };
            let (was, is) = (within(&old_records, wide.old_start, wide.old_end), within(&now_records, wide.start, wide.end));
            let mut rows = pair(&old_records[was], wide.old_end, &now_records[is], wide.end, (wide.old_start, wide.start));
            rows.retain(|r| old_lines[r.old_start..r.old_end] != now_lines[r.start..r.end]);
            if rows.len() < 2 && wide == edges[own] { Vec::new() } else { rows }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::place::separator_of;

    #[test]
    fn whole_texts_and_their_line_endings() {
        assert_eq!(all_back("a\nb\nc\n", "a\r\nX\nc\r\n", "\n"), "a\r\nb\nc\r\n");
        // Nothing to go by: as it was.
        assert_eq!(all_back("a\nb\n", "x", "\r\n"), "a\r\nb\r\n");
        assert_eq!(all_back("", "\u{feff}x\r\n", "\n"), "\u{feff}");
        for text in ["a\r\nb\nc\r\n", "\na\r\n\r\nb", "a\nb\r\n", "\r\n\n"] {
            assert_eq!(with_runs(&plain(text), false, &runs(text).unwrap()), text);
        }
        for text in ["", "a", "a\r\nb\r\n", "a\nb"] {
            assert_eq!(runs(text), None);
        }
    }

    #[test]
    fn how_it_was_stored_is_found_by_its_hash() {
        for (encoding, mark, ending) in [(Encoding::Utf8, true, "\r\n"), (Encoding::Gbk, false, "\r\n"), (Encoding::Utf16Be, false, "\n")] {
            let stored = Stored { encoding, mark, ending };
            let hash = crate::disk::hash(&stored.bytes("第一行\n第二行\n").unwrap());
            assert_eq!(Stored::found("第一行\n第二行\n", &hash), Some(stored));
        }
        assert_eq!(Stored::found("a\nb\n", &crate::disk::hash(b"a\r\nb\nc")), None);
        // Letters only may be GBK as well: then it is what it was.
        let gbk = Stored { encoding: Encoding::Gbk, mark: false, ending: "\r\n" };
        assert_eq!(read(b"plain", None, || Some(gbk)), Some(("plain".into(), Encoding::Gbk, "\r\n")));
        assert_eq!(read("字\n".as_bytes(), None, || Some(gbk)).unwrap().1, Encoding::Utf8);
    }

    /// Texts with few different lines, so that much of it looks alike: rows cover their place, and whichever order they go
    /// back in, in the end nothing is left.
    #[test]
    fn places_and_rows_in_any_order_lead_back() {
        let mut seed = 11u32;
        let mut next = |n: usize| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 16) as usize % n
        };
        let kinds = ["a,1", "b,2", "b,3", "c,\"x\ny\"", "c,\"x\nz\nw\"", "", "d,4", "e,5", "a,6"];
        let mut most = 0;
        for round in 0..6000 {
            let mut text = |kinds: &[&str]| (0..next(8)).map(|_| kinds[next(kinds.len())]).collect::<Vec<_>>().join("\n");
            let old = text(&kinds);
            let mut now = text(&kinds).replace('\n', if round % 2 == 0 { "\n" } else { "\r\n" });
            let mut steps = 0;
            loop {
                let shown = plain(&now);
                let (found, edges) = compare::with_edges(&old, &shown);
                if found.rewritten {
                    now = all_back(&old, &now, "\n");
                }
                if found.changes.is_empty() {
                    break;
                }
                let rows = rows(&old, &shown, &found.changes, &edges, separator_of("a.csv"));
                let at = next(found.changes.len());
                let place = if rows[at].is_empty() { found.changes[at] } else { rows[at][next(rows[at].len())] };
                now = place_back(&old, &now, &place, "\n");
                steps += 1;
                assert!(steps < 60, "{old:?} {now:?}");
            }
            most = most.max(steps);
            let filled = |text: &str| text.split('\n').filter(|line| !line.is_empty()).map(str::to_string).collect::<Vec<_>>();
            assert_eq!(filled(&plain(&now)), filled(&old));
            assert_eq!(plain(&all_back(&old, &now, "\n")), old);
        }
        assert!(most > 3);
    }
}

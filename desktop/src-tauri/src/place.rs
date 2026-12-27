//! Where a remark belongs after the text it is about went on: by comparing line by line, or by finding
//! the very same lines again when they are there once. Never at a place that is only likely.

use crate::compare;
use serde::{Deserialize, Serialize};

/// Longer passages are cut where they are shown or handed on; the place itself is not.
pub const EXCERPT: usize = 500;

/// What a remark is about, as it was when `base` (Note) was the text.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Place {
    /// Lines from 0, `end` not included.
    pub start: usize,
    pub end: usize,
    /// The words that were selected, as they read on the page.
    pub quote: String,
    /// Which one of the same words in those lines, from 0.
    pub nth: usize,
    pub heading: String,
    pub cell: Option<Cell>,
    /// The lines themselves, and up to two with something in them on each side. Empty for files with keys.
    pub lines: Vec<String>,
    pub before: Vec<String>,
    pub after: Vec<String>,
    /// The words are not in those lines any more; the lines are what stood in their place then.
    pub stale: bool,
    /// When it was handed on nobody could tell where it is.
    pub lost: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Cell {
    /// From 0.
    pub column: usize,
    /// The heading of the column, and the first cell of the row.
    pub name: String,
    pub row: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Standing {
    /// The lines are as they were, wherever they are now.
    Same,
    /// Other lines stand where they were.
    Changed,
    /// Nothing stands there any more.
    Gone,
    /// It cannot be told where they went.
    Lost,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Found {
    pub standing: Standing,
    pub start: usize,
    pub end: usize,
    /// The words that were selected are still in those lines.
    pub quoted: bool,
    /// What stood there, and what does now. Of a cell only the cell.
    pub was: String,
    pub now: String,
}

fn blank(line: &str) -> bool {
    line.trim().is_empty()
}

fn split(text: &str) -> Vec<&str> {
    text.split('\n').collect()
}

/// Letters and digits only: what the page shows and what the file has differ by marks and spaces.
fn letters(text: &str) -> String {
    text.chars().filter(|c| c.is_alphanumeric()).collect()
}

fn contains(lines: &str, quote: &str) -> bool {
    let wanted = letters(quote);
    if wanted.is_empty() { lines.contains(quote.trim()) } else { letters(lines).contains(&wanted) }
}

/// The cells of the row in some lines: of a table in Markdown, or of a CSV or TSV file.
fn cells(lines: &[&str], separator: Option<char>) -> Vec<String> {
    let Some(separator) = separator else {
        let line = lines.first().map_or("", |line| line.trim());
        let line = line.strip_prefix('|').unwrap_or(line);
        let line = if line.ends_with('|') && !line.ends_with(r"\|") { &line[..line.len() - 1] } else { line };
        let (mut out, mut cell, mut escaped) = (Vec::new(), String::new(), false);
        for c in line.chars() {
            match c {
                '|' if !escaped => out.push(std::mem::take(&mut cell).trim().to_string()),
                _ => cell.push(c),
            }
            escaped = c == '\\' && !escaped;
        }
        out.push(cell.trim().to_string());
        return out;
    };
    let text = lines.join("\n");
    let (mut out, mut cell, mut quoted) = (Vec::new(), String::new(), false);
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '"' if quoted && chars.peek() == Some(&'"') => {
                chars.next();
                cell.push('"');
            }
            '"' if quoted => quoted = false,
            '"' if cell.is_empty() => quoted = true,
            _ if c == separator && !quoted => out.push(std::mem::take(&mut cell)),
            '\n' if !quoted => break,
            _ => cell.push(c),
        }
    }
    out.push(cell);
    out
}

pub fn separator_of(file: &str) -> Option<char> {
    let name = file.to_lowercase();
    if name.ends_with(".csv") { Some(',') } else if name.ends_with(".tsv") { Some('\t') } else { None }
}

impl Place {
    /// Fills in what is kept of the text around. `file` tells how cells are written.
    pub fn of(mut self, text: &str) -> Place {
        let all = split(text);
        self.end = self.end.clamp(1, all.len());
        self.start = self.start.min(self.end - 1);
        let some = |lines: &mut dyn Iterator<Item = &&str>| lines.filter(|line| !blank(line)).take(2).map(|line| line.to_string()).collect::<Vec<_>>();
        self.lines = all[self.start..self.end].iter().map(|line| line.to_string()).collect();
        self.before = some(&mut all[..self.start].iter().rev());
        self.after = some(&mut all[self.end..].iter());
        self
    }

    /// Of a file with keys only the lines are known.
    pub fn without_text(self) -> Place {
        Place { quote: String::new(), nth: 0, heading: String::new(), cell: None, lines: Vec::new(), before: Vec::new(), after: Vec::new(), stale: false, lost: false, ..self }
    }

    fn own<'a>(&'a self) -> Vec<&'a str> {
        self.lines.iter().map(String::as_str).filter(|line| !blank(line)).collect()
    }

    /// The very same lines, when they are there once; or once with the same neighbours.
    fn again(&self, now: &[&str]) -> Option<(usize, usize)> {
        let own = self.own();
        if own.is_empty() {
            return None;
        }
        let written: Vec<(usize, &str)> = now.iter().enumerate().filter(|(_, line)| !blank(line)).map(|(at, line)| (at, line.trim_end())).collect();
        let places: Vec<usize> = (0..(written.len() + 1).saturating_sub(own.len())).filter(|&i| own.iter().zip(&written[i..]).all(|(a, (_, b))| a.trim_end() == *b)).collect();
        let near = |i: usize| {
            let before = self.before.iter().enumerate().all(|(n, line)| i > n && written[i - 1 - n].1 == line.trim_end());
            let after = self.after.iter().enumerate().all(|(n, line)| written.get(i + own.len() + n).is_some_and(|(_, other)| *other == line.trim_end()));
            before && after
        };
        let at = match places[..] {
            [one] => one,
            _ => {
                let mut close = places.into_iter().filter(|&i| near(i));
                let one = close.next()?;
                if close.next().is_some() {
                    return None;
                }
                one
            }
        };
        Some((written[at].0, written[at + own.len() - 1].0 + 1))
    }

    /// `base` is the text the place was taken from, when that was kept.
    pub fn locate(&self, base: Option<&str>, now: &str, separator: Option<char>) -> Found {
        let lines = split(now);
        let (standing, start, end) = self.lines_in(base, now, &lines);
        let there = &lines[start.min(lines.len())..end.min(lines.len())];
        if let Some(cell) = &self.cell {
            return self.cell_in(cell, standing, (start, end), &lines, separator);
        }
        let now = there.join("\n");
        Found { standing, start, end, quoted: standing == Standing::Same || contains(&now, &self.quote), was: self.lines.join("\n"), now }
    }

    fn lines_in(&self, base: Option<&str>, now: &str, lines: &[&str]) -> (Standing, usize, usize) {
        if base == Some(now) {
            return (Standing::Same, self.start, self.end);
        }
        let anew = |otherwise| self.again(lines).map_or(otherwise, |(start, end)| (Standing::Same, start, end));
        let Some(base) = base else { return anew((Standing::Lost, 0, 0)) };
        let found = compare::compare(base, now);
        if found.rewritten {
            return anew((Standing::Lost, 0, 0));
        }
        let old = split(base);
        // Lines outside the changes stand for each other one by one; blank ones may have come or gone.
        let mut to: Vec<Option<usize>> = vec![None; old.len()];
        let (mut a, mut c) = (0, 0);
        let ends = compare::Change { start: lines.len(), end: lines.len(), old_start: old.len(), old_end: old.len() };
        for change in found.changes.iter().chain([&ends]) {
            let theirs = (c..change.start).filter(|&i| !blank(lines[i]));
            for (i, j) in (a..change.old_start).filter(|&i| !blank(old[i])).zip(theirs) {
                to[i] = Some(j);
            }
            (a, c) = (change.old_end, change.end);
        }
        let own: Vec<usize> = (self.start..self.end.min(old.len())).filter(|&i| !blank(old[i])).collect();
        let (Some(&first), Some(&last)) = (own.first(), own.last()) else { return anew((Standing::Lost, 0, 0)) };
        if let Some(there) = own.iter().map(|&i| to[i]).collect::<Option<Vec<_>>>() {
            let (start, end) = (there[0], there[there.len() - 1] + 1);
            let grown = lines[start..end].iter().filter(|line| !blank(line)).count() > there.len();
            return (if grown { Standing::Changed } else { Standing::Same }, start, end);
        }
        let hunk = |i: usize| found.changes.iter().find(|change| change.old_start <= i && i < change.old_end);
        let start = to[first].or_else(|| hunk(first).map(|change| change.start));
        let end = to[last].map(|at| at + 1).or_else(|| hunk(last).map(|change| change.end));
        let (Some(start), Some(end)) = (start, end) else { return anew((Standing::Lost, 0, 0)) };
        anew((if start < end { Standing::Changed } else { Standing::Gone }, start, end.max(start)))
    }

    fn cell_in(&self, cell: &Cell, standing: Standing, (start, end): (usize, usize), lines: &[&str], separator: Option<char>) -> Found {
        let own: Vec<&str> = self.lines.iter().map(String::as_str).collect();
        let before = cells(&own, separator);
        let was = before.get(cell.column).cloned().unwrap_or_default();
        let found = |standing, start, end, now: String| Found { standing, start, end, quoted: standing == Standing::Same, was: was.clone(), now };
        let value = |at: usize, end: usize| {
            let row = cells(&lines[at..end], separator);
            (row.len() == before.len()).then(|| row[cell.column.min(row.len() - 1)].clone())
        };
        if standing == Standing::Same {
            return found(standing, start, end, was.clone());
        }
        // The row by its first cell: among the lines that stand there now, or in all of the file, when it is there once.
        let named = |from: usize, to: usize| {
            let mut rows = (from..to.min(lines.len())).filter(|&at| cells(&lines[at..], separator).first() == before.first());
            rows.next().filter(|_| rows.next().is_none())
        };
        let row = if before.first().is_none_or(|name| name.is_empty()) { None } else { named(start, end).or_else(|| named(0, lines.len())) };
        // The first cell itself changed: still the same row when it is the only one there.
        let row = row.or_else(|| (standing == Standing::Changed && end == start + 1 && self.lines.len() == 1).then_some(start));
        match row.and_then(|at| Some((at, value(at, if separator.is_some() { lines.len() } else { at + 1 })?))) {
            Some((at, now)) => found(if now == was { Standing::Same } else { Standing::Changed }, at, at + 1, now),
            None => found(if standing == Standing::Gone { standing } else { Standing::Lost }, start, start, String::new()),
        }
    }
}

/// The beginning of a long text.
pub fn excerpt(text: &str, most: usize) -> String {
    match text.char_indices().nth(most) {
        Some((at, _)) => format!("{}…", &text[..at]),
        None => text.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn place(text: &str, start: usize, end: usize, quote: &str) -> Place {
        Place { start, end, quote: quote.into(), ..Place::default() }.of(text)
    }

    fn at(found: &Found) -> (Standing, usize, usize) {
        (found.standing, found.start, found.end)
    }

    const TEXT: &str = "# T\n\nfirst\n\nsecond **bold** one\n\nthird\n";

    #[test]
    fn moves_along_with_what_comes_in_above() {
        let second = place(TEXT, 4, 5, "bold one");
        let now = "# T\n\nnew\n\n\nnew too\n\nfirst\n\nsecond **bold** one\n\nthird\n";
        assert_eq!(at(&second.locate(Some(TEXT), now, None)), (Standing::Same, 9, 10));
        // Only blank lines came.
        assert_eq!(at(&second.locate(Some(TEXT), "# T\n\n\n\nfirst\nsecond **bold** one\n\nthird\n", None)), (Standing::Same, 5, 6));
    }

    #[test]
    fn says_what_became_of_the_lines() {
        let second = place(TEXT, 4, 5, "bold one");
        let changed = second.locate(Some(TEXT), "# T\n\nfirst\n\nsecond **bold** one, longer\n\nthird\n", None);
        assert_eq!((at(&changed), changed.quoted, changed.now.as_str()), ((Standing::Changed, 4, 5), true, "second **bold** one, longer"));
        let other = second.locate(Some(TEXT), "# T\n\nfirst\n\nsomething else\n\nthird\n", None);
        assert_eq!((at(&other), other.quoted), ((Standing::Changed, 4, 5), false));
        assert_eq!(at(&second.locate(Some(TEXT), "# T\n\nfirst\n\nthird\n", None)), (Standing::Gone, 4, 4));
    }

    #[test]
    fn finds_lines_that_went_elsewhere_only_when_there_is_one_such_place() {
        let second = place(TEXT, 4, 5, "bold");
        assert_eq!(at(&second.locate(Some(TEXT), "# T\n\nfirst\n\nthird\n\nsecond **bold** one\n", None)), (Standing::Same, 6, 7));
        // Without the text it was taken from.
        assert_eq!(at(&second.locate(None, "x\nsecond **bold** one\ny\n", None)), (Standing::Same, 1, 2));
        let twice = "second **bold** one\n\nx\n\nsecond **bold** one\n";
        assert_eq!(second.locate(None, twice, None).standing, Standing::Lost);
        assert_eq!(at(&second.locate(None, &format!("second **bold** one\n\n{TEXT}"), None)), (Standing::Same, 6, 7));
        // Twice between the same neighbours.
        let again = "first\n\nsecond **bold** one\n\nthird\n";
        assert_eq!(place(again, 2, 3, "bold").locate(None, &format!("{again}\n{again}"), None).standing, Standing::Lost);
        assert_eq!(second.locate(None, "nothing of it\n", None).standing, Standing::Lost);
    }

    #[test]
    fn a_text_written_anew_is_not_guessed_at() {
        let old = (0..20).map(|i| format!("alpha{i} beta{i}")).collect::<Vec<_>>().join("\n");
        let new = (0..20).map(|i| format!("gamma{i} delta{i}")).collect::<Vec<_>>().join("\n");
        assert_eq!(place(&old, 3, 4, "alpha3").locate(Some(&old), &new, None).standing, Standing::Lost);
    }

    #[test]
    fn a_cell_is_found_by_its_row() {
        let old = "| Item | Cost |\n|---|---|\n| Tea | 331 |\n| Ice | 7 |\n";
        let mut tea = place(old, 2, 3, "331");
        tea.cell = Some(Cell { column: 1, name: "Cost".into(), row: "Tea".into() });
        let found = tea.locate(Some(old), "| Item | Cost |\n|---|---|\n| Rum | 1 |\n| Tea | 313 |\n| Ice | 7 |\n", None);
        assert_eq!((at(&found), found.was.as_str(), found.now.as_str()), ((Standing::Changed, 3, 4), "331", "313"));
        // Another cell of the row changed, and the table was sorted.
        let found = tea.locate(Some(old), "| Item | Cost |\n|---|---|\n| Ice | 7 |\n| Tea | 331 |\n", None);
        assert_eq!(at(&found), (Standing::Same, 3, 4));
        assert_eq!(tea.locate(Some(old), "| Item | Cost |\n|---|---|\n| Ice | 7 |\n", None).standing, Standing::Gone);
        // With another column nothing is certain.
        assert_eq!(tea.locate(Some(old), "| Item | Kind | Cost |\n|---|---|---|\n| Tea | x | 313 |\n| Ice | x | 7 |\n", None).standing, Standing::Lost);
        let csv = "id,v\n\"a\nb\",1\nc,2\n";
        let mut one = place(csv, 1, 3, "1");
        one.cell = Some(Cell { column: 1, name: "v".into(), row: "a\nb".into() });
        assert_eq!(one.locate(Some(csv), "id,v\nz,0\n\"a\nb\",1\nc,2\n", Some(',')).standing, Standing::Same);
        assert_eq!(one.locate(Some(csv), "id,v\nz,0\n\"a\nb\",5\nc,2\n", Some(',')).now, "5");
    }

    #[test]
    fn cells_with_marks_in_them() {
        assert_eq!(cells(&[r"| a \| b | c |"], None), [r"a \| b", "c"]);
        assert_eq!(cells(&["\"x, \"\"y\"\"\",2"], Some(',')), ["x, \"y\"", "2"]);
    }
}

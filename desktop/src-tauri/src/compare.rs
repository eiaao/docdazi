//! How a text differs from the one that was seen last (seen.rs), line by line and without Git.
//! What is only white space at the end of a line, or a blank line, does not count as a place.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// Lines `start..end` of the text now stand where `old_start..old_end` were, all from 0. One side may be empty.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Change {
    pub start: usize,
    pub end: usize,
    pub old_start: usize,
    pub old_end: usize,
}

#[derive(Debug, Default, PartialEq, Serialize)]
pub struct Difference {
    /// In order. Empty when only blank space differs, or nearly everything does.
    pub changes: Vec<Change>,
    pub rewritten: bool,
}

/// Lines that stand for themselves on both sides are found first; between them this many steps are
/// tried before a stretch counts as replaced.
const STEPS: usize = 400;
/// Shorter texts are never called rewritten: their few places can be looked at one by one.
const FEW_LINES: usize = 10;

/// Each different line gets a number; blank ones share one.
fn numbered<'a>(text: &'a str, known: &mut HashMap<&'a str, u32>) -> Vec<u32> {
    text.split('\n')
        .map(|line| {
            let next = known.len() as u32;
            *known.entry(line.trim_end()).or_insert(next)
        })
        .collect()
}

struct Lines<'a> {
    old: &'a [u32],
    new: &'a [u32],
    out: Vec<Change>,
}

impl Lines<'_> {
    /// Compares `old[a..b]` with `new[c..d]`.
    fn compare(&mut self, (mut a, mut b): (usize, usize), (mut c, mut d): (usize, usize)) {
        while a < b && c < d && self.old[a] == self.new[c] {
            (a, c) = (a + 1, c + 1);
        }
        while a < b && c < d && self.old[b - 1] == self.new[d - 1] {
            (b, d) = (b - 1, d - 1);
        }
        if a == b || c == d {
            if a < b || c < d {
                self.push(a, b, c, d);
            }
            return;
        }
        let anchors = self.anchors(a, b, c, d);
        if anchors.is_empty() {
            self.search(a, b, c, d);
            return;
        }
        for (x, y) in anchors.into_iter().chain([(b, d)]) {
            self.compare((a, x), (c, y));
            // The anchor itself is found equal by the next stretch.
            (a, c) = (x, y);
        }
        self.compare((a, b), (c, d));
    }

    fn push(&mut self, old_start: usize, old_end: usize, start: usize, end: usize) {
        match self.out.last_mut() {
            Some(last) if last.old_end == old_start && last.end == start => (last.old_end, last.end) = (old_end, end),
            _ => self.out.push(Change { start, end, old_start, old_end }),
        }
    }

    /// Lines that are there once on each side, as many as keep their order.
    fn anchors(&self, a: usize, b: usize, c: usize, d: usize) -> Vec<(usize, usize)> {
        let mut seen: HashMap<u32, (u32, usize, u32, usize)> = HashMap::new();
        for i in a..b {
            let entry = seen.entry(self.old[i]).or_default();
            (entry.0, entry.1) = (entry.0 + 1, i);
        }
        for i in c..d {
            if let Some(entry) = seen.get_mut(&self.new[i]) {
                (entry.2, entry.3) = (entry.2 + 1, i);
            }
        }
        let mut pairs: Vec<(usize, usize)> = seen.into_values().filter(|e| e.0 == 1 && e.2 == 1).map(|e| (e.1, e.3)).collect();
        pairs.sort_unstable();
        // The longest run that rises on the other side too.
        let mut tails: Vec<usize> = Vec::new();
        let mut before = vec![usize::MAX; pairs.len()];
        for i in 0..pairs.len() {
            let at = tails.partition_point(|&t| pairs[t].1 < pairs[i].1);
            if at > 0 {
                before[i] = tails[at - 1];
            }
            if at == tails.len() {
                tails.push(i);
            } else {
                tails[at] = i;
            }
        }
        let mut run = Vec::with_capacity(tails.len());
        let mut at = tails.last().copied().unwrap_or(usize::MAX);
        while at != usize::MAX {
            run.push(pairs[at]);
            at = before[at];
        }
        run.reverse();
        run
    }

    /// The shortest way from one side to the other (Myers).
    fn search(&mut self, a: usize, b: usize, c: usize, d: usize) {
        let (n, m) = ((b - a) as isize, (d - c) as isize);
        let most = STEPS.min((n + m) as usize) as isize;
        let width = (2 * most + 3) as usize;
        let mut far = vec![0isize; width];
        let mut trace: Vec<Vec<isize>> = Vec::new();
        let at = |k: isize| (k + most + 1) as usize;
        let mut found = None;
        'steps: for step in 0..=most {
            trace.push(far.clone());
            for k in (-step..=step).step_by(2) {
                let down = k == -step || (k != step && far[at(k - 1)] < far[at(k + 1)]);
                let mut x = if down { far[at(k + 1)] } else { far[at(k - 1)] + 1 };
                while x < n && x - k < m && x - k >= 0 && self.old[a + x as usize] == self.new[c + (x - k) as usize] {
                    x += 1;
                }
                far[at(k)] = x;
                if x >= n && x - k >= m {
                    found = Some(step);
                    break 'steps;
                }
            }
        }
        let Some(steps) = found else { return self.push(a, b, c, d) };
        let (mut x, mut y) = (n, m);
        let mut edits = Vec::new();
        for step in (1..=steps).rev() {
            let far = &trace[step as usize];
            let k = x - y;
            let down = k == -step || (k != step && far[at(k - 1)] < far[at(k + 1)]);
            let from = if down { k + 1 } else { k - 1 };
            let (px, py) = (far[at(from)], far[at(from)] - from);
            edits.push(if down { (px, px, py, py + 1) } else { (px, px + 1, py, py) });
            (x, y) = (px, py);
        }
        for (x0, x1, y0, y1) in edits.into_iter().rev() {
            self.push(a + x0 as usize, a + x1 as usize, c + y0 as usize, c + y1 as usize);
        }
    }
}

/// Words of both that are the same, as a share of the longer one.
fn shared_words(old: &str, new: &str) -> f64 {
    fn words(text: &str) -> impl Iterator<Item = &str> {
        text.split_whitespace().flat_map(|word| {
            // Chinese has no spaces: there every character counts.
            let pieces: Vec<&str> = if word.is_ascii() { vec![word] } else { word.split_inclusive(|c: char| c as u32 > 0x2e7f).collect() };
            pieces
        })
    }
    let mut count: HashMap<&str, i64> = HashMap::new();
    let (mut before, mut after, mut shared) = (0, 0, 0);
    for word in words(old) {
        *count.entry(word).or_default() += 1;
        before += 1;
    }
    for word in words(new) {
        after += 1;
        if let Some(left) = count.get_mut(word).filter(|left| **left > 0) {
            *left -= 1;
            shared += 1;
        }
    }
    shared as f64 / before.max(after).max(1) as f64
}

pub fn compare(old: &str, new: &str) -> Difference {
    with_edges(old, new).0
}

/// The difference, and every stretch of lines that is not the same, in order: a place with the blank lines at its edges,
/// and what is nothing but blank lines. Between these, one line stands for one line.
pub fn with_edges(old: &str, new: &str) -> (Difference, Vec<Change>) {
    let mut known = HashMap::from([("", 0)]);
    let (before, after) = (numbered(old, &mut known), numbered(new, &mut known));
    let mut lines = Lines { old: &before, new: &after, out: Vec::new() };
    lines.compare((0, before.len()), (0, after.len()));
    let edges = lines.out;
    let mut changes = edges.clone();
    // Blank lines at the edges belong to the space around.
    let trim = |lines: &[u32], start: &mut usize, end: &mut usize| {
        while *start < *end && lines[*end - 1] == 0 {
            *end -= 1;
        }
        while *start < *end && lines[*start] == 0 {
            *start += 1;
        }
    };
    for change in &mut changes {
        trim(&before, &mut change.old_start, &mut change.old_end);
        trim(&after, &mut change.start, &mut change.end);
    }
    changes.retain(|c| c.start < c.end || c.old_start < c.old_end);
    let written = |lines: &[u32]| lines.iter().filter(|&&line| line != 0).count();
    let (total, changed) = (written(&before).max(written(&after)), changes.iter().map(|c| written(&before[c.old_start..c.old_end]).max(written(&after[c.start..c.end]))).sum::<usize>());
    if written(&before).min(written(&after)) >= FEW_LINES && changed * 10 > total * 8 && shared_words(old, new) < 0.5 {
        return (Difference { changes: Vec::new(), rewritten: true }, edges);
    }
    (Difference { changes, rewritten: false }, edges)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `(start, end, old_start, old_end)` of each place.
    fn places(old: &str, new: &str) -> Vec<(usize, usize, usize, usize)> {
        let found = compare(old, new);
        assert!(!found.rewritten);
        found.changes.iter().map(|c| (c.start, c.end, c.old_start, c.old_end)).collect()
    }

    #[test]
    fn finds_changed_new_and_removed_lines() {
        assert_eq!(places("a\nb\nc\n", "a\nb\nc\n"), []);
        assert_eq!(places("a\nb\nc\n", "a\nB\nc\n"), [(1, 2, 1, 2)]);
        assert_eq!(places("a\nc\n", "a\nb\nc\n"), [(1, 2, 1, 1)]);
        assert_eq!(places("a\nb\nc\n", "a\nc\n"), [(1, 1, 1, 2)]);
        assert_eq!(places("", "a\nb\n"), [(0, 2, 0, 0)]);
        assert_eq!(places("one\n\ntwo\n\nthree\n", "ONE\n\ntwo\n\nTHREE\n"), [(0, 1, 0, 1), (4, 5, 4, 5)]);
        // A paragraph between two others, without the blank line that came with it.
        assert_eq!(places("a\n\nb\n", "a\n\nn\n\nb\n"), [(2, 3, 2, 2)]);
        assert_eq!(places("a\n\nn\n\nb\n", "a\n\nb\n"), [(2, 2, 2, 3)]);
    }

    #[test]
    fn blank_space_is_no_place() {
        assert_eq!(places("a\nb\n", "a  \n\n\nb"), []);
        assert_eq!(places("  a\n", "a\n"), [(0, 1, 0, 1)]);
    }

    /// What is outside the places is the same on both sides, for many texts that say little of themselves.
    #[test]
    fn everything_else_is_the_same() {
        let mut seed = 7u32;
        let mut next = |n: u32| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 16) % n
        };
        for _ in 0..2000 {
            let mut text = |kinds| (0..next(10)).map(|_| ["a", "b", "", "c", "d", "e"][next(kinds) as usize]).collect::<Vec<_>>();
            let (old, new) = (text(6), text(4));
            let found = compare(&old.join("\n"), &new.join("\n"));
            let (mut a, mut c) = (0, 0);
            let (old, new): (Vec<_>, Vec<_>) = (old.join("\n").split('\n').map(String::from).collect(), new.join("\n").split('\n').map(String::from).collect());
            let end = Change { start: new.len(), end: new.len(), old_start: old.len(), old_end: old.len() };
            for change in found.changes.iter().chain([&end]) {
                let kept = |lines: &[String]| lines.iter().filter(|l| !l.is_empty()).cloned().collect::<Vec<_>>();
                assert_eq!(kept(&old[a..change.old_start]), kept(&new[c..change.start]), "{old:?} {new:?}");
                (a, c) = (change.old_end, change.end);
            }
        }
    }

    #[test]
    fn a_text_written_anew_is_said_to_be() {
        let old: String = (0..40).map(|i| format!("the first text has line {i} like this\n")).collect();
        let new: String = (0..40).map(|i| format!("alles steht nun anders da, Zeile {i} auch\n")).collect();
        assert_eq!(compare(&old, &new), Difference { changes: Vec::new(), rewritten: true });
        // A word in every line is not that.
        let touched = old.replace("first", "second");
        assert_eq!(places(&old, &touched), [(0, 40, 0, 40)]);
    }

    #[test]
    fn many_changes_in_a_large_text_take_no_time() {
        let old: String = (0..60_000).map(|i| if i % 2 == 0 { "\n".into() } else { format!("line {i}\n") }).collect();
        let new: String = (0..60_000).map(|i| if i % 2 == 0 { "\n".into() } else if i % 9 == 0 { format!("changed {i}\n") } else { format!("line {i}\n") }).collect();
        let start = std::time::Instant::now();
        assert_eq!(compare(&old, &new).changes.len(), (0..60_000).filter(|i| i % 2 == 1 && i % 9 == 0).count());
        assert!(start.elapsed() < std::time::Duration::from_secs(2), "{:?}", start.elapsed());
    }

    // The three below are those of the comparison with Git before this one, with its cases.
    #[test]
    fn added_modified_and_deleted_lines() {
        assert_eq!(places("one\ntwo\nthree\nfour\nfive\nsix\n", "one\nnew\ntwo\nTHREE\nfour\nsix\n"), [(1, 2, 1, 1), (3, 4, 2, 3), (5, 5, 4, 5)]);
        assert_eq!(places("", "A"), [(0, 1, 0, 0)]);
        assert_eq!(places("a\nb\n", "a\nb\n"), []);
    }

    #[test]
    fn whitespace_only_changes_are_left_out() {
        for (base, current) in
            [("a\nb\n", "a  \nb\n"), ("a\nb\n", "a\r\nb\r\n"), ("a\r\nb\r\n", "a\nb\r\n"), ("a\nb\n", "a\nb"), ("a\n\nb\n", "a\n\n\n\nb\n"), ("a\n\n\nb\n", "a\n\nb\n")]
        {
            assert_eq!(places(base, current), [], "{base:?} {current:?}");
        }
        assert_eq!(places("a\n  b\n", "a\n    b\n"), [(1, 2, 1, 2)]);
        assert_eq!(places("a\0b\nc\n", "a\0b\nC\n"), [(1, 2, 1, 2)]);
    }

    #[test]
    fn many_scattered_edits_in_a_long_file() {
        let base: Vec<String> = (0..100_000).map(|i| format!("line {i}")).collect();
        let edited = |i: usize| i >= 7 && (i - 7) % 33 == 0;
        let current: Vec<String> = base.iter().enumerate().map(|(i, line)| if edited(i) { format!("{line} changed") } else { line.clone() }).collect();
        let expected: Vec<_> = (0..100_000).filter(|&i| edited(i)).map(|i| (i, i + 1, i, i + 1)).collect();
        assert_eq!(places(&(base.join("\n") + "\n"), &(current.join("\n") + "\n")), expected);
    }
}

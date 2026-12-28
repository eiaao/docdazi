//! Which files of the working folder are shown, and what the search box above the tree finds among
//! them: the one place where names are matched, for the Windows app (commands.rs) and the macOS app
//! (serve.rs). The disk is not read: the app hands over the paths it would show, and is answered with
//! places in that list.
//!
//! Words, wildcards and rules ignore case and accents. An expression ignores case only: which letters
//! it names is said exactly.

use crate::error::{AppError, AppResult};
use regex::{Regex, RegexBuilder};
use serde::{Deserialize, Serialize};
use std::cmp::Reverse;
use std::collections::HashMap;
use std::ops::Range;
use std::sync::{Arc, LazyLock, Mutex};
use unicode_normalization::char::{compose, decompose_canonical, is_combining_mark};
use unicode_normalization::UnicodeNormalization;

/// Large counted repetitions make an expression whose every step is slow; one beyond this counts as wrong.
const EXPRESSION_SIZE: usize = 1 << 21;

// ---------------------------------------------------------------- text and where it came from

/// Text to match in, and which part of the original each of its bytes stands for.
struct Text {
    text: String,
    /// Per byte, the part of the original in UTF-16 units. None: it is the original, in ASCII.
    source: Option<Box<[(u32, u32)]>>,
}

impl Text {
    /// Letters written as a letter and its accent count as one, so a wildcard for one takes both.
    /// `loose`: without case and accents.
    fn new(original: &str, loose: bool) -> Text {
        if original.is_ascii() {
            return Text { text: if loose { original.to_ascii_lowercase() } else { original.to_string() }, source: None };
        }
        let mut letters: Vec<(char, u32, u32)> = Vec::with_capacity(original.len());
        let mut at = 0;
        for letter in original.chars() {
            let (start, end) = (at, at + letter.len_utf16() as u32);
            at = end;
            decompose_canonical(letter, |part| {
                if let Some(last) = letters.last_mut() {
                    let mark = is_combining_mark(part);
                    if let Some(whole) = compose(last.0, part).filter(|_| !(mark && loose)) {
                        *last = (whole, last.1, end);
                        return;
                    }
                    if mark && loose {
                        last.2 = end;
                        return;
                    }
                }
                letters.push((part, start, end));
            });
        }
        let (mut text, mut source) = (String::with_capacity(original.len()), Vec::with_capacity(original.len()));
        for (letter, start, end) in letters {
            let from = text.len();
            match letter {
                'ς' if loose => text.push('σ'),
                _ if loose => text.extend(letter.to_lowercase()),
                _ => text.push(letter),
            }
            source.resize(source.len() + text.len() - from, (start, end));
        }
        Text { text, source: Some(source.into()) }
    }

    fn original(&self, part: Range<usize>) -> (u32, u32) {
        match &self.source {
            None => (part.start as u32, part.end as u32),
            Some(source) => (source[part.start].0, source[part.end - 1].1),
        }
    }
}

fn loose(text: &str) -> String {
    Text::new(text, true).text
}

fn expression(text: &str) -> Option<Regex> {
    RegexBuilder::new(&text.nfc().collect::<String>()).case_insensitive(true).size_limit(EXPRESSION_SIZE).build().ok()
}

/// `*` and `?` stay within one name; `**` goes through folders, and `**/` is also none at all.
fn wildcard(pattern: &str) -> String {
    let mut result = String::from("(?s)");
    let mut rest = pattern;
    while let Some(next) = rest.chars().next() {
        let (made, length) = match next {
            '*' if rest.starts_with("**/") => ("(?:.*?/)?".to_string(), 3),
            '*' if rest.starts_with("**") => (".*?".to_string(), 2),
            '*' => ("[^/]*?".to_string(), 1),
            '?' => ("[^/]".to_string(), 1),
            other => (regex::escape(other.encode_utf8(&mut [0; 4])), other.len_utf8()),
        };
        result.push_str(&made);
        rest = &rest[length..];
    }
    result
}

// ---------------------------------------------------------------- types

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum FileType {
    Documents,
    Tables,
    Code,
    Pictures,
    Pdf,
    Media,
}

const TYPES: [FileType; 6] = [FileType::Documents, FileType::Tables, FileType::Code, FileType::Pictures, FileType::Pdf, FileType::Media];

#[derive(Deserialize)]
struct Members {
    extensions: Vec<String>,
    names: Vec<String>,
    prefixes: Vec<String>,
}

#[derive(Default)]
struct TypeOf {
    extensions: HashMap<String, FileType>,
    names: HashMap<String, FileType>,
    prefixes: Vec<(String, FileType)>,
}

/// file_types.json, which the browser stand-in of the Windows app reads as well.
static TYPE_OF: LazyLock<TypeOf> = LazyLock::new(|| {
    let types: HashMap<FileType, Members> = serde_json::from_str(include_str!("file_types.json")).expect("file_types.json");
    let mut result = TypeOf::default();
    for (kind, members) in types {
        result.extensions.extend(members.extensions.into_iter().map(|extension| (extension, kind)));
        result.names.extend(members.names.into_iter().map(|name| (name, kind)));
        result.prefixes.extend(members.prefixes.into_iter().map(|prefix| (prefix, kind)));
    }
    result
});

/// `name` and `extension` in lower case.
fn type_of(name: &str, extension: &str) -> Option<FileType> {
    let known = &*TYPE_OF;
    let by_name = || known.names.get(name).or_else(|| known.prefixes.iter().find(|(prefix, _)| name.starts_with(prefix)).map(|(_, kind)| kind));
    known.extensions.get(extension).or_else(by_name).copied()
}

// ---------------------------------------------------------------- the list

struct File {
    path: String,
    /// Lower case, without the dot; empty for "Makefile" and ".env".
    extension: String,
    kind: Option<FileType>,
    /// Without case and accents, and where the name begins in it.
    loose: Text,
    loose_name: usize,
    /// The path itself, unless its letters are written in parts.
    exact: Option<Text>,
    /// Where the name begins in the path, in bytes and in UTF-16 units.
    name: usize,
    name_utf16: u32,
}

impl File {
    fn new(path: String) -> File {
        let name = path.rfind('/').map_or(0, |at| at + 1);
        let lower = path[name..].to_lowercase();
        let extension = lower.rsplit_once('.').filter(|(stem, _)| !stem.is_empty()).map_or("", |(_, extension)| extension).to_string();
        let loose = Text::new(&path, true);
        let exact = (!path.is_ascii()).then(|| Text::new(&path, false));
        File {
            kind: type_of(&lower, &extension),
            loose_name: loose.text.rfind('/').map_or(0, |at| at + 1),
            name_utf16: path[..name].encode_utf16().count() as u32,
            extension,
            loose,
            exact,
            name,
            path,
        }
    }

    fn exact(&self) -> (&str, usize) {
        match &self.exact {
            None => (&self.path, self.name),
            Some(exact) => (&exact.text, exact.text.rfind('/').map_or(0, |at| at + 1)),
        }
    }

    /// What of the original an expression matched.
    fn exact_original(&self, part: Range<usize>) -> (u32, u32) {
        self.exact.as_ref().map_or((part.start as u32, part.end as u32), |exact| exact.original(part))
    }
}

/// The files an app would show without a filter, in its order.
pub struct List(Vec<File>);

/// The lists the windows gave, each under the name of its window.
#[derive(Default)]
pub struct Lists(Mutex<HashMap<String, (u64, Arc<List>)>>);

impl Lists {
    /// `files`: paths inside the folder, with "/". The list takes the place of the one before it.
    pub fn set(&self, list: String, version: u64, files: Vec<String>) {
        let files = Arc::new(List(files.into_iter().map(File::new).collect()));
        self.0.lock().expect("lists").insert(list, (version, files));
    }

    pub fn forget(&self, list: &str) {
        self.0.lock().expect("lists").remove(list);
    }

    /// The answers are places in the list, so they are only given for the very list that is asked about.
    pub fn get(&self, list: &str, version: u64) -> AppResult<Arc<List>> {
        let lists = self.0.lock().expect("lists");
        let found = lists.get(list).filter(|(held, _)| *held == version);
        found.map(|(_, files)| files.clone()).ok_or_else(|| AppError::new("unknown-list", format!("{list} {version}")))
    }
}

// ---------------------------------------------------------------- the filter

#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
pub struct FileFilter {
    pub types: Vec<FileType>,
    /// In lower case, without the dot. They add to the types.
    pub extensions: Vec<String>,
    /// In one line; `regex`: it is an expression.
    pub rule: String,
    pub regex: bool,
    /// Folders inside the folder, with "/" and none at the end.
    pub hidden: Vec<String>,
}

enum Pattern {
    /// Contained in the name.
    Plain(String),
    /// The whole name.
    Name(Regex),
    /// The whole path.
    Path(Regex),
}

impl Pattern {
    fn new(text: &str) -> Option<Pattern> {
        let mut text = loose(text).replace('\\', "/");
        if !text.contains(['*', '?', '/']) {
            return Some(Pattern::Plain(text));
        }
        if text.ends_with('/') {
            text.push_str("**");
        }
        let whole = |pattern: &str| expression(&format!("^(?:{})$", wildcard(pattern)));
        // One at the beginning says: from the folder itself.
        if text.contains('/') { whole(text.trim_start_matches('/')).map(Pattern::Path) } else { whole(&text).map(Pattern::Name) }
    }

    fn fits(&self, file: &File) -> bool {
        let name = &file.loose.text[file.loose_name..];
        match self {
            Pattern::Plain(text) => name.contains(text.as_str()),
            Pattern::Name(pattern) => pattern.is_match(name),
            Pattern::Path(pattern) => pattern.is_match(&file.loose.text),
        }
    }
}

enum Rule {
    Patterns { wanted: Vec<Pattern>, unwanted: Vec<Pattern> },
    Expression(Regex),
}

impl Rule {
    /// None when it cannot be read.
    fn new(text: &str, regex: bool) -> Option<Rule> {
        let text = text.trim();
        if regex && !text.is_empty() {
            return expression(text).map(Rule::Expression);
        }
        let (mut wanted, mut unwanted) = (Vec::new(), Vec::new());
        for part in text.split([',', '，']).map(str::trim) {
            let (part, list) = match part.strip_prefix(['!', '！']) {
                Some(rest) => (rest.trim(), &mut unwanted),
                None => (part, &mut wanted),
            };
            if !part.is_empty() {
                list.push(Pattern::new(part)?);
            }
        }
        Some(Rule::Patterns { wanted, unwanted })
    }

    fn fits(&self, file: &File) -> bool {
        match self {
            Rule::Patterns { wanted, unwanted } => (wanted.is_empty() || wanted.iter().any(|p| p.fits(file))) && !unwanted.iter().any(|p| p.fits(file)),
            Rule::Expression(expression) => expression.is_match(file.exact().0),
        }
    }
}

/// What cannot be read: while it is written an expression often cannot.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Part {
    Rule,
    Query,
}

#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Filtered {
    Files(Vec<u32>),
    Wrong(Part),
}

#[derive(Debug, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Found {
    Hits(Vec<Hit>),
    Wrong(Part),
}

/// The file, and what matched in its name and in the folder before it: start, length, start, length…
/// in UTF-16 units.
#[derive(Debug, PartialEq, Serialize)]
pub struct Hit(u32, Vec<u32>, Vec<u32>);

#[derive(Debug, PartialEq, Serialize)]
pub struct Counts {
    /// All types, in the menu's order.
    types: Vec<(FileType, usize)>,
    /// Those in the list, the most frequent first.
    extensions: Vec<(String, usize)>,
    /// How many files each of the filters asked about shows; none where its rule cannot be read.
    filters: Vec<Option<usize>>,
}

impl List {
    fn shown(&self, filter: &FileFilter) -> Option<impl Iterator<Item = (u32, &File)>> {
        let rule = Rule::new(&filter.rule, filter.regex)?;
        let hidden: Vec<String> = filter.hidden.iter().map(|folder| format!("{folder}/")).collect();
        let every = filter.types.is_empty() && filter.extensions.is_empty();
        let (types, extensions) = (filter.types.clone(), filter.extensions.clone());
        let fits = move |file: &File| {
            (every || file.kind.is_some_and(|kind| types.contains(&kind)) || extensions.contains(&file.extension))
                && !hidden.iter().any(|folder| file.path.starts_with(folder.as_str()))
                && rule.fits(file)
        };
        Some(self.0.iter().enumerate().filter(move |(_, file)| fits(file)).map(|(at, file)| (at as u32, file)))
    }

    pub fn filter(&self, filter: &FileFilter) -> Filtered {
        self.shown(filter).map_or(Filtered::Wrong(Part::Rule), |files| Filtered::Files(files.map(|(at, _)| at).collect()))
    }

    pub fn count(&self, filters: &[FileFilter]) -> Counts {
        let mut extensions: HashMap<&str, usize> = HashMap::new();
        for file in self.0.iter().filter(|file| !file.extension.is_empty()) {
            *extensions.entry(&file.extension).or_default() += 1;
        }
        let mut extensions: Vec<(String, usize)> = extensions.into_iter().map(|(extension, count)| (extension.to_string(), count)).collect();
        extensions.sort_by(|a, b| (Reverse(a.1), &a.0).cmp(&(Reverse(b.1), &b.0)));
        Counts {
            types: TYPES.map(|kind| (kind, self.0.iter().filter(|file| file.kind == Some(kind)).count())).into(),
            extensions,
            filters: filters.iter().map(|filter| self.shown(filter).map(Iterator::count)).collect(),
        }
    }

    /// Those that match in their name, the shorter the matched text the earlier; then those that match only in the
    /// path. Otherwise in the order of the list, and with an expression always.
    pub fn find(&self, filter: &FileFilter, query: &str, regex: bool) -> Found {
        let Some(shown) = self.shown(filter) else { return Found::Wrong(Part::Rule) };
        let Some(finder) = Finder::new(query, regex) else { return Found::Wrong(Part::Query) };
        let (mut names, mut paths) = (Vec::new(), Vec::new());
        for (at, file) in shown {
            if let Some(found) = finder.find(file) {
                let hit = marks(at, file, found.parts);
                if found.in_name { names.push((found.length, hit)) } else { paths.push(hit) }
            }
        }
        names.sort_by_key(|(length, _)| *length);
        Found::Hits(names.into_iter().map(|(_, hit)| hit).chain(paths).collect())
    }
}

// ---------------------------------------------------------------- the search box

enum Word {
    Plain(String),
    Wildcard(Regex),
}

enum Finder {
    /// All of them have to be there.
    Words(Vec<Word>),
    Expression(Regex),
}

struct Match {
    in_name: bool,
    /// Of the matched text, in letters. 0 with an expression, which orders nothing.
    length: usize,
    /// Of the original path, in UTF-16 units.
    parts: Vec<(u32, u32)>,
}

impl Word {
    /// The leftmost; with a wildcard the shortest.
    fn find(&self, text: &str) -> Option<Range<usize>> {
        let pattern = match self {
            Word::Plain(word) => return text.find(word.as_str()).map(|at| at..at + word.len()),
            Word::Wildcard(pattern) => pattern,
        };
        let mut best = pattern.find(text)?.range();
        let mut from = best.start;
        while let Some(letter) = text[from..].chars().next() {
            let Some(next) = pattern.find_at(text, from + letter.len_utf8()) else { break };
            from = next.start();
            if text[next.range()].chars().count() < text[best.clone()].chars().count() {
                best = next.range();
            }
        }
        Some(best)
    }
}

impl Finder {
    /// None when it cannot be read.
    fn new(query: &str, regex: bool) -> Option<Finder> {
        if regex {
            return expression(query.trim()).map(Finder::Expression);
        }
        let query = loose(query).replace('\\', "/");
        let words = query.split_whitespace().map(|word| word.trim_matches('*')).filter(|word| !word.is_empty());
        words.map(|word| if word.contains(['*', '?']) { expression(&wildcard(word)).map(Word::Wildcard) } else { Some(Word::Plain(word.to_string())) }).collect::<Option<_>>().map(Finder::Words)
    }

    fn find(&self, file: &File) -> Option<Match> {
        match self {
            Finder::Words(words) => {
                let Text { text, .. } = &file.loose;
                let mut found = Match { in_name: true, length: 0, parts: Vec::with_capacity(words.len()) };
                for word in words {
                    let part = match word.find(&text[file.loose_name..]) {
                        Some(part) => part.start + file.loose_name..part.end + file.loose_name,
                        None => {
                            found.in_name = false;
                            word.find(text)?
                        }
                    };
                    found.length += text[part.clone()].chars().count();
                    found.parts.push(file.loose.original(part));
                }
                Some(found)
            }
            Finder::Expression(expression) => {
                let (path, name) = file.exact();
                // Asked for in the whole path, so "^" is the beginning of that.
                let in_name = expression.find_at(path, name);
                let part = in_name.or_else(|| expression.find(path))?.range();
                let parts = if part.is_empty() { Vec::new() } else { vec![file.exact_original(part)] };
                Some(Match { in_name: in_name.is_some(), length: 0, parts })
            }
        }
    }
}

/// Parts that touch become one.
fn marks(at: u32, file: &File, mut parts: Vec<(u32, u32)>) -> Hit {
    let name = file.name_utf16;
    let Hit(_, mut in_name, mut in_folder) = Hit(at, Vec::new(), Vec::new());
    parts.sort_unstable();
    let mut whole: Vec<(u32, u32)> = Vec::with_capacity(parts.len());
    for (start, end) in parts {
        match whole.last_mut() {
            Some(last) if start <= last.1 => last.1 = last.1.max(end),
            _ => whole.push((start, end)),
        }
    }
    for (start, end) in whole {
        // The "/" between the two is shown in neither.
        let folder_end = end.min(name.saturating_sub(1));
        if start < folder_end {
            in_folder.extend([start, folder_end - start]);
        }
        let start = start.max(name);
        if start < end {
            in_name.extend([start - name, end - start]);
        }
    }
    Hit(at, in_name, in_folder)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn list(files: &[String]) -> List {
        List(files.iter().cloned().map(File::new).collect())
    }

    #[derive(Deserialize)]
    #[serde(default, deny_unknown_fields)]
    #[derive(Default)]
    struct Case {
        why: String,
        query: String,
        types: Vec<FileType>,
        extensions: Vec<String>,
        rule: String,
        regex: bool,
        hidden: Vec<String>,
        /// Of the rule in "find".
        rule_regex: bool,
        files: Option<Vec<String>>,
        wrong: Option<String>,
    }

    #[derive(Deserialize)]
    struct Group {
        files: Vec<String>,
        find: Vec<Case>,
        filter: Vec<Case>,
    }

    fn part(units: &[u16], parts: &[u32]) -> String {
        let (mut result, mut at) = (String::new(), 0);
        for pair in parts.chunks(2) {
            let (start, end) = (pair[0] as usize, (pair[0] + pair[1]) as usize);
            result += &format!("{}[{}]", String::from_utf16(&units[at..start]).unwrap(), String::from_utf16(&units[start..end]).unwrap());
            at = end;
        }
        result + &String::from_utf16(&units[at..]).unwrap()
    }

    fn marked(path: &str, Hit(_, name, folder): &Hit) -> String {
        let units = |text: &str| text.encode_utf16().collect::<Vec<_>>();
        match path.rsplit_once('/') {
            Some((before, own)) => format!("{}/{}", part(&units(before), folder), part(&units(own), name)),
            None => part(&units(path), name),
        }
    }

    /// The table the browser stand-in of the Windows app is held to as well (tests/unit/filter.test.js).
    #[test]
    fn the_shared_cases() {
        let groups: Vec<Group> = serde_json::from_str(include_str!("../../tests/filter-cases.json")).unwrap();
        for Group { files, find, filter } in groups {
            let list = list(&files);
            for case in find {
                let filter = FileFilter { types: case.types, extensions: case.extensions, rule: case.rule, regex: case.rule_regex, hidden: case.hidden };
                let (found, wrong) = match list.find(&filter, &case.query, case.regex) {
                    Found::Hits(hits) => (Some(hits.iter().map(|hit| marked(&files[hit.0 as usize], hit)).collect()), None),
                    Found::Wrong(part) => (None, Some(format!("{part:?}").to_lowercase())),
                };
                assert_eq!((found, wrong), (case.files, case.wrong), "{} {}", case.query, case.why);
            }
            for case in filter {
                let filter = FileFilter { types: case.types, extensions: case.extensions, rule: case.rule, regex: case.regex, hidden: case.hidden };
                let (found, wrong) = match list.filter(&filter) {
                    Filtered::Files(found) => (Some(found.iter().map(|&at| files[at as usize].clone()).collect::<Vec<_>>()), None),
                    Filtered::Wrong(part) => (None, Some(format!("{part:?}").to_lowercase())),
                };
                assert_eq!(list.count(&[filter.clone()]).filters, [found.as_ref().map(Vec::len)], "{filter:?}");
                assert_eq!((found, wrong), (case.files, case.wrong), "{filter:?} {}", case.why);
            }
        }
    }

    #[test]
    fn counts_are_of_the_whole_list() {
        let files = ["a.md", "b.MD", "c.txt", "Makefile", ".env.local", "d.csv", "e.bin", "LICENSE", "bin"].map(String::from);
        let only = |rule: &str, regex| FileFilter { rule: rule.into(), regex, ..FileFilter::default() };
        let counts = serde_json::to_value(list(&files).count(&[only("*.md", false), only("(", true), only("", true)])).unwrap();
        assert_eq!(counts, serde_json::json!({
            "types": [["documents", 4], ["tables", 1], ["code", 2], ["pictures", 0], ["pdf", 0], ["media", 0]],
            "extensions": [["md", 2], ["bin", 1], ["csv", 1], ["local", 1], ["txt", 1]],
            "filters": [2, null, 9],
        }));
    }

    #[test]
    fn answers_are_only_for_the_list_that_is_asked_about() {
        let lists = Lists::default();
        let code = |list, version| lists.get(list, version).err().map(|err| err.code);
        assert_eq!(code("one", 1), Some("unknown-list"));
        lists.set("one".into(), 1, vec!["old.md".into(), "older.md".into()]);
        lists.set("one".into(), 2, vec!["new.md".into()]);
        assert_eq!(lists.get("one", 2).unwrap().0.len(), 1);
        assert_eq!([code("one", 1), code("one", 3), code("two", 2)], [Some("unknown-list"); 3]);
        lists.forget("one");
        assert_eq!(code("one", 2), Some("unknown-list"));
    }

    /// What takes other engines forever, and what this one would only finish after minutes.
    #[test]
    fn no_expression_takes_long() {
        let files: Vec<String> = (0..10_000).map(|i| format!("{}/{}{i}!.md", "a".repeat(40), "a".repeat(40))).collect();
        let list = list(&files);
        for query in ["(a+)+$", "(a|aa)+$", "(.*a){12}b", r"(\w{9}\w*){9}x", "(a?){99}a{99}", r"[\w ]{60}q", r"(a|\w){70}$", r"\w{5}x", r"\w{12}x", r"\w{20}x", r"\w{40}x", r"(\w{5}\w*){5}x"] {
            let start = std::time::Instant::now();
            let found = matches!(list.find(&FileFilter::default(), query, true), Found::Hits(_));
            eprintln!("{query}: {found} {:?}", start.elapsed());
            assert!(start.elapsed().as_secs() < 10, "{query}");
        }
        assert_eq!(list.find(&FileFilter::default(), r"((\w{50}){50}){50}", true), Found::Wrong(Part::Query));
    }

    /// `cargo test --release --no-default-features -- --ignored --nocapture filter_speed`
    #[test]
    #[ignore]
    fn filter_speed() {
        for count in [10_000, 50_000] {
            let files: Vec<String> = (0..count).map(|i| format!("src/module-{}/part-{}/{}-{i}.{}", i % 40, i % 300, ["parser", "会议记录", "plan"][i % 3], ["js", "md", "csv", "png"][i % 4])).collect();
            let time = |what: &str, job: &dyn Fn() -> String| {
                let mut times: Vec<_> = (0..20).map(|_| { let start = std::time::Instant::now(); let size = job().len(); (start.elapsed(), size) }).collect();
                times.sort();
                eprintln!("{count} {what}: p50 {:?} p95 {:?}, {} bytes", times[10].0, times[18].0, times[0].1);
            };
            let list = list(&files);
            let ruled = FileFilter { types: vec![FileType::Code, FileType::Documents], rule: "src/**/part-1*/**, !*.test.*, !report".into(), ..FileFilter::default() };
            time("take the list in", &|| { self::list(&files); String::new() });
            for (query, regex) in [("a", false), ("plan 12", false), ("p*n", false), ("^src/.*1[12].*md$", true), (r"\w+-\d+", true)] {
                time(&format!("find {query}"), &|| serde_json::to_string(&list.find(&FileFilter::default(), query, regex)).unwrap());
                time(&format!("find {query} in filtered"), &|| serde_json::to_string(&list.find(&ruled, query, regex)).unwrap());
            }
            time("filter", &|| serde_json::to_string(&list.filter(&ruled)).unwrap());
            time("count with 10 filters", &|| serde_json::to_string(&list.count(&vec![ruled.clone(); 10])).unwrap());
        }
    }
}

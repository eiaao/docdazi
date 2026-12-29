//! Taking back what other programs changed: a place, a row of a table or a whole file goes back to how it was seen
//! last, and each such step can be taken back itself, as can "seen". What is on the disk decides: when a file is not
//! the one that was asked about any more, nothing is written.
//!
//! Steps are remembered while the app runs. Of a file that was written a step keeps what was in the place that changed.

use super::*;
use crate::disk::{Baseline, ReadResult};
use crate::inbox::Inbox;
use crate::restore::{self, Stored};
use crate::replace;
use std::collections::BTreeMap;

/// What to restore in a file.
#[derive(Debug, Deserialize)]
pub struct Asked {
    pub folder: String,
    pub path: String,
    /// Of the file as it is on screen, or in the list; none when it is gone.
    pub hash: Option<String>,
    /// The encoding the document is known by, when it is open.
    pub encoding: Option<Encoding>,
    /// What the user was shown it is: one that was listed as renamed is never thrown away as new, nor the other way round.
    #[serde(default)]
    pub state: Option<State>,
}

#[derive(Debug, Serialize)]
pub struct Restored {
    /// For `undo_step`.
    pub step: u64,
    /// Where the file is now; none when it is gone.
    pub path: Option<String>,
    /// The file as it is now, when it was written.
    pub document: Option<ReadResult>,
    /// What there is still to look at in it, as `compare` gives it.
    pub compared: Option<Compared>,
}

#[derive(Debug, Serialize)]
pub struct Undone {
    pub path: Option<String>,
    pub document: Option<ReadResult>,
}

/// What stood at `at` of a file, where `len` bytes are now.
pub(super) struct Piece {
    at: usize,
    len: usize,
    bytes: Vec<u8>,
}

impl Piece {
    fn between(before: &[u8], after: &[u8]) -> Piece {
        let at = before.iter().zip(after).take_while(|(a, b)| a == b).count();
        let tail = before[at..].iter().rev().zip(after[at..].iter().rev()).take_while(|(a, b)| a == b).count();
        Piece { at, len: after.len() - at - tail, bytes: before[at..before.len() - tail].to_vec() }
    }

    fn back(&self, after: &[u8]) -> Vec<u8> {
        [&after[..self.at], &self.bytes, &after[self.at + self.len..]].concat()
    }
}

pub(super) enum What {
    Seen,
    /// `hash`: of what was written.
    Written { path: PathBuf, hash: String, piece: Piece, encoding: Encoding },
    /// A file that was gone was made again, in folders that were made again.
    Made { path: PathBuf, hash: String, folders: Vec<PathBuf> },
    Renamed { from: PathBuf, to: PathBuf, hash: String, folders: Vec<PathBuf>, notes: Vec<u32> },
    /// Moved to the recycle bin, where it is `bin` if that was told.
    Removed { path: PathBuf, bin: Option<PathBuf> },
    /// The same, by the macOS app, which also moves it back.
    #[cfg(target_os = "macos")]
    RemovedThere { path: PathBuf },
}

#[derive(Default)]
pub(super) struct Steps {
    last: u64,
    kept: BTreeMap<u64, (Vec<Noted>, What)>,
}

impl Steps {
    /// Whether one of them goes back to the text in this file.
    pub(super) fn need(&self, dir: &Path, file: &str) -> bool {
        self.kept.values().flat_map(|(noted, _)| noted).any(|noted| {
            noted.dir == dir && matches!(&noted.before, Some(Entry { kept: Some(Kept::File { name, .. }), .. }) if name == file)
        })
    }
}

fn text_of(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}

fn not_kept(path: &Path) -> AppError {
    AppError::new("not-kept", format!("{}: nothing is kept of it", path.display()))
}

/// The bytes of a file that has this hash; an error when it has another by now, or is gone.
fn bytes_of(path: &Path, hash: &str) -> AppResult<Vec<u8>> {
    let bytes = match disk::read_bytes(path) {
        Ok(bytes) => bytes,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Err(AppError::conflict(None)),
        Err(err) => return Err(AppError::io_at(err, path.display())),
    };
    if disk::hash(&bytes) == hash { Ok(bytes) } else { Err(went_on(path)?) }
}

fn went_on(path: &Path) -> AppResult<AppError> {
    Ok(AppError::conflict(disk::stat(path)?))
}

/// Any file, also one that is only known by its size and time.
fn is_still(path: &Path, hash: &str) -> AppResult<Look> {
    match look(path) {
        Ok(now) if now.is(hash) => Ok(now),
        Ok(_) => Err(went_on(path)?),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Err(AppError::conflict(None)),
        Err(err) => Err(AppError::io_at(err, path.display())),
    }
}

/// Makes the folder a file goes to. Returns those that were not there, the outermost first.
fn make_folder_of(path: &Path) -> AppResult<Vec<PathBuf>> {
    let missing: Vec<PathBuf> = path.ancestors().skip(1).take_while(|dir| !dir.exists()).map(Path::to_path_buf).collect();
    let mut made = Vec::new();
    for dir in missing.into_iter().rev() {
        if let Err(err) = fs::create_dir(&dir) {
            remove_empty(&made);
            return Err(AppError::io_at(err, dir.display()));
        }
        made.push(dir);
    }
    Ok(made)
}

/// Removes folders that were made here, unless something else is in them by now.
fn remove_empty(folders: &[PathBuf]) {
    for dir in folders.iter().rev() {
        if let Err(err) = fs::remove_dir(dir) {
            if err.kind() != io::ErrorKind::DirectoryNotEmpty {
                eprintln!("DocDazi: {}: {err}", dir.display());
            }
            return;
        }
    }
}

fn in_folder<T>(path: &Path, make: impl FnOnce() -> AppResult<T>) -> AppResult<(T, Vec<PathBuf>)> {
    let folders = make_folder_of(path)?;
    match make() {
        Ok(made) => Ok((made, folders)),
        Err(err) => {
            remove_empty(&folders);
            Err(err)
        }
    }
}

fn rename(from: &Path, to: &Path) -> AppResult<()> {
    disk::rename_new(from, to).map_err(|e| AppError::io_at(e, to.display()))
}

impl Seen {
    pub(super) fn keep_step(&self, noted: Vec<Noted>, what: What) -> u64 {
        let mut steps = self.steps.lock().expect("seen steps");
        steps.last += 1;
        let step = steps.last;
        steps.kept.insert(step, (noted, what));
        step
    }

    /// The folder a request is about, the path of the file in it, and what is known of that.
    fn asked(&self, asked: &Asked) -> AppResult<(Arc<Store>, PathBuf, String, Option<Entry>)> {
        let (root, path) = (pathkey::normalize(&asked.folder)?, pathkey::normalize(&asked.path)?);
        let inner = inside(&root, &path).filter(|inner| self.is_on() && is_watched(inner, &[])).ok_or_else(|| AppError::invalid(format!("not followed: {}", path.display())))?;
        let store = self.store(&root)?;
        let entry = store.book.lock().expect("seen book").files.get(&key_of(&inner)).cloned();
        Ok((store, path, inner, entry))
    }

    /// The app made the file `now` of what it was: whoever had seen that, also in other folders, has seen this.
    /// `own`: the entry of the folder it was done in, which follows as well. `after`: none when the file is gone.
    fn follow(&self, path: &Path, before: Option<&str>, after: Option<&Look>, own: Option<&Arc<Store>>) -> Vec<Noted> {
        let around = self.around(path).unwrap_or_else(|err| {
            eprintln!("DocDazi: nothing noted of {}: {err}", path.display());
            Vec::new()
        });
        let mut noted = Vec::new();
        for (store, inner) in around {
            let key = key_of(&inner);
            let step = {
                let book = store.book.lock().expect("seen book");
                let entry = book.files.get(&key);
                let had = match before {
                    Some(hash) => entry.is_some_and(|entry| entry.hash.as_deref() == Some(hash)),
                    None => entry.is_none() && book.complete,
                };
                if !had && !own.is_some_and(|own| Arc::ptr_eq(own, &store)) {
                    continue;
                }
                match (after, entry) {
                    // Its text is kept already.
                    (Some(now), Some(entry)) if entry.same(now) => (key, Some((entry.clone().under(now), None))),
                    (after, _) => (key, after.map(|now| book.entry(&inner, now))),
                }
            };
            let same_text = matches!(&step.1, Some((entry, None)) if entry.kept.is_some());
            let done = if same_text { commit_step(&store, step) } else { note_steps(&store, vec![step]) };
            match done {
                Ok(found) => noted.extend(found),
                // The file is written all the same: then the next look says it.
                Err(err) => store.book.lock().expect("seen book").trouble = Some(Trouble { code: "unwritten", message: err.to_string() }),
            }
        }
        noted
    }

    /// Puts a place back, or one of its rows. `keep` gets the text that is in the file until then.
    pub fn restore_place(&self, asked: &Asked, place: &Change, keep: impl FnOnce(&str) -> AppResult<()>) -> AppResult<Restored> {
        self.rewrite(asked, keep, |path, old, now, ending| {
            let plain = restore::plain(now);
            let (found, edges) = compare::with_edges(old, &plain);
            if let Some(edge) = found.changes.iter().position(|change| change == place).and_then(|_| edges.iter().find(|e| e.start <= place.start && place.end <= e.end && e.old_start <= place.old_start && place.old_end <= e.old_end)) {
                return Some(restore::place_back(old, now, edge, ending));
            }
            let rows = restore::rows(old, &plain, &found.changes, &edges, separator_of(&text_of(path)));
            rows.iter().flatten().any(|row| row == place).then(|| restore::place_back(old, now, place, ending))
        })
    }

    /// Writes what `change` makes of the text that was seen and the one that is there. Without a result the place that
    /// was asked for is not there any more.
    fn rewrite(&self, asked: &Asked, keep: impl FnOnce(&str) -> AppResult<()>, change: impl FnOnce(&Path, &str, &str, &'static str) -> Option<String>) -> AppResult<Restored> {
        let (store, path, _, entry) = self.asked(asked)?;
        let _turn = self.stripe(&path);
        let hash = asked.hash.as_deref().ok_or_else(|| AppError::conflict(None))?;
        let entry = entry.ok_or_else(|| not_kept(&path))?;
        let old = store.book.lock().expect("seen book").text(&entry).map_err(|e| AppError::io_at(e, "seen"))?.ok_or_else(|| not_kept(&path))?;
        let bytes = bytes_of(&path, hash)?;
        let known = || Stored::found(&old, entry.hash.as_deref()?);
        let (now, encoding, ending) = restore::read(&bytes, asked.encoding, known).ok_or_else(|| AppError::new("not-text", path.display().to_string()))?;
        let Some(text) = change(&path, &old, &now, ending) else { return Err(went_on(&path)?) };
        let written = encoding.encode(&text).ok_or_else(|| AppError::unencodable(vec![Encoding::Utf8, Encoding::Gb18030]))?;
        keep(&now.replace("\r\n", "\n"))?;
        let baseline = disk::overwrite(&path, hash, &written)?;
        let after = wrote(&path, &written);
        let plain = restore::plain(&text);
        let mut compared = Compared::of(&path, baseline.hash.clone(), old, &plain);
        // Blank space alone is no place: there is nothing left to put back.
        let done = compared.changes.is_empty() && !compared.rewritten;
        if done {
            compared = Compared::plain(State::Same, None);
        }
        let noted = self.follow(&path, Some(hash), Some(&after), done.then_some(&store));
        let step = self.keep_step(noted, What::Written { path: path.clone(), hash: baseline.hash.clone(), piece: Piece::between(&bytes, &written), encoding });
        Ok(Restored { step, path: Some(text_of(&path)), document: Some(disk::read_as(&text, encoding, baseline, None)), compared: Some(compared) })
    }

    /// Puts a whole file back: its text, or the file itself when it is gone, or its name. `discard` moves one that is
    /// new to the recycle bin and says where it is there.
    pub fn restore_file(&self, asked: &Asked, inbox: &Inbox, keep: impl FnOnce(&str) -> AppResult<()>, discard: impl FnOnce(&Path) -> AppResult<Option<PathBuf>>) -> AppResult<Restored> {
        let (store, path, inner, entry) = self.asked(asked)?;
        let Some(hash) = &asked.hash else {
            return self.make_again(&store, path, entry);
        };
        if entry.is_some() {
            return self.rewrite(asked, keep, |_, old, now, ending| Some(restore::all_back(old, now, ending)));
        }
        let _turn = self.stripe(&path);
        let was = {
            let book = store.book.lock().expect("seen book");
            if !book.complete || !book.found.contains_key(&key_of(&inner)) {
                return Err(went_on(&path)?);
            }
            book.renamed.get(&key_of(&inner)).and_then(|from| book.files.get(from)).cloned()
        };
        if asked.state.is_some_and(|state| (state == State::Renamed) != was.is_some()) {
            return Err(went_on(&path)?);
        }
        let now = is_still(&path, hash)?;
        let Some(was) = was else {
            let bin = discard(&path)?;
            let noted = self.follow(&path, now.hash.as_deref(), None, None);
            let step = self.keep_step(noted, What::Removed { path, bin });
            return Ok(Restored { step, path: None, document: None, compared: None });
        };
        let to = pathkey::normalize(&text_of(&store.root.join(&was.path)))?;
        // It went on since it was found to be the same file.
        if was.hash != now.hash {
            return Err(went_on(&path)?);
        }
        let ((), folders) = in_folder(&to, || rename(&path, &to))?;
        let notes = inbox.renamed(&path, &to).or_else(|err| {
            // Nothing is half done.
            rename(&to, &path)?;
            remove_empty(&folders);
            Err(err)
        })?;
        let mut noted = self.follow(&path, now.hash.as_deref(), None, None);
        noted.extend(self.follow(&to, None, Some(&now), Some(&store)));
        let step = self.keep_step(noted, What::Renamed { from: path, to: to.clone(), hash: hash.clone(), folders, notes });
        Ok(Restored { step, path: Some(text_of(&to)), document: None, compared: None })
    }

    fn make_again(&self, store: &Arc<Store>, path: PathBuf, entry: Option<Entry>) -> AppResult<Restored> {
        let _turn = self.stripe(&path);
        let entry = entry.ok_or_else(|| not_kept(&path))?;
        let old = store.book.lock().expect("seen book").text(&entry).map_err(|e| AppError::io_at(e, "seen"))?.ok_or_else(|| not_kept(&path))?;
        // It is back.
        if let Some(there) = disk::stat(&path)? {
            return Err(AppError::conflict(Some(there)));
        }
        let mixed = entry.mixed.as_ref().and_then(|m| m.encoding.encode(&restore::with_runs(&old, m.mark, &m.runs)));
        let stored = || entry.hash.as_deref().and_then(|hash| Stored::found(&old, hash)).and_then(|stored| stored.bytes(&old));
        // How it was stored was not written down in the past: then as new files are.
        let bytes = mixed.or_else(stored).unwrap_or_else(|| old.into_bytes());
        let (baseline, folders) = in_folder(&path, || disk::create(&path, &bytes))?;
        let after = wrote(&path, &bytes);
        let noted = self.follow(&path, None, Some(&after), Some(store));
        let step = self.keep_step(noted, What::Made { path: path.clone(), hash: baseline.hash.clone(), folders });
        Ok(Restored { step, path: Some(text_of(&path)), document: document_of(&bytes, None, baseline), compared: None })
    }

    /// Whether a file is still the one with this hash: asked before the macOS app moves it to the Trash.
    #[cfg(target_os = "macos")]
    pub fn is_still(&self, path: &Path, hash: &str) -> AppResult<bool> {
        match is_still(path, hash) {
            Ok(_) => Ok(true),
            Err(err) if err.code == "conflict" => Ok(false),
            Err(err) => Err(err),
        }
    }

    /// The macOS app has moved a file to the Trash. `undo_step` with the answer is for after it was moved back.
    #[cfg(target_os = "macos")]
    pub fn removed(&self, path: &Path, hash: &str) -> u64 {
        let noted = self.follow(path, Some(hash), None, None);
        self.keep_step(noted, What::RemovedThere { path: path.to_path_buf() })
    }

    /// The file a step was about, where it is now.
    pub fn file_of_step(&self, step: u64) -> Option<PathBuf> {
        match &self.steps.lock().expect("seen steps").kept.get(&step)?.1 {
            What::Written { path, .. } => Some(path.clone()),
            _ => None,
        }
    }

    /// Takes a step back. When that fails, because the file went on or is locked, all stays and it can be tried again.
    pub fn undo_step(&self, step: u64, inbox: &Inbox, keep: impl FnOnce(&str) -> AppResult<()>) -> AppResult<Undone> {
        let (noted, what) = self.steps.lock().expect("seen steps").kept.remove(&step).ok_or_else(|| AppError::stale(format!("step {step}")))?;
        let undone = match self.undo(&what, inbox, keep) {
            Ok(undone) => undone,
            Err(err) => {
                self.steps.lock().expect("seen steps").kept.insert(step, (noted, what));
                return Err(err);
            }
        };
        let mut failed = None;
        for Noted { store, key, before, .. } in noted {
            if let Err(err) = store.book.lock().expect("seen book").commit(vec![(key, before)], Vec::new()) {
                failed.get_or_insert(AppError::io_at(err, "seen"));
            }
        }
        failed.map_or(Ok(undone), Err)
    }

    fn undo(&self, what: &What, inbox: &Inbox, keep: impl FnOnce(&str) -> AppResult<()>) -> AppResult<Undone> {
        let mut undone = Undone { path: None, document: None };
        match what {
            What::Seen => {}
            What::Written { path, hash, piece, encoding } => {
                let _turn = self.stripe(path);
                let now = bytes_of(path, hash)?;
                let bytes = piece.back(&now);
                let text = encoding.decode(&now).ok_or_else(|| AppError::new("not-text", path.display().to_string()))?;
                keep(&text.replace("\r\n", "\n"))?;
                let baseline = disk::overwrite(path, hash, &bytes)?;
                undone = Undone { path: Some(text_of(path)), document: document_of(&bytes, Some(*encoding), baseline) };
            }
            What::Made { path, hash, folders } => {
                let _turn = self.stripe(path);
                replace::remove(path, hash)?;
                remove_empty(folders);
            }
            What::Renamed { from, to, hash, folders, notes } => {
                let _turn = self.stripe(to);
                is_still(to, hash)?;
                let ((), _) = in_folder(from, || rename(to, from))?;
                if let Err(err) = inbox.renamed_back(notes, from) {
                    rename(from, to)?;
                    return Err(err);
                }
                remove_empty(folders);
                undone.path = Some(text_of(from));
            }
            What::Removed { path, bin } => {
                let _turn = self.stripe(path);
                let bin = bin.as_ref().filter(|bin| bin.exists()).ok_or_else(|| AppError::new("not-in-trash", path.display().to_string()))?;
                in_folder(path, || rename(bin, path))?;
                forget_in_bin(bin);
                undone.path = Some(text_of(path));
            }
            #[cfg(target_os = "macos")]
            What::RemovedThere { path } => undone.path = Some(text_of(path)),
        }
        Ok(undone)
    }
}

/// Windows notes in a file beside it (`$I…` for `$R…`) where one in the recycle bin came from.
fn forget_in_bin(bin: &Path) {
    let name = bin.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_default();
    if let Some(rest) = name.strip_prefix("$R") {
        if let Err(err) = fs::remove_file(bin.with_file_name(format!("$I{rest}"))) {
            eprintln!("DocDazi: {}: {err}", bin.display());
        }
    }
}

fn document_of(bytes: &[u8], encoding: Option<Encoding>, baseline: Baseline) -> Option<ReadResult> {
    let (text, encoding, _) = restore::read(bytes, encoding, || None)?;
    Some(disk::read_as(&text, encoding, baseline, None))
}

/// As `note_steps`, for an entry whose text stays where it is.
fn commit_step(store: &Arc<Store>, (key, step): Step) -> io::Result<Vec<Noted>> {
    let mut book = store.book.lock().expect("seen book");
    let before = book.files.get(&key).cloned();
    let after = step.map(|(entry, _)| entry);
    let dir = book.dir.clone();
    book.commit(vec![(key.clone(), after)], Vec::new())?;
    Ok(vec![Noted { store: store.clone(), dir, key, before }])
}

#[cfg(test)]
mod tests {
    use super::super::tests::Place;
    use super::*;

    /// What a request asks for, of a file as it is now.
    fn ask(place: &Place, name: &str) -> Asked {
        let path = place.path(name);
        Asked { folder: place.root(), path: text_of(&path), hash: fs::read(&path).ok().map(|bytes| disk::hash(&bytes)), encoding: None, state: None }
    }

    fn back(place: &Place, name: &str, at: usize) -> AppResult<Restored> {
        place.seen.restore_place(&ask(place, name), &place.changes(name)[at], |_| Ok(()))
    }

    fn whole(place: &Place, name: &str) -> AppResult<Restored> {
        place.seen.restore_file(&ask(place, name), &place.inbox, |_| Ok(()), |_| Err(AppError::new("no-trash", "")))
    }

    fn bytes(place: &Place, name: &str) -> Vec<u8> {
        fs::read(place.path(name)).unwrap()
    }

    /// The cases both apps pass: the bytes of the file after each place, each row and all of it went back.
    #[test]
    fn the_shared_cases() {
        #[derive(Deserialize)]
        struct Case {
            why: String,
            file: String,
            #[serde(default)]
            encoding: Encoding,
            old: String,
            new: String,
            places: Vec<One>,
            whole: Option<String>,
        }
        #[derive(Deserialize)]
        struct One {
            back: String,
            #[serde(default)]
            rows: Vec<String>,
        }
        let cases: Vec<Case> = serde_json::from_str(include_str!("../../../tests/restore-cases.json")).unwrap();
        for Case { why, file, encoding, old, new, places, whole: all } in cases {
            let place = Place::new(&[(&file, &old)]);
            place.list();
            let new = encoding.encode(&new).unwrap();
            place.write(&file, &new);
            let before = place.list();
            let found = place.compare(&file).changes;
            assert_eq!(found.len(), places.len(), "{why}");
            let same = |step: Restored, wanted: &str| {
                assert_eq!(String::from_utf8_lossy(&bytes(&place, &file)), String::from_utf8_lossy(&encoding.encode(wanted).unwrap()), "{why}");
                let document = step.document.unwrap();
                assert_eq!((document.text, document.encoding), (wanted.replace("\r\n", "\n"), encoding), "{why}");
                // What the answer says is what a new look finds.
                let (mut told, asked) = (step.compared.unwrap(), place.compare(&file));
                told.hash = asked.hash.clone();
                assert_eq!(told, asked, "{why}");
                assert_eq!(place.list().is_empty(), told.state == State::Same, "{why}");
                place.undo(step.step).unwrap();
                assert_eq!(bytes(&place, &file), new, "{why}");
                assert_eq!(place.list(), before, "{why}");
                assert_eq!(place.compare(&file).changes, found, "{why}");
            };
            for (spot, One { back, rows }) in found.iter().zip(places) {
                same(place.seen.restore_place(&ask(&place, &file), &spot.change, |_| Ok(())).unwrap(), &back);
                assert_eq!(spot.rows.len(), rows.len(), "{why}");
                for (row, wanted) in spot.rows.iter().zip(rows) {
                    same(place.seen.restore_place(&ask(&place, &file), row, |_| Ok(())).unwrap(), &wanted);
                }
            }
            if let Some(wanted) = all {
                same(whole(&place, &file).unwrap(), &wanted);
            }
            let step = whole(&place, &file).unwrap();
            assert_eq!(place.list(), [""; 0], "{why}");
            assert_eq!(restore::plain(&step.document.unwrap().text), old, "{why}");
        }
    }

    #[test]
    fn what_is_left_is_listed_and_when_all_is_back_nothing() {
        let mut place = Place::new(&[("a.md", "one\n\ntwo\n\nthree\n")]);
        place.list();
        place.write("a.md", "ONE\n\ntwo  \n\nTHREE\n");
        assert_eq!(place.list(), ["a.md changed 2"]);
        let first = back(&place, "a.md", 0).unwrap();
        assert_eq!(place.list(), ["a.md changed 1"]);
        // Blank space at the end of a line is still there, and nothing to go to.
        let second = back(&place, "a.md", 0).unwrap();
        assert_eq!(bytes(&place, "a.md"), b"one\n\ntwo  \n\nthree\n");
        assert_eq!(place.list(), [""; 0]);
        place.restart();
        assert_eq!(place.list(), [""; 0]);
        // Steps are forgotten with the app.
        assert_eq!(place.undo(second.step).unwrap_err().code, "stale");
        assert_eq!(place.undo(first.step).unwrap_err().code, "stale");
    }

    #[test]
    fn steps_go_back_one_by_one_with_seen_among_them_also_after_typing() {
        let place = Place::new(&[("a.md", "one\n\ntwo\n"), ("b.md", "b\n")]);
        place.list();
        place.write("a.md", "ONE\n\nTWO\n");
        place.write("b.md", "B\n");
        let (all, theirs) = (place.list(), bytes(&place, "a.md"));
        let first = back(&place, "a.md", 0).unwrap();
        let some = place.list();
        let seen = place.see("b.md");
        let last = back(&place, "a.md", 0).unwrap();
        assert_eq!(place.list(), [""; 0]);
        // Typed here and taken back again; every save drops the text of the one before.
        for text in ["mine\n", "mine too\n", "one\n\ntwo\n"] {
            let base = place.hash("a.md");
            place.seen.saving(&place.path("a.md"), Based::On(&base), None, || Ok(place.write("a.md", text))).unwrap();
        }
        assert_eq!(place.list(), [""; 0]);
        place.undo(last.step).unwrap();
        assert_eq!(place.list(), ["a.md changed 1"]);
        place.undo(seen).unwrap();
        assert_eq!(place.list(), some);
        place.undo(first.step).unwrap();
        assert_eq!((place.list(), bytes(&place, "a.md")), (all, theirs));
        assert_eq!(place.compare("a.md").old.as_deref(), Some("one\n\ntwo\n"));
    }

    #[test]
    fn a_file_that_went_on_is_not_written() {
        let place = Place::new(&[("a.md", "one\n\ntwo\n"), ("gone.md", "text\n"), ("name.md", "name\n")]);
        place.list();
        place.write("a.md", "ONE\n\nTWO\n");
        let (asked, spot) = (ask(&place, "a.md"), place.changes("a.md")[0]);
        place.write("a.md", "ONE\n\nTWO\n\nmore\n");
        let kept = |_: &str| -> AppResult<()> { panic!("nothing is written") };
        assert_eq!(place.seen.restore_place(&asked, &spot, kept).unwrap_err().code, "conflict");
        assert_eq!(place.seen.restore_file(&asked, &place.inbox, kept, |_| Ok(None)).unwrap_err().code, "conflict");
        // It goes on at the last moment.
        let late = |_: &str| { place.write("a.md", "at the last moment\n"); Ok(()) };
        let changes = place.changes("a.md");
        let err = place.seen.restore_place(&ask(&place, "a.md"), &changes[0], late).unwrap_err();
        assert_eq!((err.code, err.disk.unwrap().unwrap().hash), ("conflict", place.hash("a.md")));
        assert_eq!(bytes(&place, "a.md"), b"at the last moment\n");
        // A place that is not one.
        assert_eq!(place.seen.restore_place(&ask(&place, "a.md"), &Change { start: 0, end: 0, old_start: 0, old_end: 1 }, kept).unwrap_err().code, "conflict");
        // The same of a step that is taken back; afterwards it can be tried again.
        let step = whole(&place, "a.md").unwrap().step;
        place.write("a.md", "theirs, after that\n");
        assert_eq!(place.undo(step).unwrap_err().code, "conflict");
        assert_eq!(bytes(&place, "a.md"), b"theirs, after that\n");
        fs::remove_file(place.path("a.md")).unwrap();
        assert_eq!(place.undo(step).unwrap_err().code, "conflict");
        assert!(!place.path("a.md").exists());
        place.write("a.md", "one\n\ntwo\n");
        place.undo(step).unwrap();
        assert_eq!(bytes(&place, "a.md"), b"at the last moment\n");

        // Gone, and back by the time it is to be made again.
        fs::remove_file(place.path("gone.md")).unwrap();
        place.list();
        let asked = ask(&place, "gone.md");
        place.write("gone.md", "theirs\n");
        assert_eq!(place.seen.restore_file(&asked, &place.inbox, kept, |_| Ok(None)).unwrap_err().code, "conflict");
        fs::remove_file(place.path("gone.md")).unwrap();
        let step = whole(&place, "gone.md").unwrap().step;
        place.write("gone.md", "theirs again\n");
        assert_eq!(place.undo(step).unwrap_err().code, "conflict");
        assert_eq!(bytes(&place, "gone.md"), b"theirs again\n");

        // Another name, and another text.
        fs::rename(place.path("name.md"), place.path("other.md")).unwrap();
        place.list();
        let asked = ask(&place, "other.md");
        place.write("other.md", "went on\n");
        assert_eq!(place.seen.restore_file(&asked, &place.inbox, kept, |_| Ok(None)).unwrap_err().code, "conflict");
        assert_eq!(bytes(&place, "other.md"), b"went on\n");
    }

    /// Another program writes the file the moment the app has, as long as ours. Theirs is to be looked at.
    #[test]
    fn what_comes_right_after_a_restore_is_a_change() {
        for round in 0..40 {
            let place = Place::new(&[("a.md", "one\n")]);
            place.list();
            place.write("a.md", "ONE\n");
            let asked = ask(&place, "a.md");
            let path = place.path("a.md");
            let theirs = place.path("theirs");
            fs::write(&theirs, "two\n").unwrap();
            std::thread::scope(|scope| {
                scope.spawn(|| {
                    let since = std::time::Instant::now();
                    while fs::read(&path).unwrap_or_default() != b"one\n" {
                        assert!(since.elapsed().as_secs() < 10);
                    }
                    // On Windows it can be refused for a moment.
                    while fs::rename(&theirs, &path).is_err() {}
                });
                place.seen.restore_file(&asked, &place.inbox, |_| Ok(()), |_| Ok(None)).unwrap();
            });
            assert_eq!((bytes(&place, "a.md"), place.list()), (b"two\n".to_vec(), vec!["a.md changed 1".to_string()]), "round {round}");
        }
    }

    #[test]
    fn when_the_present_text_cannot_be_kept_nothing_is_written() {
        let place = Place::new(&[("a.md", "one\n")]);
        place.list();
        place.write("a.md", "\u{feff}ONE\r\n");
        let mut kept = String::new();
        let step = place.seen.restore_place(&ask(&place, "a.md"), &place.changes("a.md")[0], |text| { kept = text.into(); Ok(()) }).unwrap().step;
        assert_eq!(kept, "\u{feff}ONE\n");
        place.seen.undo_step(step, &place.inbox, |text| { kept = text.into(); Ok(()) }).unwrap();
        assert_eq!(kept, "\u{feff}one\n");
        let full = |_: &str| Err(AppError::new("io", "full"));
        assert_eq!(place.seen.restore_place(&ask(&place, "a.md"), &place.changes("a.md")[0], full).unwrap_err().code, "io");
        assert_eq!(bytes(&place, "a.md"), "\u{feff}ONE\r\n".as_bytes());
    }

    #[test]
    fn a_file_that_was_deleted_comes_back_as_it_was_stored() {
        let gbk = Encoding::Gbk.encode("第一行说明\r\n第二行\r\n").unwrap();
        let files: Vec<(&str, Vec<u8>)> = vec![
            ("lf.md", b"a\nb\n".to_vec()),
            ("mark.md", "\u{feff}a\r\nb".into()),
            ("gbk.txt", gbk),
            ("wide.txt", Encoding::Utf16Le.encode("a\r\nb\r\n").unwrap()),
            ("mixed.txt", Encoding::Gbk.encode("第一行说明\r\n第二行\n第三行\r\n\n").unwrap()),
            ("empty.md", Vec::new()),
            ("deep/er/x.md", b"x\n".to_vec()),
        ];
        let mut place = Place::new(&[]);
        for (name, content) in &files {
            place.write(name, content);
        }
        place.list();
        place.restart();
        for (name, _) in &files {
            fs::remove_file(place.path(name)).unwrap();
        }
        fs::remove_dir_all(place.path("deep")).unwrap();
        let before = place.list();
        assert_eq!(before.len(), files.len());
        for (name, content) in &files {
            let made = whole(&place, name).unwrap();
            assert_eq!(&bytes(&place, name), content, "{name}");
            assert!(!place.list().iter().any(|line| line.starts_with(name)), "{name}");
            place.undo(made.step).unwrap();
            assert_eq!(place.list(), before);
        }
        assert!(!place.path("deep").exists());
        // The folder stays when something else came into it.
        let made = whole(&place, "deep/er/x.md").unwrap();
        place.write("deep/theirs.md", "t\n");
        place.undo(made.step).unwrap();
        assert!(place.path("deep/theirs.md").exists() && !place.path("deep/er").exists());
    }

    /// Journals of earlier versions do not say how a text with both kinds of line endings was stored.
    #[test]
    fn earlier_journals_still_read() {
        let mut place = Place::new(&[("a.md", "a\r\nb\n"), ("b.md", "b\r\n")]);
        place.list();
        let journal = fs::read_to_string(place.journal()).unwrap();
        let mut found = 0;
        let earlier: Vec<String> = journal
            .lines()
            .map(|line| {
                let mut line: serde_json::Value = serde_json::from_str(line).unwrap();
                found += usize::from(line.get_mut("seen").and_then(|seen| seen.as_object_mut()).and_then(|seen| seen.remove("mixed")).is_some());
                line.to_string() + "\n"
            })
            .collect();
        assert_eq!(found, 1);
        fs::write(place.journal(), earlier.concat()).unwrap();
        place.restart();
        fs::remove_file(place.path("a.md")).unwrap();
        fs::remove_file(place.path("b.md")).unwrap();
        assert_eq!(place.list(), ["a.md deleted", "b.md deleted"]);
        whole(&place, "a.md").unwrap();
        whole(&place, "b.md").unwrap();
        assert_eq!((bytes(&place, "a.md"), bytes(&place, "b.md")), (b"a\nb\n".to_vec(), b"b\r\n".to_vec()));
        assert_eq!(place.list(), [""; 0]);
    }

    #[test]
    fn a_name_goes_back_unless_it_is_taken_and_remarks_go_along() {
        let place = Place::new(&[("docs/a.md", "text\n")]);
        place.list();
        fs::rename(place.path("docs/a.md"), place.path("b.md")).unwrap();
        fs::remove_dir(place.path("docs")).unwrap();
        assert_eq!(place.list(), ["b.md renamed"]);
        let note: crate::place::Place = serde_json::from_value(serde_json::json!({ "start": 0, "end": 1, "quote": "text" })).unwrap();
        place.inbox.begin(&text_of(&place.path("b.md")), "text\n", note).unwrap();
        place.inbox.add("why?").unwrap();
        let files = || place.inbox.files();
        let step = whole(&place, "b.md").unwrap();
        assert_eq!(step.path, Some(text_of(&place.path("docs/a.md"))));
        assert_eq!((place.list(), bytes(&place, "docs/a.md"), files()), (vec![], b"text\n".to_vec(), vec![text_of(&place.path("docs/a.md"))]));
        assert!(!place.path("b.md").exists());
        // The name it had is taken meanwhile.
        place.write("b.md", "theirs\n");
        assert_eq!(place.undo(step.step).unwrap_err().code, "already-exists");
        assert_eq!((bytes(&place, "b.md"), bytes(&place, "docs/a.md")), (b"theirs\n".to_vec(), b"text\n".to_vec()));
        fs::remove_file(place.path("b.md")).unwrap();
        place.undo(step.step).unwrap();
        assert_eq!((place.list(), files()), (vec!["b.md renamed".to_string()], vec![text_of(&place.path("b.md"))]));
        assert!(!place.path("docs").exists());
        place.write("docs/a.md", "taken\n");
        let asked = ask(&place, "b.md");
        assert_eq!(place.seen.restore_file(&asked, &place.inbox, |_| Ok(()), |_| Ok(None)).unwrap_err().code, "already-exists");
        assert_eq!((bytes(&place, "b.md"), bytes(&place, "docs/a.md")), (b"text\n".to_vec(), b"taken\n".to_vec()));
    }

    /// Another program took the old name since the list was shown: the file is a new one now.
    #[test]
    fn what_was_listed_as_renamed_is_not_thrown_away_as_new() {
        let place = Place::new(&[("old.md", "# The same text\n")]);
        place.unlooked();
        fs::rename(place.path("old.md"), place.path("other.md")).unwrap();
        assert_eq!(place.unlooked().files[0].state, State::Renamed);
        place.write("old.md", "taken\n");
        assert_eq!(place.unlooked().files.iter().map(|file| file.state).collect::<Vec<_>>(), [State::Changed, State::New]);
        let restore = |state| place.seen.restore_file(&Asked { state: Some(state), ..ask(&place, "other.md") }, &place.inbox, |_| Ok(()), |_| Ok(None));
        assert_eq!(restore(State::Renamed).unwrap_err().code, "conflict");
        restore(State::New).unwrap();
    }

    #[test]
    fn a_new_file_goes_to_the_bin_or_stays() {
        let place = Place::new(&[("a.md", "a\n")]);
        place.list();
        place.write("new.md", "new\n");
        place.write("new.png", [0x89, b'P', 0, 1]);
        let before = place.list();
        assert_eq!(before, ["new.md new", "new.png new"]);
        assert_eq!(whole(&place, "new.md").unwrap_err().code, "no-trash");
        assert_eq!(place.list(), before);
        let bin = place.dir.path().join("bin");
        fs::create_dir(&bin).unwrap();
        for name in ["new.md", "new.png"] {
            let there = bin.join("$Rabc.md");
            let discard = |path: &Path| {
                fs::write(bin.join("$Iabc.md"), "where it came from").unwrap();
                fs::rename(path, &there).unwrap();
                Ok(Some(there.clone()))
            };
            let step = place.seen.restore_file(&ask(&place, name), &place.inbox, |_| Ok(()), discard).unwrap();
            assert_eq!((step.path, place.list().len()), (None, 1));
            // Something else has that name now.
            place.write(name, "theirs\n");
            assert_eq!(place.undo(step.step).unwrap_err().code, "already-exists");
            fs::remove_file(place.path(name)).unwrap();
            place.undo(step.step).unwrap();
            assert_eq!(place.list(), before);
            assert_eq!(fs::read_dir(&bin).unwrap().count(), 0);
        }
        // The bin was emptied.
        let there = bin.join("gone");
        let step = place.seen.restore_file(&ask(&place, "new.md"), &place.inbox, |_| Ok(()), |path| { fs::remove_file(path).unwrap(); Ok(Some(there)) }).unwrap();
        assert_eq!(place.undo(step.step).unwrap_err().code, "not-in-trash");
    }

    #[test]
    fn a_locked_file_stays_and_so_does_the_step() {
        let place = Place::new(&[("a.md", "one\n")]);
        place.list();
        place.write("a.md", "ONE\n");
        let lock = |on: bool| {
            let mut permissions = fs::metadata(place.path("a.md")).unwrap().permissions();
            permissions.set_readonly(on);
            fs::set_permissions(place.path("a.md"), permissions).unwrap();
        };
        lock(true);
        assert_eq!(back(&place, "a.md", 0).unwrap_err().code, "permission-denied");
        assert_eq!((bytes(&place, "a.md"), place.list().len()), (b"ONE\n".to_vec(), 1));
        lock(false);
        let step = back(&place, "a.md", 0).unwrap().step;
        lock(true);
        assert_eq!(place.undo(step).unwrap_err().code, "permission-denied");
        assert_eq!(bytes(&place, "a.md"), b"one\n");
        lock(false);
        place.undo(step).unwrap();
        assert_eq!(bytes(&place, "a.md"), b"ONE\n");
        // No temporary file is left.
        assert_eq!(fs::read_dir(place.root()).unwrap().count(), 1);
    }

    #[test]
    fn characters_the_file_has_no_room_for_and_files_nothing_is_kept_of() {
        let place = Place::new(&[("a.txt", "第一行说明\n笑脸😀\n"), (".env", "KEY=1\n")]);
        place.list();
        let gbk = Encoding::Gbk.encode("第一行说明\n没有了\n").unwrap();
        place.write("a.txt", &gbk);
        place.write(".env", "KEY=2\n");
        place.list();
        assert_eq!(back(&place, "a.txt", 0).unwrap_err().code, "unencodable");
        assert_eq!(bytes(&place, "a.txt"), gbk);
        assert_eq!(whole(&place, ".env").unwrap_err().code, "not-kept");
        assert_eq!(bytes(&place, ".env"), b"KEY=2\n");
    }

    #[test]
    fn other_folders_with_the_file_follow() {
        let place = Place::new(&[("docs/a.md", "one\n")]);
        let docs = text_of(&place.path("docs"));
        let inner = || place.seen.unlooked(&docs, &super::super::tests::names()).unwrap().files.len();
        place.list();
        assert_eq!(inner(), 0);
        place.write("docs/a.md", "ONE\n");
        assert_eq!((place.list().len(), inner()), (1, 1));
        let step = back(&place, "docs/a.md", 0).unwrap().step;
        assert_eq!((place.list().len(), inner()), (0, 0));
        place.undo(step).unwrap();
        assert_eq!((place.list().len(), inner()), (1, 1));
        // Seen in the outer folder, taken back in the inner one: what the app did is new in neither.
        let asked = Looked { path: text_of(&place.path("docs/a.md")), hash: Some(place.hash("docs/a.md")), text: None };
        place.seen.see(vec![asked]).unwrap();
        assert_eq!((place.list().len(), inner()), (0, 0));
    }

    #[test]
    #[ignore = "a measurement: cargo test --release -- --ignored --nocapture restore_speed"]
    fn restore_speed() {
        let line = |i: usize| format!("Line {i} of a long text that has some words in it, as they have, and goes on for a while.\n\n");
        let row = |i: usize| format!("r{i},1,{}some\n", "cell text,".repeat(9));
        measure("a.md", (0..11_000).map(line), 22);
        measure("a.csv", (0..10_000).map(row), 20);
    }

    fn measure(name: &str, parts: impl Iterator<Item = String>, every: usize) {
        let parts: Vec<String> = parts.collect();
        let new: String = parts.iter().enumerate().map(|(i, part)| if i % every == 0 { part.replace("some", "many") } else { part.clone() }).collect();
        let place = Place::new(&[(name, &parts.concat())]);
        place.list();
        place.write(name, &new);
        place.list();
        let (mut there, mut back) = (Vec::new(), Vec::new());
        for i in 0..60 {
            let (asked, spot) = (ask(&place, name), place.changes(name)[i * 7 % 400]);
            let start = std::time::Instant::now();
            let restored = place.seen.restore_place(&asked, &spot, |_| Ok(())).unwrap();
            there.push(start.elapsed().as_secs_f64() * 1000.0);
            if i % 2 == 0 {
                let start = std::time::Instant::now();
                place.seen.undo_step(restored.step, &place.inbox, |_| Ok(())).unwrap();
                back.push(start.elapsed().as_secs_f64() * 1000.0);
            }
        }
        for (what, times) in [("restored", &mut there), ("taken back", &mut back)] {
            times.sort_by(f64::total_cmp);
            println!("{name}, {} bytes, {} places, {what}: median {:.1} ms, 95 % {:.1} ms", new.len(), parts.len() / every, times[times.len() / 2], times[times.len() * 95 / 100]);
        }
    }
}

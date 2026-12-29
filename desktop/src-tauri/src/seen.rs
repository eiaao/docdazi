//! What the user saw last of the files in a working folder, so that what other programs change
//! shows until it was looked at. It needs no Git and stays on this computer.
//!
//! The first time a folder is opened its files are taken as seen. What is typed and saved here
//! counts as seen too, unless the file already has changes that were not looked at: then both show
//! until "seen" is said. Files that may hold keys are known by a fingerprint only; so are pictures,
//! large files, and whatever comes after the folder's share of the disk is used up.
//!
//! On disk, one folder each under `seen/`: `journal`, a line of JSON for every step, and the texts,
//! many in one `pack` (the first look, and whatever is taken in bulk) or one in a file of its own.
//! Texts are written before the line that names them, so a crash in between loses nothing: a line
//! that was cut off is dropped and the step before it stands.

use crate::compare::{self, Change};
use crate::disk::{self, atomic_replace, MAX_TEXT};
use crate::encoding::{self, Encoding};
use crate::error::{AppError, AppResult};
use crate::folder::{self, Names};
use crate::pathkey;
use crate::place::separator_of;
use crate::restore;
use serde::{Deserialize, Serialize};
use std::cmp::Ordering as Order;
use std::collections::{HashMap, HashSet};
use std::fs::{self, File, FileType, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{SystemTime, UNIX_EPOCH};

/// The largest file whose text is kept, and the most kept for one folder.
const FILE_LIMIT: u64 = 1 << 20;
const FOLDER_LIMIT: u64 = 100 << 20;
/// Larger files are not read at all: their size and time stand for them.
const READ_LIMIT: u64 = 20 << 20;
/// The first look is written down in steps of this many files or bytes.
const BATCH: usize = 256;
const BATCH_BYTES: usize = 8 << 20;

mod steps;
pub use steps::{Asked, Restored, Undone};

/// Why there is no earlier text to show.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Why {
    Secret,
    Large,
    /// The folder's share is used up.
    Full,
    /// Not text.
    Binary,
    /// It could not be read.
    Unread,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Kept {
    Pack { at: u64, len: u64 },
    File { name: String, len: u64 },
}

impl Kept {
    fn len(&self) -> u64 {
        match self {
            Kept::Pack { len, .. } | Kept::File { len, .. } => *len,
        }
    }
}

/// A file as it was seen last.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Entry {
    /// From the folder, with `/`.
    path: String,
    size: u64,
    /// Nanoseconds since 1970; 0 when it was seen after the file had gone on already.
    mtime: u64,
    /// Of the bytes; none for a file too large to read.
    hash: Option<String>,
    /// Of the text, whatever its encoding and line endings.
    text: Option<String>,
    kept: Option<Kept>,
    why: Option<Why>,
    /// How it was stored, when its line endings were not all the same. Otherwise `hash` tells (restore.rs).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    mixed: Option<Mixed>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Mixed {
    encoding: Encoding,
    /// It began with a byte order mark; one of UTF-16 always does.
    mark: bool,
    /// How many lines ended with `\n`, then with `\r\n`, and so on.
    runs: Vec<u32>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Line {
    /// Always the first: the folder, and the file with the texts taken in bulk.
    Folder { path: String, pack: String },
    Seen(Entry),
    /// The file is not known, or no longer.
    Gone(String),
    /// Every file was looked at once: one that is not known is new.
    Complete,
    /// Git's HEAD when nothing was left to look at.
    Head(Option<String>),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum State {
    Same,
    Changed,
    New,
    Deleted,
    /// The same file under another name.
    Renamed,
    /// Not in the folder, or not looked at yet.
    Unknown,
}

/// A file with something that was not looked at.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Unseen {
    pub path: String,
    pub state: State,
    /// Its earlier path, when it was renamed.
    pub from: Option<String>,
    /// How many places changed; none when that cannot be told.
    pub count: Option<usize>,
    pub why: Option<Why>,
    /// The file as it is now; none when it is gone.
    pub hash: Option<String>,
}

#[derive(Debug, Default, Serialize)]
pub struct Unlooked {
    pub files: Vec<Unseen>,
    /// Another branch was checked out since everything was seen.
    pub switched: bool,
    /// Something that went wrong since the last answer, told once.
    pub trouble: Option<Trouble>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Trouble {
    /// `damaged`: what was kept cannot be read and was put aside. `unwritten`: something seen was not written down.
    /// `secret`: the text of a file with keys, kept earlier, could not be deleted.
    pub code: &'static str,
    pub message: String,
}

/// A place, and the rows of a table it is made of when each of them can go back alone.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Spot {
    #[serde(flatten)]
    pub change: Change,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub rows: Vec<Change>,
}

/// One open document against what was seen.
#[derive(Debug, PartialEq, Serialize)]
pub struct Compared {
    pub state: State,
    pub from: Option<String>,
    pub why: Option<Why>,
    /// Of what was compared; hand it back to `see`.
    pub hash: Option<String>,
    /// The text seen last, when it is kept and differs.
    pub old: Option<String>,
    pub changes: Vec<Spot>,
    pub rewritten: bool,
    /// The file is no longer the one that was asked about: ask again once it was read again.
    pub moved: bool,
}

impl Compared {
    fn plain(state: State, hash: Option<String>) -> Self {
        Compared { state, from: None, why: None, hash, old: None, changes: Vec::new(), rewritten: false, moved: false }
    }

    /// `now` in place of `old`, in the file `path`.
    fn of(path: &Path, hash: String, old: String, now: &str) -> Self {
        let (found, edges) = compare::with_edges(&old, now);
        let rows = restore::rows(&old, now, &found.changes, &edges, separator_of(&path.to_string_lossy()));
        let changes = found.changes.into_iter().zip(rows).map(|(change, rows)| Spot { change, rows }).collect();
        Compared { old: Some(old), changes, rewritten: found.rewritten, ..Compared::plain(State::Changed, Some(hash)) }
    }
}

/// What the user looked at: a file, and which state of it.
#[derive(Debug, Deserialize)]
pub struct Looked {
    pub path: String,
    /// None: that it is gone.
    pub hash: Option<String>,
    /// Its text, for when the file went on since.
    pub text: Option<String>,
}

/// Whose text a save writes.
pub enum Based<'a> {
    /// The document was read, or saved last, with this hash.
    On(&'a str),
    /// All of it was made here.
    Own,
}

/// A file as it is on disk.
struct Look {
    size: u64,
    mtime: u64,
    hash: Option<String>,
    text: Option<String>,
    mixed: Option<Mixed>,
}

fn time_of(meta: &fs::Metadata) -> io::Result<u64> {
    Ok(meta.modified()?.duration_since(UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(1))
}

fn look(path: &Path) -> io::Result<Look> {
    disk::reading(path, |file| look_into(file, path))
}

fn look_into(mut file: File, path: &Path) -> io::Result<Look> {
    let meta = file.metadata()?;
    let (size, mtime) = (meta.len(), time_of(&meta)?);
    if size > READ_LIMIT {
        return Ok(Look { size, mtime, hash: None, text: None, mixed: None });
    }
    let mut bytes = Vec::with_capacity(size as usize);
    file.read_to_end(&mut bytes)?;
    Ok(read_as(path, &bytes, mtime))
}

/// A file with these bytes.
fn read_as(path: &Path, bytes: &[u8], mtime: u64) -> Look {
    let size = bytes.len() as u64;
    let text = (bytes.len() as u64 <= MAX_TEXT && !disk::is_viewed(path)).then(|| encoding::decode(bytes)).flatten();
    let mixed = text.as_ref().and_then(|(text, encoding)| Some(Mixed { encoding: *encoding, mark: text.starts_with('\u{feff}'), runs: restore::runs(text)? }));
    Look { size, mtime, hash: Some(disk::hash(bytes)), text: text.map(|(text, _)| restore::plain(&text)), mixed }
}

/// A file these bytes were just written to by the app: not what another program put there since.
fn wrote(path: &Path, bytes: &[u8]) -> Look {
    match look(path) {
        Ok(now) if now.hash.as_ref() == Some(&disk::hash(bytes)) => now,
        _ => read_as(path, bytes, 0),
    }
}

impl Look {
    fn times(&self) -> String {
        format!("{}-{}", self.size, self.mtime)
    }

    /// What names this state of the file.
    fn name(&self) -> String {
        self.hash.clone().unwrap_or_else(|| self.times())
    }

    /// Pictures and the like are read under their size and time (disk.rs).
    fn is(&self, name: &str) -> bool {
        self.hash.as_deref() == Some(name) || self.times() == name
    }
}

impl Entry {
    /// Whether there is nothing new to see in the file: other line endings and another encoding are not.
    fn same(&self, now: &Look) -> bool {
        match (&self.hash, &now.hash) {
            (Some(a), Some(b)) if a == b => true,
            (Some(_), Some(_)) => self.text.is_some() && self.text == now.text.as_deref().map(|t| disk::hash(t.as_bytes())),
            _ => self.size == now.size && self.mtime == now.mtime,
        }
    }
}

impl Entry {
    /// The same text, stored as it is now.
    fn under(self, now: &Look) -> Entry {
        let mixed = now.mixed.clone().filter(|_| self.why.is_none());
        Entry { size: now.size, mtime: now.mtime, hash: now.hash.clone(), mixed, ..self }
    }
}

/// Names of files that hold passwords and keys: of these nothing is kept but a fingerprint.
pub fn is_secret(path: &str) -> bool {
    let name = path.rsplit('/').next().unwrap_or(path).to_lowercase();
    let starts = [".env", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"];
    let ends = [".pem", ".key", ".ppk", ".p12", ".pfx", ".jks", ".keystore"];
    let whole = [".npmrc", ".pypirc", ".netrc", "_netrc", ".pgpass", ".htpasswd"];
    starts.iter().any(|s| name.starts_with(s)) || ends.iter().any(|e| name.ends_with(e)) || whole.contains(&name.as_str()) || name.contains("credential") || name.contains("secret")
}

/// Logs grow all the time, and folders whose name starts with a dot are not on the tree.
fn is_watched(path: &str, generated: &[String]) -> bool {
    let mut parts = path.split('/').rev();
    let name = parts.next().unwrap_or_default();
    !disk::is_log(Path::new(name)) && !parts.any(|folder| folder.starts_with('.') || generated.iter().any(|g| g == folder))
}

fn key_of(path: &str) -> String {
    if cfg!(windows) { path.to_lowercase() } else { path.to_string() }
}

/// `path` from `root`, with `/`.
fn inside(root: &Path, path: &Path) -> Option<String> {
    let (root, path) = (root.to_string_lossy().replace('\\', "/"), path.to_string_lossy().replace('\\', "/"));
    let root = root.trim_end_matches('/');
    let start = path.get(..root.len()).filter(|start| key_of(start) == key_of(root))?;
    path[start.len()..].strip_prefix('/').map(str::to_string)
}

/// The branch, or the commit when none is checked out. None outside a repository.
fn head_of(folder: &Path) -> Option<String> {
    let git = folder.ancestors().map(|dir| dir.join(".git")).find(|git| git.exists())?;
    let records = if git.is_file() {
        let link = fs::read_to_string(&git).ok()?;
        git.parent()?.join(link.strip_prefix("gitdir:")?.trim())
    } else {
        git
    };
    Some(fs::read_to_string(records.join("HEAD")).ok()?.trim().to_string())
}

#[derive(Clone, Copy)]
struct Limits {
    file: u64,
    folder: u64,
}

struct Book {
    dir: PathBuf,
    pack: String,
    files: HashMap<String, Entry>,
    complete: bool,
    head: Option<String>,
    /// How long the journal is up to its last whole line.
    length: u64,
    kept: u64,
    /// What was found of files that changed, while they and what was seen of them stay as they are.
    found: HashMap<String, (u64, u64, Unseen)>,
    /// New name → the name it was seen under.
    renamed: HashMap<String, String>,
    trouble: Option<Trouble>,
    limits: Limits,
    /// Cleared: nothing is written any more.
    closed: bool,
}

/// What a step writes: the entry, and the text to keep with it.
type Step = (String, Option<(Entry, Option<String>)>);

const JOURNAL: &str = "journal";

fn append(path: &Path, from: Option<u64>, bytes: &[u8]) -> io::Result<u64> {
    let mut file = OpenOptions::new().create(true).truncate(false).write(true).open(path)?;
    let at = match from {
        // After a write that failed half way there may be more than was counted.
        Some(length) => {
            file.set_len(length)?;
            length
        }
        None => file.metadata()?.len(),
    };
    file.seek(SeekFrom::Start(at))?;
    file.write_all(bytes)?;
    file.sync_data()?;
    Ok(at)
}

fn lines_of(lines: &[Line]) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    for line in lines {
        serde_json::to_writer(&mut bytes, line)?;
        bytes.push(b'\n');
    }
    Ok(bytes)
}

/// The folder a journal is about.
fn folder_in(dir: &Path) -> Option<PathBuf> {
    let mut start = String::new();
    io::BufRead::read_line(&mut io::BufReader::new(File::open(dir.join(JOURNAL)).ok()?), &mut start).ok()?;
    match serde_json::from_str(&start).ok()? {
        Line::Folder { path, .. } => Some(PathBuf::from(path)),
        _ => None,
    }
}

impl Book {
    fn create(dir: &Path, root: &Path, limits: Limits) -> io::Result<Book> {
        fs::create_dir_all(dir)?;
        let pack = "pack-1".to_string();
        let bytes = lines_of(&[Line::Folder { path: root.to_string_lossy().into_owned(), pack: pack.clone() }])?;
        atomic_replace(&dir.join(JOURNAL), &bytes[..], || Ok(()))?;
        Ok(Book {
            dir: dir.to_path_buf(),
            pack,
            files: HashMap::new(),
            complete: false,
            head: None,
            length: bytes.len() as u64,
            kept: 0,
            found: HashMap::new(),
            renamed: HashMap::new(),
            trouble: None,
            limits,
            closed: false,
        })
    }

    /// Reads what is there. A journal that does not read is put aside whole, and said to be.
    fn open(dir: &Path, root: &Path, limits: Limits) -> io::Result<Book> {
        let bytes = match fs::read(dir.join(JOURNAL)) {
            Ok(bytes) => bytes,
            Err(err) if err.kind() == io::ErrorKind::NotFound => return Book::create(dir, root, limits),
            Err(err) => return Err(err),
        };
        // A last line without its end was cut off by a crash.
        let whole = bytes.iter().rposition(|&b| b == b'\n').map_or(0, |at| at + 1);
        let lines: Result<Vec<Line>, _> = bytes[..whole].split(|&b| b == b'\n').filter(|line| !line.is_empty()).map(serde_json::from_slice).collect();
        let mut lines = match lines {
            Ok(lines) if matches!(lines.first(), Some(Line::Folder { .. })) => lines.into_iter(),
            _ => {
                let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis();
                let aside = dir.with_extension(format!("damaged-{now}"));
                fs::rename(dir, &aside)?;
                let mut book = Book::create(dir, root, limits)?;
                book.trouble = Some(Trouble { code: "damaged", message: aside.display().to_string() });
                return Ok(book);
            }
        };
        let Some(Line::Folder { pack, .. }) = lines.next() else { unreachable!("looked at above") };
        let mut book = Book {
            dir: dir.to_path_buf(),
            pack,
            files: HashMap::new(),
            complete: false,
            head: None,
            length: whole as u64,
            kept: 0,
            found: HashMap::new(),
            renamed: HashMap::new(),
            trouble: None,
            limits,
            closed: false,
        };
        let steps = lines.len();
        // Kept before its name counted as secret, be it only in what the journal tells of earlier.
        let mut secret = false;
        for line in lines {
            match line {
                Line::Folder { .. } => {}
                Line::Seen(mut entry) => {
                    if is_secret(&entry.path) && entry.kept.take().is_some() {
                        entry.why = Some(Why::Secret);
                        secret = true;
                    }
                    book.files.insert(key_of(&entry.path), entry);
                }
                Line::Gone(path) => drop(book.files.remove(&key_of(&path))),
                Line::Complete => book.complete = true,
                Line::Head(head) => book.head = head,
            }
        }
        book.kept = book.files.values().filter_map(|e| e.kept.as_ref()).map(Kept::len).sum();
        if let Err(err) = book.tidy(root, steps, secret) {
            // Only room is lost; what is there still reads.
            eprintln!("DocDazi: {}: {err}", dir.display());
            if secret {
                book.trouble = Some(Trouble { code: "secret", message: err.to_string() });
            }
        }
        Ok(book)
    }

    /// Drops texts nothing names any more, and writes the journal anew when most of it is history.
    /// `all`: whatever it takes, so that none of them stays.
    fn tidy(&mut self, root: &Path, steps: usize, all: bool) -> io::Result<()> {
        let packed: u64 = self.files.values().filter_map(|e| match e.kept { Some(Kept::Pack { len, .. }) => Some(len), _ => None }).sum();
        let size = fs::metadata(self.dir.join(&self.pack)).map(|m| m.len()).unwrap_or(0);
        let waste = size > 2 * packed + (10 << 20) || (all && size > 0);
        if waste || all || steps > 2 * self.files.len() + 1000 {
            let mut files = self.files.clone();
            let mut pack = self.pack.clone();
            if waste {
                let number: u32 = pack.trim_start_matches("pack-").parse().unwrap_or(1);
                pack = format!("pack-{}", number + 1);
                let _ = fs::remove_file(self.dir.join(&pack));
                let mut from = File::open(self.dir.join(&self.pack))?;
                let mut to = File::create(self.dir.join(&pack))?;
                let mut end = 0;
                for entry in files.values_mut() {
                    let Some(Kept::Pack { at, len }) = &mut entry.kept else { continue };
                    from.seek(SeekFrom::Start(*at))?;
                    *len = io::copy(&mut (&mut from).take(*len), &mut to)?;
                    *at = end;
                    end += *len;
                }
                to.sync_data()?;
            }
            let mut lines = vec![Line::Folder { path: root.to_string_lossy().into_owned(), pack: pack.clone() }, Line::Head(self.head.clone())];
            lines.extend(self.complete.then_some(Line::Complete));
            lines.extend(files.values().cloned().map(Line::Seen));
            let bytes = lines_of(&lines)?;
            atomic_replace(&self.dir.join(JOURNAL), &bytes[..], || Ok(()))?;
            (self.files, self.pack, self.length) = (files, pack, bytes.len() as u64);
        }
        let named: HashSet<&str> = self.files.values().filter_map(|e| match &e.kept { Some(Kept::File { name, .. }) => Some(name.as_str()), _ => None }).chain([JOURNAL, self.pack.as_str()]).collect();
        for entry in fs::read_dir(&self.dir)? {
            let entry = entry?;
            if !named.contains(entry.file_name().to_string_lossy().as_ref()) {
                fs::remove_file(entry.path())?;
            }
        }
        Ok(())
    }

    /// The entry for a file as it was found. Its text is kept unless there is a reason not to.
    fn entry(&self, path: &str, now: &Look) -> (Entry, Option<String>) {
        let why = if is_secret(path) {
            Some(Why::Secret)
        } else {
            match &now.text {
                _ if now.size > self.limits.file => Some(Why::Large),
                None => Some(Why::Binary),
                Some(_) => None,
            }
        };
        let entry = Entry { path: path.to_string(), size: now.size, mtime: now.mtime, hash: now.hash.clone(), text: now.text.as_deref().map(|t| disk::hash(t.as_bytes())), kept: None, mixed: now.mixed.clone().filter(|_| why.is_none()), why };
        (entry, now.text.clone().filter(|_| why.is_none()))
    }

    /// Writes steps down, texts first. Nothing is taken as seen unless all of it is on disk.
    fn write(&mut self, steps: Vec<Step>, more: Vec<Line>) -> io::Result<()> {
        if self.closed {
            return Ok(());
        }
        let single = steps.len() == 1;
        let mut texts = Vec::new();
        let mut placed: Vec<(String, Option<Entry>)> = Vec::new();
        let mut kept = self.kept;
        for (key, step) in steps {
            kept -= self.files.get(&key).and_then(|e| e.kept.as_ref()).map_or(0, Kept::len);
            let Some((mut entry, text)) = step else {
                placed.push((key, None));
                continue;
            };
            if let Some(text) = text {
                let len = text.len() as u64;
                if kept + len > self.limits.folder {
                    entry.why = Some(Why::Full);
                    placed.push((key, Some(entry)));
                    continue;
                }
                kept += len;
                entry.kept = Some(if single {
                    let name = format!("{}-{}", disk::hash(key.as_bytes()), uuid::Uuid::new_v4().simple());
                    atomic_replace(&self.dir.join(&name), text.as_bytes(), || Ok(()))?;
                    Kept::File { name, len }
                } else {
                    let at = texts.len() as u64;
                    texts.extend_from_slice(text.as_bytes());
                    Kept::Pack { at, len }
                });
            }
            placed.push((key, Some(entry)));
        }
        if !texts.is_empty() {
            let start = append(&self.dir.join(&self.pack), None, &texts)?;
            for (_, entry) in &mut placed {
                if let Some(Entry { kept: Some(Kept::Pack { at, .. }), .. }) = entry {
                    *at += start;
                }
            }
        }
        self.commit(placed, more)
    }

    /// Writes entries whose texts are on disk already.
    fn commit(&mut self, placed: Vec<(String, Option<Entry>)>, more: Vec<Line>) -> io::Result<()> {
        if self.closed {
            return Ok(());
        }
        let mut lines: Vec<Line> = placed
            .iter()
            .map(|(key, entry)| match entry {
                Some(entry) => Line::Seen(entry.clone()),
                None => Line::Gone(self.files.get(key).map_or_else(|| key.clone(), |e| e.path.clone())),
            })
            .collect();
        lines.extend(more);
        let bytes = lines_of(&lines)?;
        append(&self.dir.join(JOURNAL), Some(self.length), &bytes)?;
        self.length += bytes.len() as u64;
        for line in lines {
            match line {
                Line::Complete => self.complete = true,
                Line::Head(head) => self.head = head,
                _ => {}
            }
        }
        for (key, entry) in placed {
            self.found.remove(&key);
            self.kept += entry.as_ref().and_then(|e| e.kept.as_ref()).map_or(0, Kept::len);
            let before = match entry {
                Some(entry) => self.files.insert(key, entry),
                None => self.files.remove(&key),
            };
            self.kept -= before.as_ref().and_then(|e| e.kept.as_ref()).map_or(0, Kept::len);
        }
        Ok(())
    }

    /// The text kept with an entry; none when it is not what was written.
    fn text(&self, entry: &Entry) -> io::Result<Option<String>> {
        let bytes = match &entry.kept {
            None => return Ok(None),
            Some(kept) if kept.len() == 0 => Vec::new(),
            Some(Kept::File { name, .. }) => fs::read(self.dir.join(name))?,
            Some(Kept::Pack { at, len }) => {
                let mut file = File::open(self.dir.join(&self.pack))?;
                file.seek(SeekFrom::Start(*at))?;
                let mut bytes = Vec::with_capacity(*len as usize);
                file.take(*len).read_to_end(&mut bytes)?;
                bytes
            }
        };
        if Some(disk::hash(&bytes)) != entry.text {
            return Err(io::Error::new(io::ErrorKind::InvalidData, format!("{}: the text kept of it is damaged", entry.path)));
        }
        String::from_utf8(bytes).map(Some).map_err(io::Error::other)
    }
}

struct Store {
    root: PathBuf,
    book: Mutex<Book>,
    /// One look at the whole folder at a time.
    looking: Mutex<()>,
}

/// A file found in the folder.
struct Found {
    path: String,
    size: u64,
    mtime: u64,
    full: PathBuf,
}

/// Every file that is watched. Folders that cannot be read are named in `unread`: nothing is known of what is in them.
/// `reads`: whether one is read here at all.
fn walk(dir: &Path, at: &str, generated: &[String], reads: &impl Fn(&Found, FileType) -> bool, out: &mut Vec<Found>, unread: &mut Vec<String>) -> io::Result<()> {
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        let name = entry.file_name().to_string_lossy().into_owned();
        let path = format!("{at}{name}");
        let kind = entry.file_type()?;
        if kind.is_dir() {
            if name.starts_with('.') || generated.contains(&name) {
                continue;
            }
            let inside = format!("{path}/");
            if let Err(err) = walk(&entry.path(), &inside, generated, reads, out, unread) {
                eprintln!("DocDazi: {}: {err}", entry.path().display());
                unread.push(inside);
            }
            continue;
        }
        if !kind.is_file() || disk::is_log(Path::new(&name)) {
            continue;
        }
        // Gone meanwhile, or it cannot be asked: the next look tells.
        let Ok(meta) = entry.metadata() else {
            unread.push(path);
            continue;
        };
        let file = Found { path, size: meta.len(), mtime: time_of(&meta)?, full: entry.path() };
        if reads(&file, kind) {
            out.push(file);
        }
    }
    Ok(())
}

/// The order of the tree: folders first, numbers in names by their value.
fn tree_order(a: &str, b: &str) -> Order {
    let (mut x, mut y) = (a.split('/').peekable(), b.split('/').peekable());
    loop {
        match (x.next(), y.next()) {
            (Some(p), Some(q)) => {
                let folders = y.peek().is_some().cmp(&x.peek().is_some());
                let order = folders.then_with(|| folder::natural(p, q)).then_with(|| p.cmp(q));
                if order != Order::Equal {
                    return order;
                }
            }
            (p, q) => return p.cmp(&q),
        }
    }
}

const STRIPES: usize = 64;

pub struct Seen {
    dir: PathBuf,
    on: AtomicBool,
    limits: Limits,
    stores: Mutex<HashMap<String, Arc<Store>>>,
    /// The folders something is kept of, whether open or not; read once.
    known: Mutex<Option<Vec<PathBuf>>>,
    /// A save and a look at the same file take turns.
    stripes: Vec<Mutex<()>>,
    /// What can be taken back.
    steps: Mutex<steps::Steps>,
    /// Files that are not read here, and their size and time when that was found.
    others: Mutex<HashMap<PathBuf, (u64, u64)>>,
}

impl Seen {
    pub fn open(dir: &Path, on: bool) -> Self {
        Self::with(dir, on, Limits { file: FILE_LIMIT, folder: FOLDER_LIMIT })
    }

    fn with(dir: &Path, on: bool, limits: Limits) -> Self {
        Seen {
            dir: dir.join("seen"),
            on: AtomicBool::new(on),
            limits,
            stores: Mutex::default(),
            known: Mutex::default(),
            stripes: (0..STRIPES).map(|_| Mutex::default()).collect(),
            steps: Mutex::default(),
            others: Mutex::default(),
        }
    }

    pub fn is_on(&self) -> bool {
        self.on.load(Ordering::Relaxed)
    }

    /// While it is off nothing is noted. Switched on again it goes on from what was seen before: what
    /// changed meanwhile shows, also what was saved here, since nobody noted that.
    pub fn switch(&self, on: bool) {
        self.on.store(on, Ordering::Relaxed);
    }

    fn stripe(&self, path: &Path) -> MutexGuard<'_, ()> {
        let key = xxhash_rust::xxh3::xxh3_64(key_of(&path.to_string_lossy()).as_bytes());
        self.stripes[key as usize % STRIPES].lock().expect("seen stripe")
    }

    fn store(&self, root: &Path) -> AppResult<Arc<Store>> {
        let key = key_of(&root.to_string_lossy());
        let mut stores = self.stores.lock().expect("seen folders");
        if let Some(store) = stores.get(&key) {
            return Ok(store.clone());
        }
        let dir = self.dir.join(format!("{:032x}", xxhash_rust::xxh3::xxh3_128(key.as_bytes())));
        let book = Book::open(&dir, root, self.limits).map_err(|e| AppError::io_at(e, dir.display()))?;
        let store = Arc::new(Store { root: root.to_path_buf(), book: Mutex::new(book), looking: Mutex::default() });
        stores.insert(key, store.clone());
        self.roots()?.as_mut().expect("read").push(root.to_path_buf());
        Ok(store)
    }

    fn roots(&self) -> AppResult<MutexGuard<'_, Option<Vec<PathBuf>>>> {
        let mut known = self.known.lock().expect("seen roots");
        if known.is_none() {
            *known = Some(match fs::read_dir(&self.dir) {
                Ok(entries) => entries.filter_map(|entry| folder_in(&entry.ok()?.path())).collect(),
                Err(err) if err.kind() == io::ErrorKind::NotFound => Vec::new(),
                Err(err) => return Err(AppError::io_at(err, self.dir.display())),
            });
        }
        Ok(known)
    }

    /// The folders with this file in them, and its path in each.
    fn around(&self, path: &Path) -> AppResult<Vec<(Arc<Store>, String)>> {
        let mut roots: Vec<PathBuf> = self.roots()?.iter().flatten().filter(|root| inside(root, path).is_some()).cloned().collect();
        roots.sort();
        roots.dedup();
        roots.iter().map(|root| Ok((self.store(root)?, inside(root, path).expect("filtered above")))).filter(|found| found.as_ref().map_or(true, |(_, inner)| is_watched(inner, &[]))).collect()
    }

    /// Every file with something not looked at yet. The first time, all there is counts as seen.
    pub fn unlooked(&self, root: &str, names: &Names) -> AppResult<Unlooked> {
        if !self.is_on() {
            return Ok(Unlooked::default());
        }
        let root = pathkey::normalize(root)?;
        let store = self.store(&root)?;
        let _one = store.looking.lock().expect("seen look");
        let (known, complete, renamed_before) = {
            let book = store.book.lock().expect("seen book");
            (book.files.clone(), book.complete, book.renamed.clone())
        };
        let mut found = Vec::new();
        let mut unread = Vec::new();
        // One whose name says nothing is looked into; one that is not text, only once.
        let reads = |file: &Found, kind| {
            if known.contains_key(&key_of(&file.path)) {
                return true;
            }
            let is = (file.size, file.mtime);
            if self.others.lock().expect("seen others").get(&file.full) == Some(&is) {
                return false;
            }
            let read = folder::is_read_here(&file.full, &file.full.file_name().unwrap_or_default().to_string_lossy(), kind, names);
            if !read {
                self.others.lock().expect("seen others").insert(file.full.clone(), is);
            }
            read
        };
        walk(&root, "", &names.generated, &reads, &mut found, &mut unread).map_err(|e| AppError::io_at(e, root.display()))?;
        let book = || store.book.lock().expect("seen book");
        let at = |e| AppError::io_at(e, "seen");

        let mut files = Vec::new();
        let mut same = Vec::new();
        let mut first: Vec<(Step, usize)> = Vec::new();
        let there: HashSet<String> = found.iter().map(|f| key_of(&f.path)).collect();
        for file in &found {
            let key = key_of(&file.path);
            if let Some(entry) = known.get(&key) {
                if entry.size == file.size && entry.mtime == file.mtime {
                    continue;
                }
            }
            if let Some((_, _, unseen)) = book().found.get(&key).filter(|(size, mtime, _)| (*size, *mtime) == (file.size, file.mtime)) {
                files.push(unseen.clone());
                continue;
            }
            // A save here is written and taken as seen before this reads on.
            let _turn = self.stripe(&file.full);
            let entry = book().files.get(&key).cloned();
            let now = match look(&file.full) {
                Ok(now) => now,
                Err(err) if err.kind() == io::ErrorKind::NotFound => continue,
                Err(err) => {
                    eprintln!("DocDazi: {}: {err}", file.full.display());
                    let now = Look { size: file.size, mtime: file.mtime, hash: None, text: None, mixed: None };
                    if entry.is_none() && !complete {
                        let (entry, _) = book().entry(&file.path, &now);
                        first.push(((key, Some((Entry { why: Some(Why::Unread), ..entry }, None))), 0));
                    } else {
                        let state = if entry.is_some() { State::Changed } else { State::New };
                        files.push(Unseen { path: full_text(file), state, from: None, count: None, why: Some(Why::Unread), hash: Some(now.name()) });
                    }
                    continue;
                }
            };
            match entry {
                None if !complete => {
                    let step = book().entry(&file.path, &now);
                    let len = step.1.as_ref().map_or(0, String::len);
                    first.push(((key, Some(step)), len));
                    if first.len() >= BATCH || first.iter().map(|(_, len)| len).sum::<usize>() >= BATCH_BYTES {
                        drop(_turn);
                        first_look(&mut book(), &mut first).map_err(at)?;
                    }
                }
                Some(entry) if entry.same(&now) => same.push((key, entry.under(&now))),
                entry => {
                    let mut book = book();
                    let unseen = self.unseen(&mut book, entry.as_ref(), full_text(file), &now);
                    book.found.insert(key, (file.size, file.mtime, unseen.clone()));
                    files.push(unseen);
                }
            }
        }
        first_look(&mut book(), &mut first).map_err(at)?;

        // Written again as it was, or with other line endings: from now on its new time tells that nothing changed.
        if !same.is_empty() {
            let mut book = book();
            let fresh: Vec<_> = same.into_iter().filter(|(key, entry)| book.files.get(key).is_some_and(|e| e.text == entry.text)).map(|(key, entry)| (key, Some(entry))).collect();
            book.commit(fresh, Vec::new()).map_err(at)?;
        }

        let mut gone: Vec<Unseen> = Vec::new();
        for (key, entry) in &known {
            if there.contains(key) || unread.iter().any(|path| key.starts_with(&key_of(path))) || !is_watched(&entry.path, &names.generated) {
                continue;
            }
            let full = root.join(&entry.path);
            match fs::symlink_metadata(&full) {
                Err(err) if err.kind() == io::ErrorKind::NotFound => {}
                // There after all, or behind a door that is closed now.
                _ => continue,
            }
            if !book().files.contains_key(key) {
                continue;
            }
            gone.push(Unseen { path: pathkey::normalize(&full.to_string_lossy())?.to_string_lossy().into_owned(), state: State::Deleted, from: None, count: None, why: entry.why, hash: None });
        }
        let renamed = pair(&root, &known, &mut files, &mut gone);
        files.append(&mut gone);
        files.sort_by(|a, b| tree_order(&a.path.replace('\\', "/"), &b.path.replace('\\', "/")));

        let head = head_of(&root);
        let mut book = book();
        if renamed != renamed_before {
            book.renamed = renamed;
        }
        let mut more = Vec::new();
        if !complete {
            more.push(Line::Complete);
        }
        if files.is_empty() && book.head != head {
            more.push(Line::Head(head.clone()));
        }
        if !more.is_empty() {
            book.commit(Vec::new(), more).map_err(at)?;
        }
        Ok(Unlooked { switched: !files.is_empty() && book.head != head, files, trouble: book.trouble.take() })
    }

    fn unseen(&self, book: &mut Book, entry: Option<&Entry>, path: String, now: &Look) -> Unseen {
        let new = |why| Unseen { path: path.clone(), state: State::New, from: None, count: None, why, hash: Some(now.name()) };
        let Some(entry) = entry else { return new(None) };
        let (count, why) = match (&now.text, entry.why) {
            (_, Some(why)) => (None, Some(why)),
            (None, None) => (None, Some(Why::Binary)),
            (Some(text), None) => match book.text(entry) {
                Ok(old) => {
                    let found = compare::compare(&old.unwrap_or_default(), text);
                    ((!found.rewritten).then_some(found.changes.len()), None)
                }
                Err(err) => {
                    book.trouble = Some(Trouble { code: "unread", message: err.to_string() });
                    (None, Some(Why::Unread))
                }
            },
        };
        Unseen { state: State::Changed, count, why, ..new(None) }
    }

    /// `hash` is the state of the file the document was read with; `text` what is on screen when that has edits.
    pub fn compare(&self, root: &str, path: &str, hash: &str, text: Option<&str>) -> AppResult<Compared> {
        let (root, path) = (pathkey::normalize(root)?, pathkey::normalize(path)?);
        let Some(inner) = inside(&root, &path).filter(|inner| self.is_on() && is_watched(inner, &[])) else { return Ok(Compared::plain(State::Unknown, None)) };
        let store = self.store(&root)?;
        let key = key_of(&inner);
        let (entry, complete, from) = {
            let book = store.book.lock().expect("seen book");
            let from = book.renamed.get(&key).and_then(|from| book.files.get(from)).map(|e| e.path.clone());
            (book.files.get(&key).cloned(), book.complete, from)
        };
        let gone = fs::symlink_metadata(&path).is_err_and(|e| e.kind() == io::ErrorKind::NotFound);
        let Some(entry) = entry else {
            // Whether a file of this name is watched is known to the look at the folder.
            let found = store.book.lock().expect("seen book").found.contains_key(&key);
            if !complete || !found || gone {
                return Ok(Compared::plain(State::Unknown, None));
            }
            let now = look(&path).map_err(|e| AppError::io_at(e, path.display()))?;
            let state = if from.is_some() { State::Renamed } else { State::New };
            return Ok(Compared { from, moved: !now.is(hash), ..Compared::plain(state, Some(now.name())) });
        };
        let old = |entry: &Entry| store.book.lock().expect("seen book").text(entry).map_err(|e| AppError::io_at(e, "seen"));
        if gone {
            return Ok(Compared { why: entry.why, old: old(&entry)?, ..Compared::plain(State::Deleted, None) });
        }
        if entry.hash.as_deref() == Some(hash) {
            return Ok(Compared::plain(State::Same, None));
        }
        let differs = |name: String, now: Option<&str>| {
            let Some(now) = now.filter(|_| entry.why.is_none()) else {
                return Ok(Compared { why: entry.why.or(Some(Why::Binary)), ..Compared::plain(State::Changed, Some(name)) });
            };
            Ok(Compared::of(&path, name, old(&entry)?.unwrap_or_default(), now))
        };
        if let Some(text) = text {
            return differs(hash.to_string(), Some(&restore::plain(text)));
        }
        let now = look(&path).map_err(|e| AppError::io_at(e, path.display()))?;
        if !now.is(hash) {
            return Ok(Compared { moved: true, ..Compared::plain(State::Unknown, None) });
        }
        if entry.same(&now) {
            return Ok(Compared::plain(State::Same, None));
        }
        differs(now.name(), now.text.as_deref())
    }

    /// The user looked at these. Only what they saw counts: a file that went on since stays, with what is new.
    /// Returns the step, for `undo_step`.
    pub fn see(&self, looked: Vec<Looked>) -> AppResult<u64> {
        let mut steps: HashMap<PathBuf, (Arc<Store>, Vec<Step>)> = HashMap::new();
        // One that cannot be read stays to be seen; the others do not wait for it.
        let mut failed = None;
        for item in looked {
            let path = pathkey::normalize(&item.path)?;
            let _turn = self.stripe(&path);
            let now = match look(&path) {
                Ok(now) => Some(now),
                Err(err) if err.kind() == io::ErrorKind::NotFound => None,
                Err(err) => {
                    failed.get_or_insert(AppError::io_at(err, path.display()));
                    continue;
                }
            };
            let seen = match (&item.hash, now) {
                (None, None) => None,
                // It is back.
                (None, Some(_)) => continue,
                (Some(hash), Some(now)) if now.is(hash) => Some(now),
                (Some(hash), _) => {
                    let Some(text) = item.text.as_deref().map(restore::plain) else { continue };
                    Some(Look { size: text.len() as u64, mtime: 0, hash: Some(hash.clone()), text: Some(text), mixed: None })
                }
            };
            for (store, inner) in self.around(&path)? {
                let key = key_of(&inner);
                let (step, from) = {
                    let book = store.book.lock().expect("seen book");
                    (seen.as_ref().map(|now| book.entry(&inner, now)), book.renamed.get(&key).cloned())
                };
                let own = &mut steps.entry(store.root.clone()).or_insert_with(|| (store.clone(), Vec::new())).1;
                own.push((key, step));
                own.extend(from.map(|from| (from, None)));
            }
        }
        let mut noted = Vec::new();
        for (_, (store, steps)) in steps {
            noted.extend(note_steps(&store, steps).map_err(|e| AppError::io_at(e, "seen"))?);
        }
        failed.map_or_else(|| Ok(self.keep_step(noted, steps::What::Seen)), Err)
    }

    /// Runs a write of the app's own. What the user wrote is seen, unless what it is based on was not.
    /// A write that went well stays so when that cannot be written down: then the next look says it. `bytes`: what it
    /// writes, where that is known; if the file went on by now, that is a change.
    pub fn saving<T>(&self, path: &Path, based: Based, bytes: Option<&[u8]>, write: impl FnOnce() -> AppResult<T>) -> AppResult<T> {
        if !self.is_on() {
            return write();
        }
        let _turn = self.stripe(path);
        let follows = self.following(path, &based);
        let written = write()?;
        self.note(follows, || bytes.map_or_else(|| look(path), |bytes| Ok(wrote(path, bytes))));
        Ok(written)
    }

    /// The macOS app has written `bytes` itself, and says so afterwards. What it wrote is seen as with `saving`; if the
    /// file went on by now, that is a change. Returns the hash of what was written, which the next save is based on.
    #[cfg(unix)]
    pub fn saved(&self, path: &Path, based: Based, bytes: &[u8]) -> String {
        let hash = disk::hash(bytes);
        if self.is_on() {
            let _turn = self.stripe(path);
            let follows = self.following(path, &based);
            self.note(follows, || Ok(wrote(path, bytes)));
        }
        hash
    }

    /// The folders in which a write of the app's own counts as seen.
    fn following(&self, path: &Path, based: &Based) -> Vec<(Arc<Store>, String)> {
        let around = self.around(path).unwrap_or_else(|err| {
            eprintln!("DocDazi: nothing noted of {}: {err}", path.display());
            Vec::new()
        });
        around
            .into_iter()
            .filter(|(store, inner)| {
                let book = store.book.lock().expect("seen book");
                match (based, book.files.get(&key_of(inner))) {
                    (Based::Own, _) => true,
                    (Based::On(hash), Some(entry)) => entry.hash.as_deref() == Some(hash),
                    (Based::On(_), None) => !book.complete,
                }
            })
            .collect()
    }

    fn note(&self, follows: Vec<(Arc<Store>, String)>, look: impl Fn() -> io::Result<Look>) {
        for (store, inner) in follows {
            let mut book = store.book.lock().expect("seen book");
            let key = key_of(&inner);
            let before = book.files.get(&key).and_then(|e| e.kept.clone());
            let noted = look().and_then(|now| {
                let step = book.entry(&inner, &now);
                book.write(vec![(key, Some(step))], Vec::new())
            });
            match (noted, before) {
                (Err(err), _) => book.trouble = Some(Trouble { code: "unwritten", message: err.to_string() }),
                // Saved every second while typing: only the last one is needed, and what a step goes back to.
                (Ok(()), Some(Kept::File { name, .. })) if !book.closed && !self.steps.lock().expect("seen steps").need(&book.dir, &name) => {
                    if let Err(err) = fs::remove_file(book.dir.join(name)) {
                        eprintln!("DocDazi: seen: {err}");
                    }
                }
                _ => {}
            }
        }
    }

    /// Every file with keys that is named in what is kept, also of folders that are gone or were put aside.
    pub fn secrets(&self) -> Vec<PathBuf> {
        let dirs = match fs::read_dir(&self.dir) {
            Ok(entries) => entries.filter_map(|entry| Some(entry.ok()?.path())).collect(),
            Err(err) => {
                if err.kind() != io::ErrorKind::NotFound {
                    eprintln!("DocDazi: {}: {err}", self.dir.display());
                }
                Vec::new()
            }
        };
        let mut found = Vec::new();
        for dir in dirs {
            let bytes = {
                // A journal is put in its place under this lock.
                let _still = self.stores.lock().expect("seen folders");
                fs::read(dir.join(JOURNAL))
            };
            let bytes = match bytes {
                Ok(bytes) => bytes,
                Err(err) => {
                    eprintln!("DocDazi: {}: {err}", dir.display());
                    continue;
                }
            };
            let mut root = None;
            // What does not read is said when the folder is opened.
            for line in bytes.split(|&b| b == b'\n').filter_map(|line| serde_json::from_slice(line).ok()) {
                match line {
                    Line::Folder { path, .. } => root = Some(PathBuf::from(path)),
                    Line::Seen(Entry { path, .. }) | Line::Gone(path) if is_secret(&path) => found.extend(root.as_ref().map(|root| root.join(path))),
                    _ => {}
                }
            }
        }
        found
    }

    /// What is kept, in bytes.
    pub fn size(&self) -> AppResult<u64> {
        let at = |e| AppError::io_at(e, self.dir.display());
        let mut size = 0;
        let mut dirs = vec![self.dir.clone()];
        while let Some(dir) = dirs.pop() {
            let entries = match fs::read_dir(dir) {
                Ok(entries) => entries,
                Err(err) if err.kind() == io::ErrorKind::NotFound => continue,
                Err(err) => return Err(at(err)),
            };
            for entry in entries {
                let entry = entry.map_err(at)?;
                let meta = entry.metadata().map_err(at)?;
                if meta.is_dir() {
                    dirs.push(entry.path());
                } else {
                    size += meta.len();
                }
            }
        }
        Ok(size)
    }

    /// Forgets everything. The next look at a folder is its first.
    pub fn clear(&self) -> AppResult<()> {
        let mut stores = self.stores.lock().expect("seen folders");
        for store in stores.values() {
            store.book.lock().expect("seen book").closed = true;
        }
        stores.clear();
        *self.steps.lock().expect("seen steps") = steps::Steps::default();
        *self.known.lock().expect("seen roots") = None;
        match fs::remove_dir_all(&self.dir) {
            Err(err) if err.kind() != io::ErrorKind::NotFound => Err(AppError::io_at(err, self.dir.display())),
            _ => Ok(()),
        }
    }
}

fn full_text(file: &Found) -> String {
    file.full.to_string_lossy().into_owned()
}

/// An entry that a step changed, as it was before.
struct Noted {
    store: Arc<Store>,
    /// Where that keeps its texts.
    dir: PathBuf,
    key: String,
    before: Option<Entry>,
}

fn note_steps(store: &Arc<Store>, steps: Vec<Step>) -> io::Result<Vec<Noted>> {
    let mut book = store.book.lock().expect("seen book");
    let noted = steps.iter().map(|(key, _)| Noted { store: store.clone(), dir: book.dir.clone(), key: key.clone(), before: book.files.get(key).cloned() }).collect();
    book.write(steps, Vec::new())?;
    Ok(noted)
}

/// Writes down files looked at for the first time, except those a save here has noted meanwhile.
fn first_look(book: &mut Book, first: &mut Vec<(Step, usize)>) -> io::Result<()> {
    let steps: Vec<Step> = first.drain(..).map(|(step, _)| step).filter(|(key, _)| !book.files.contains_key(key)).collect();
    if steps.is_empty() { Ok(()) } else { book.write(steps, Vec::new()) }
}

/// A new file with the bytes of one that is gone is that one under another name. Where several fit, none is.
fn pair(root: &Path, known: &HashMap<String, Entry>, files: &mut [Unseen], gone: &mut Vec<Unseen>) -> HashMap<String, String> {
    let mut left: HashMap<&str, Vec<usize>> = HashMap::new();
    let old = |unseen: &Unseen| inside(root, Path::new(&unseen.path)).map(|path| key_of(&path)).unwrap_or_default();
    for (i, unseen) in gone.iter().enumerate() {
        if let Some(Entry { hash: Some(hash), size: 1.., .. }) = known.get(&old(unseen)) {
            left.entry(hash).or_default().push(i);
        }
    }
    let mut same: HashMap<String, Vec<usize>> = HashMap::new();
    for (i, unseen) in files.iter().enumerate().filter(|(_, f)| f.state == State::New) {
        same.entry(unseen.hash.clone().unwrap_or_default()).or_default().push(i);
    }
    let mut renamed = HashMap::new();
    let mut paired = HashSet::new();
    for (hash, new) in same {
        let (Some([was]), [now]) = (left.get(hash.as_str()).map(Vec::as_slice), new.as_slice()) else { continue };
        renamed.insert(old(&files[*now]), old(&gone[*was]));
        (files[*now].state, files[*now].from) = (State::Renamed, Some(gone[*was].path.clone()));
        paired.insert(*was);
    }
    let mut i = 0;
    gone.retain(|_| {
        i += 1;
        !paired.contains(&(i - 1))
    });
    renamed
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::disk::{Expected, LineEnding};
    use crate::services::Services;
    use serde_json::json;
    use std::process::Command;

    const TINY: Limits = Limits { file: 200, folder: 1000 };

    pub fn names() -> Names {
        let list = |names: &[&str]| names.iter().map(|n| n.to_string()).collect();
        Names { extensions: list(&["md", "txt", "csv", "png", "log", "pem"]), names: list(&[]), prefixes: list(&[".env"]), generated: list(&["node_modules", ".git"]) }
    }

    /// A folder with files, and what is kept of it.
    pub struct Place {
        pub dir: tempfile::TempDir,
        pub seen: Seen,
        pub inbox: crate::inbox::Inbox,
    }

    impl Place {
        pub fn new(files: &[(&str, &str)]) -> Self {
            Self::with(files, Limits { file: FILE_LIMIT, folder: FOLDER_LIMIT })
        }

        pub fn with(files: &[(&str, &str)], limits: Limits) -> Self {
            let dir = tempfile::tempdir().unwrap();
            fs::create_dir(dir.path().join("work")).unwrap();
            let seen = Seen::with(&dir.path().join("data"), true, limits);
            let inbox = crate::inbox::Inbox::open(&dir.path().join("data")).unwrap();
            let place = Place { dir, seen, inbox };
            for (name, text) in files {
                place.write(name, text);
            }
            place
        }

        pub fn root(&self) -> String {
            self.dir.path().join("work").to_string_lossy().into_owned()
        }

        pub fn path(&self, name: &str) -> PathBuf {
            pathkey::normalize(&self.dir.path().join("work").join(name).to_string_lossy()).unwrap()
        }

        /// Another program writes.
        pub fn write(&self, name: &str, text: impl AsRef<[u8]>) {
            fs::create_dir_all(self.path(name).parent().unwrap()).unwrap();
            fs::write(self.path(name), text).unwrap();
        }

        pub fn unlooked(&self) -> Unlooked {
            self.seen.unlooked(&self.root(), &names()).unwrap()
        }

        /// `name state count` of each file in the list.
        pub fn list(&self) -> Vec<String> {
            let root = self.dir.path().join("work");
            self.unlooked().files.iter().map(|f| {
                let name = inside(&root, Path::new(&f.path)).unwrap();
                let state = format!("{:?}", f.state).to_lowercase();
                let why = f.why.map(|w| format!(" {w:?}").to_lowercase()).unwrap_or_default();
                format!("{name} {state}{}{why}", f.count.map(|c| format!(" {c}")).unwrap_or_default())
            }).collect()
        }

        pub fn hash(&self, name: &str) -> String {
            disk::read_document(&self.path(name), None).unwrap().baseline.hash
        }

        pub fn compare(&self, name: &str) -> Compared {
            self.seen.compare(&self.root(), &self.path(name).to_string_lossy(), &self.hash(name), None).unwrap()
        }

        pub fn looked(&self, name: &str) -> Looked {
            let read = disk::read_document(&self.path(name), None).unwrap();
            Looked { path: self.path(name).to_string_lossy().into_owned(), hash: Some(read.baseline.hash), text: Some(read.text) }
        }

        pub fn see(&self, name: &str) -> u64 {
            self.seen.see(vec![self.looked(name)]).unwrap()
        }

        pub fn undo(&self, step: u64) -> AppResult<Undone> {
            self.seen.undo_step(step, &self.inbox, |_| Ok(()))
        }

        pub fn changes(&self, name: &str) -> Vec<Change> {
            self.compare(name).changes.into_iter().map(|spot| spot.change).collect()
        }

        /// The app closes and starts again.
        pub fn restart(&mut self) {
            self.seen = Seen::with(&self.dir.path().join("data"), true, self.seen.limits);
        }

        /// Everything that is kept, as one text.
        pub fn kept(&self) -> String {
            let mut all = String::new();
            for folder in fs::read_dir(self.dir.path().join("data/seen")).unwrap() {
                for file in fs::read_dir(folder.unwrap().path()).unwrap() {
                    all += &String::from_utf8_lossy(&fs::read(file.unwrap().path()).unwrap());
                }
            }
            all
        }

        pub fn journal(&self) -> PathBuf {
            fs::read_dir(self.dir.path().join("data/seen")).unwrap().map(|e| e.unwrap().path().join(JOURNAL)).next().unwrap()
        }

        pub fn git(&self, args: &[&str]) {
            let output = Command::new("git").env("GIT_CONFIG_GLOBAL", "/dev/null").arg("-C").arg(self.root()).args(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "core.autocrlf=false"]).args(args).output().unwrap();
            assert!(output.status.success(), "{args:?}: {}", String::from_utf8_lossy(&output.stderr));
        }
    }

    #[test]
    fn the_first_look_reports_nothing_and_the_next_what_changed_meanwhile() {
        let mut place = Place::new(&[("a.md", "one\n\ntwo\n"), ("docs/b.md", "b\n"), ("gone.md", "text of it\n"), ("c.txt", "c\n")]);
        assert_eq!(place.list(), [""; 0]);
        // The app is closed while another program works.
        place.write("a.md", "ONE\n\ntwo\n\nthree\n");
        place.write("docs/new.md", "new\n");
        fs::remove_file(place.path("gone.md")).unwrap();
        place.restart();
        assert_eq!(place.list(), ["docs/new.md new", "a.md changed 2", "gone.md deleted"]);
        assert_eq!(place.list(), ["docs/new.md new", "a.md changed 2", "gone.md deleted"]);
        let found = place.compare("a.md");
        assert_eq!((found.state, found.old.as_deref()), (State::Changed, Some("one\n\ntwo\n")));
        assert_eq!(place.changes("a.md"), [Change { start: 0, end: 1, old_start: 0, old_end: 1 }, Change { start: 4, end: 5, old_start: 3, old_end: 3 }]);
        assert_eq!(place.compare("docs/b.md").state, State::Same);
        assert_eq!(place.compare("docs/new.md").state, State::New);
        let gone = place.seen.compare(&place.root(), &place.path("gone.md").to_string_lossy(), "", None).unwrap();
        assert_eq!((gone.state, gone.old.as_deref()), (State::Deleted, Some("text of it\n")));
        // Put back as it was: nothing to see.
        place.write("a.md", "one\n\ntwo\n");
        assert_eq!(place.list(), ["docs/new.md new", "gone.md deleted"]);
    }

    /// Another program writes right after the app did: only what the app wrote is seen.
    #[test]
    fn what_comes_right_after_a_save_is_a_change() {
        let place = Place::new(&[("a.md", "one\n"), ("b.md", "one\n")]);
        place.list();
        for (name, theirs, listed) in [("a.md", Some("them\n"), "a.md changed 1"), ("b.md", None, "b.md deleted")] {
            let base = place.hash(name);
            place.seen.saving(&place.path(name), Based::On(&base), Some(b"mine\n"), || {
                place.write(name, "mine\n");
                match theirs {
                    Some(text) => place.write(name, text),
                    None => fs::remove_file(place.path(name)).unwrap(),
                }
                Ok(())
            }).unwrap();
            assert!(place.list().contains(&listed.to_string()), "{:?}", place.list());
        }
        assert_eq!(place.compare("a.md").old.as_deref(), Some("mine\n"));
    }

    #[test]
    fn seen_goes_as_far_as_what_was_on_screen() {
        let mut place = Place::new(&[("a.md", "one\n")]);
        place.list();
        place.write("a.md", "two\n");
        assert_eq!(place.list(), ["a.md changed 1"]);
        let shown = place.looked("a.md");
        // The other program goes on at the moment of the click.
        place.write("a.md", "two\n\nthree\n");
        place.seen.see(vec![shown]).unwrap();
        assert_eq!(place.list(), ["a.md changed 1"]);
        assert_eq!(place.compare("a.md").old.as_deref(), Some("two\n"));
        place.restart();
        assert_eq!(place.compare("a.md").old.as_deref(), Some("two\n"));
        place.see("a.md");
        assert_eq!(place.list(), [""; 0]);
        // Without the text of that moment nothing moves on.
        place.write("a.md", "four\n");
        let late = Looked { text: None, ..place.looked("a.md") };
        place.write("a.md", "five\n");
        place.seen.see(vec![late]).unwrap();
        assert_eq!(place.compare("a.md").old.as_deref(), Some("two\n\nthree\n"));
        // Gone when it was clicked, back a moment later.
        place.see("a.md");
        fs::remove_file(place.path("a.md")).unwrap();
        assert_eq!(place.list(), ["a.md deleted"]);
        place.write("a.md", "six\n");
        place.seen.see(vec![Looked { path: place.path("a.md").to_string_lossy().into_owned(), hash: None, text: None }]).unwrap();
        assert_eq!(place.list(), ["a.md changed 1"]);
    }

    #[test]
    fn one_that_cannot_be_read_does_not_keep_the_others_from_being_seen() {
        let place = Place::new(&[("a.md", "a\n"), ("b.md", "b\n")]);
        place.unlooked();
        place.write("a.md", "A\n");
        place.write("b.md", "B\n");
        let looked = vec![place.looked("a.md"), place.looked("b.md")];
        fs::remove_file(place.path("a.md")).unwrap();
        fs::create_dir(place.path("a.md")).unwrap();
        assert!(place.seen.see(looked).is_err());
        fs::remove_dir(place.path("a.md")).unwrap();
        place.write("a.md", "A\n");
        assert_eq!(place.list(), ["a.md changed 1"]);
    }

    #[test]
    fn seen_can_be_taken_back_also_after_a_save() {
        let mut place = Place::new(&[("a.md", "one\n"), ("b.md", "b\n")]);
        place.list();
        place.write("a.md", "two\n");
        place.write("n.md", "new\n");
        fs::remove_file(place.path("b.md")).unwrap();
        let before = place.list();
        assert_eq!(before, ["a.md changed 1", "b.md deleted", "n.md new"]);
        let all = vec![place.looked("a.md"), place.looked("n.md"), Looked { path: place.path("b.md").to_string_lossy().into_owned(), hash: None, text: None }];
        let step = place.seen.see(all).unwrap();
        assert_eq!(place.list(), [""; 0]);
        place.undo(step).unwrap();
        assert_eq!(place.list(), before);
        // A second time there is nothing to take back.
        assert_eq!(place.undo(step).unwrap_err().code, "stale");
        assert_eq!(place.list(), before);
        place.restart();
        assert_eq!(place.list(), before);
        assert_eq!(place.compare("a.md").old.as_deref(), Some("one\n"));
    }

    /// The rules for the app's own writes, through the service every save goes through.
    #[test]
    fn what_is_written_here_is_no_change_unless_it_joins_one() {
        let dir = tempfile::tempdir().unwrap();
        let services = Services::open(&dir.path().join("data")).unwrap();
        let root = dir.path().join("work");
        fs::create_dir(&root).unwrap();
        let path = root.join("a.md");
        let text = path.to_string_lossy().into_owned();
        fs::write(&path, "one\n\ntwo\n").unwrap();
        let list = || services.seen.unlooked(&root.to_string_lossy(), &names()).unwrap().files.iter().map(|f| (f.state, f.count)).collect::<Vec<_>>();
        let save = |content: &str| {
            let base = disk::read_document(&path, None).unwrap().baseline;
            services.write_based(&text, content, LineEnding::Lf, &Expected::Baseline(base.clone()), Some(&base.hash)).unwrap();
        };
        assert_eq!(list(), []);
        // Typed here, again and again: seen.
        save("one, mine\n\ntwo\n");
        save("one, mine again\n\ntwo\n");
        assert_eq!(list(), []);
        // Only what the other program adds shows, not what was typed before it.
        fs::write(&path, "one, mine again\n\ntwo, theirs\n").unwrap();
        assert_eq!(list(), [(State::Changed, Some(1))]);
        // Typed on top of that: both show until it is seen.
        save("one, once more\n\ntwo, theirs\n");
        assert_eq!(list(), [(State::Changed, Some(2))]);
        let read = disk::read_document(&path, None).unwrap();
        services.seen.see(vec![Looked { path: text.clone(), hash: Some(read.baseline.hash), text: Some(read.text) }]).unwrap();
        assert_eq!(list(), []);
        save("one\n\ntwo\n");
        assert_eq!(list(), []);

        // "Keep mine": the text here was based on what was seen, so theirs is gone and mine is seen.
        let base = disk::read_document(&path, None).unwrap().baseline;
        fs::write(&path, "theirs\n").unwrap();
        assert_eq!(list().len(), 1);
        services.write_based(&text, "mine\n", LineEnding::Lf, &Expected::Any, Some(&base.hash)).unwrap();
        assert_eq!(list(), []);
        // It was based on something not seen: that is still to be looked at.
        fs::write(&path, "theirs\n").unwrap();
        let base = disk::read_document(&path, None).unwrap().baseline;
        fs::write(&path, "theirs, later\n").unwrap();
        services.write_based(&text, "theirs, and mine\n", LineEnding::Lf, &Expected::Any, Some(&base.hash)).unwrap();
        assert_eq!(list(), [(State::Changed, Some(1))]);

        // Files made here are not new.
        services.write_document(&root.join("export.txt").to_string_lossy(), "made", LineEnding::Lf, &Expected::Any).unwrap();
        fs::write(root.join("copy.md"), "made").unwrap();
        services.made(&root.join("copy.md")).unwrap();
        assert_eq!(list().len(), 1);
        // One another program made is, also after typing in it.
        fs::write(root.join("new.md"), "theirs\n").unwrap();
        let base = disk::read_document(&root.join("new.md"), None).unwrap().baseline;
        services.write_based(&root.join("new.md").to_string_lossy(), "theirs and mine\n", LineEnding::Lf, &Expected::Baseline(base.clone()), Some(&base.hash)).unwrap();
        assert_eq!(list(), [(State::Changed, Some(1)), (State::New, None)]);
    }

    #[test]
    fn a_save_in_a_folder_that_is_not_open_is_seen_there_too() {
        let mut place = Place::new(&[("docs/a.md", "one\n")]);
        place.list();
        place.seen.unlooked(&place.path("docs").to_string_lossy(), &names()).unwrap();
        place.restart();
        let base = place.hash("docs/a.md");
        place.seen.saving(&place.path("docs/a.md"), Based::On(&base), None, || Ok(place.write("docs/a.md", "mine\n"))).unwrap();
        assert_eq!(place.list(), [""; 0]);
        assert_eq!(place.seen.unlooked(&place.path("docs").to_string_lossy(), &names()).unwrap().files, []);
        // Seen in one, seen in the other.
        place.write("docs/a.md", "theirs\n");
        assert_eq!(place.list().len(), 1);
        place.see("docs/a.md");
        assert_eq!(place.seen.unlooked(&place.path("docs").to_string_lossy(), &names()).unwrap().files, []);
    }

    #[test]
    fn line_endings_encodings_and_times_are_no_change() {
        let mut place = Place::new(&[("a.md", "第一行\n第二行\n"), ("b.md", "b\n")]);
        place.list();
        place.write("a.md", "第一行\r\n第二行\r\n");
        assert_eq!(place.list(), [""; 0]);
        let mut wide = vec![0xff, 0xfe];
        wide.extend("第一行\n第二行\n".encode_utf16().flat_map(u16::to_le_bytes));
        place.write("a.md", wide);
        assert_eq!(place.list(), [""; 0]);
        place.write("a.md", crate::encoding::Encoding::Gbk.encode("第一行\n第二行\n").unwrap());
        assert_eq!(place.list(), [""; 0]);
        place.write("a.md", "\u{feff}第一行\n第二行\n");
        place.write("b.md", "b\n");
        assert_eq!(place.list(), [""; 0]);
        place.restart();
        assert_eq!(place.list(), [""; 0]);
        // What did change is found in the other encoding, and only that.
        place.write("a.md", crate::encoding::Encoding::Gbk.encode("第一行\r\n第三行\r\n").unwrap());
        assert_eq!(place.list(), ["a.md changed 1"]);
        assert_eq!(place.changes("a.md"), [Change { start: 1, end: 2, old_start: 1, old_end: 2 }]);
        // Blank space alone is a change without a place.
        place.write("b.md", "b  \n\n");
        assert_eq!(place.list(), ["a.md changed 1", "b.md changed 0"]);
    }

    #[test]
    fn a_file_under_another_name_is_not_new() {
        let place = Place::new(&[("a.md", "text\n"), ("same1.md", "twice\n"), ("same2.md", "twice\n")]);
        place.list();
        fs::create_dir(place.path("docs")).unwrap();
        fs::rename(place.path("a.md"), place.path("docs/b.md")).unwrap();
        let found = place.unlooked().files;
        assert_eq!((found.len(), found[0].state), (1, State::Renamed));
        assert_eq!(found[0].from.as_deref(), Some(place.path("a.md").to_str().unwrap()));
        assert_eq!((place.compare("docs/b.md").state, place.compare("docs/b.md").from.as_deref()), (State::Renamed, Some("a.md")));
        let step = place.see("docs/b.md");
        assert_eq!(place.list(), [""; 0]);
        place.undo(step).unwrap();
        assert_eq!(place.list(), ["docs/b.md renamed"]);
        place.see("docs/b.md");
        // Changed on the way it is another file; and of two that fit neither is taken.
        fs::rename(place.path("docs/b.md"), place.path("c.md")).unwrap();
        place.write("c.md", "other text\n");
        fs::remove_file(place.path("same1.md")).unwrap();
        fs::rename(place.path("same2.md"), place.path("same3.md")).unwrap();
        assert_eq!(place.list(), ["docs/b.md deleted", "c.md new", "same1.md deleted", "same2.md deleted", "same3.md new"]);
        #[cfg(windows)]
        {
            place.write("Case.md", "x\n");
            place.see("Case.md");
            let before = place.list();
            fs::rename(place.path("Case.md"), place.path("case.md")).unwrap();
            assert_eq!(place.list(), before);
        }
    }

    #[test]
    fn commits_change_nothing_and_a_branch_only_what_differs() {
        let mut place = Place::new(&[(".gitignore", "node_modules/\n"), ("a.md", "one\n")]);
        for i in 0..300 {
            place.write(&format!("many/f{i}.md"), format!("file {i}\n"));
        }
        place.git(&["init", "-q", "-b", "main"]);
        place.git(&["add", "."]);
        place.git(&["commit", "-qm", "init"]);
        assert_eq!(place.list(), [""; 0]);
        // A commit does not hide what was not looked at.
        place.write("a.md", "two\n");
        place.git(&["commit", "-qam", "two"]);
        let found = place.unlooked();
        assert_eq!((found.files.len(), found.switched), (1, false));
        place.see("a.md");
        assert_eq!(place.list(), [""; 0]);

        place.git(&["checkout", "-qb", "side"]);
        for i in 0..300 {
            place.write(&format!("many/f{i}.md"), format!("file {i} on the side\n"));
        }
        fs::remove_file(place.path("a.md")).unwrap();
        place.git(&["add", "-A"]);
        place.git(&["commit", "-qm", "side"]);
        place.git(&["checkout", "-q", "main"]);
        // There and back again: as it was seen, whatever the times say.
        assert_eq!(place.list(), [""; 0]);
        place.git(&["checkout", "-q", "side"]);
        let found = place.unlooked();
        assert_eq!((found.files.len(), found.switched), (301, true));
        place.restart();
        let found = place.unlooked();
        assert_eq!((found.files.len(), found.switched), (301, true));
        let all = found.files.iter().map(|f| Looked { path: f.path.clone(), hash: f.hash.clone(), text: None }).collect();
        place.seen.see(all).unwrap();
        let found = place.unlooked();
        assert_eq!((found.files.len(), found.switched), (0, false));
        place.git(&["checkout", "-q", "main"]);
        let found = place.unlooked();
        assert_eq!((found.files.len(), found.switched), (301, true));
        // A linked work tree has its HEAD elsewhere.
        place.git(&["worktree", "add", "-q", "../tree", "side"]);
        assert_eq!(head_of(&place.dir.path().join("tree/many")).as_deref(), Some("ref: refs/heads/side"));
    }

    #[test]
    fn secrets_are_known_by_a_fingerprint_only() {
        let files = [
            ".env", ".env.local", "site.pem", "id_rsa.txt", "my-credentials.txt", "Secret plan.md", "docs/client_secret.txt",
            "id_ed25519", "id_ed25519.pub", "id_ecdsa_work", "id_dsa", "putty.ppk", "a.p12", "a.pfx", "a.jks", "a.keystore",
            ".npmrc", ".pypirc", ".netrc", "_netrc", ".pgpass", "docs/.htpasswd",
        ];
        let place = Place::new(&files.map(|name| (name, "PASSWORD=hunter2\n")));
        place.list();
        for name in files {
            place.write(name, "PASSWORD=hunter3\n");
        }
        let list = place.list();
        assert_eq!(list.len(), files.len(), "{list:?}");
        assert!(list.iter().all(|line| line.ends_with(" changed secret")), "{list:?}");
        for name in files {
            let found = place.compare(name);
            assert_eq!((found.old, found.changes.len(), found.why), (None, 0, Some(Why::Secret)));
            let edited = place.seen.compare(&place.root(), &place.path(name).to_string_lossy(), &place.hash(name), Some("PASSWORD=hunter4\n")).unwrap();
            assert_eq!((edited.old, edited.changes.len()), (None, 0));
        }
        assert!(!place.kept().contains("hunter"));
        // Seen with the text at hand, and saved here.
        for name in files {
            place.see(name);
            place.seen.saving(&place.path(name), Based::Own, None, || Ok(place.write(name, "PASSWORD=hunter5\n"))).unwrap();
        }
        assert_eq!(place.list(), [""; 0]);
        fs::remove_file(place.path(".env")).unwrap();
        let gone = place.seen.compare(&place.root(), &place.path(".env").to_string_lossy(), "", None).unwrap();
        assert_eq!((gone.state, gone.old, gone.why), (State::Deleted, None, Some(Why::Secret)));
        assert!(!place.kept().contains("hunter"));
    }

    /// The rules once were shorter: what was kept then goes when the folder is opened.
    #[test]
    fn what_was_kept_of_a_file_that_counts_as_secret_now_is_deleted() {
        // As if they had been called this all along: in the pack, in a file of its own, and gone since.
        let names = [("xx_ed25519", "id_ed25519"), ("xx_ecdsa", "id_ecdsa"), ("xx_dsa", "id_dsa")];
        let mut files = names.map(|(before, _)| (before, "KEY hunter1\n")).to_vec();
        files.push(("a.md", "one\n"));
        for alone in [false, true] {
            let mut place = Place::new(if alone { &files[1..2] } else { &files });
            place.unlooked();
            place.write(names[1].0, "KEY hunter2\n");
            place.see(names[1].0);
            if !alone {
                fs::remove_file(place.path(names[2].0)).unwrap();
                place.seen.see(vec![Looked { path: place.path(names[2].0).to_string_lossy().into_owned(), hash: None, text: None }]).unwrap();
            }
            assert!(place.kept().contains("hunter"));
            for folder in fs::read_dir(place.dir.path().join("data/seen")).unwrap() {
                let journal = folder.unwrap().path().join(JOURNAL);
                let text = names.iter().fold(fs::read_to_string(&journal).unwrap(), |text, (before, after)| text.replace(before, after));
                fs::write(journal, text).unwrap();
            }
            for (before, after) in names {
                if place.path(before).exists() {
                    fs::rename(place.path(before), place.path(after)).unwrap();
                }
            }
            place.restart();
            assert_eq!(place.list(), [""; 0]);
            assert!(!place.kept().contains("hunter"), "{}", place.kept());
            // Whether it changes is still known, and so is what the others were.
            place.write("id_ecdsa", "KEY hunter3\n");
            assert_eq!(place.list(), ["id_ecdsa changed secret"]);
            if !alone {
                place.write("a.md", "two\n");
                assert_eq!(place.compare("a.md").old.as_deref(), Some("one\n"));
            }
        }
    }

    #[test]
    fn past_a_limit_a_change_still_shows_only_not_what_it_was() {
        let long = "x".repeat(150);
        let files: Vec<(String, String)> = (0..9).map(|i| (format!("f{i}.md"), format!("{i}{long}\n"))).chain([("large.md".into(), "y".repeat(300)), ("p.png".into(), "not a picture".into())]).collect();
        let files: Vec<(&str, &str)> = files.iter().map(|(a, b)| (a.as_str(), b.as_str())).collect();
        let mut place = Place::with(&files, TINY);
        assert_eq!(place.list(), [""; 0]);
        assert!(place.seen.stores.lock().unwrap().values().all(|s| s.book.lock().unwrap().kept <= 1000));
        for (name, text) in &files {
            place.write(name, format!("{text}more"));
        }
        let list = place.list();
        assert_eq!(list.iter().filter(|l| l.ends_with(" changed 1")).count(), 6, "{list:?}");
        assert_eq!(list.iter().filter(|l| l.ends_with(" changed full")).count(), 3, "{list:?}");
        assert!(list.contains(&"large.md changed large".to_string()) && list.contains(&"p.png changed binary".to_string()));
        assert_eq!(place.compare("large.md").why, Some(Why::Large));
        // Seen as a whole, more than there is room for.
        let all: Vec<Looked> = files.iter().map(|(name, _)| Looked { text: None, ..place.looked(name) }).collect();
        place.seen.see(all).unwrap();
        assert_eq!(place.list(), [""; 0]);
        place.restart();
        assert_eq!(place.list(), [""; 0]);
        assert!(place.seen.stores.lock().unwrap().values().all(|s| s.book.lock().unwrap().kept <= 1000));
    }

    #[test]
    fn a_crash_in_the_middle_loses_nothing() {
        let mut place = Place::new(&[("a.md", "one\n"), ("b.md", "b\n")]);
        place.list();
        let after_first = fs::read(place.journal()).unwrap();
        place.write("a.md", "two\n");
        place.list();
        place.see("a.md");
        let whole = fs::read(place.journal()).unwrap();
        // Cut anywhere in the last line: the state before it, then the app goes on as usual.
        for cut in [after_first.len() + 1, whole.len() - 20, whole.len() - 1] {
            fs::write(place.journal(), &whole[..cut]).unwrap();
            place.restart();
            assert_eq!(place.list(), ["a.md changed 1"]);
            assert_eq!(place.compare("a.md").old.as_deref(), Some("one\n"));
            assert_eq!(place.unlooked().trouble, None);
            place.see("a.md");
            place.restart();
            assert_eq!(place.list(), [""; 0]);
            // As if the click had not happened, for the next cut.
            fs::write(place.journal(), &after_first).unwrap();
        }
    }

    #[test]
    fn a_first_look_that_was_interrupted_goes_on() {
        let mut place = Place::new(&[("a.md", "one\n"), ("b.md", "b\n")]);
        place.list();
        // Only a.md had been written down.
        let journal = fs::read_to_string(place.journal()).unwrap();
        let start: String = journal.split_inclusive('\n').enumerate().filter(|(i, line)| *i == 0 || line.contains("a.md")).map(|(_, line)| line).collect();
        assert!(start.contains("seen"));
        fs::write(place.journal(), start).unwrap();
        place.restart();
        place.write("a.md", "two\n");
        place.write("b.md", "changed too, but never written down\n");
        assert_eq!(place.list(), ["a.md changed 1"]);
        place.write("c.md", "c\n");
        assert_eq!(place.list(), ["a.md changed 1", "c.md new"]);
    }

    #[test]
    fn what_cannot_be_read_is_put_aside_and_said() {
        let mut place = Place::new(&[("a.md", "one\n"), ("b.md", "b\n")]);
        place.list();
        // What is put aside has a journal too, later on.
        let own = place.journal();
        let mut journal = fs::read(&own).unwrap();
        let middle = journal.iter().position(|&b| b == b'\n').unwrap() + 3;
        journal[middle] = b'#';
        journal[middle + 1] = b'"';
        fs::write(&own, &journal).unwrap();
        place.restart();
        let found = place.unlooked();
        let trouble = found.trouble.unwrap();
        assert_eq!((found.files.len(), trouble.code), (0, "damaged"));
        assert_eq!(fs::read(Path::new(&trouble.message).join(JOURNAL)).unwrap(), journal);
        assert_eq!(place.unlooked().trouble, None);
        place.write("a.md", "two\n");
        assert_eq!(place.list(), ["a.md changed 1"]);

        // A text that is not what was written is never shown as the earlier one.
        let pack = own.parent().unwrap().join("pack-1");
        fs::write(&pack, fs::read_to_string(&pack).unwrap().replace("one", "ONE")).unwrap();
        place.restart();
        let found = place.unlooked();
        assert_eq!((found.files[0].why, found.trouble.unwrap().code), (Some(Why::Unread), "unread"));
        assert!(place.seen.compare(&place.root(), &place.path("a.md").to_string_lossy(), &place.hash("a.md"), None).is_err());
    }

    /// As when the disk is full: a folder is where the file should be written.
    #[test]
    fn what_cannot_be_written_fails_and_leaves_what_was() {
        let mut place = Place::new(&[("a.md", "one\n")]);
        place.list();
        place.write("a.md", "two\n");
        assert_eq!(place.list(), ["a.md changed 1"]);
        let (journal, aside) = (place.journal(), place.journal().with_file_name("aside"));
        let blocked = |place: &Place, act: &dyn Fn(&Place)| {
            fs::rename(&journal, &aside).unwrap();
            fs::create_dir(&journal).unwrap();
            act(place);
            fs::remove_dir(&journal).unwrap();
            fs::rename(&aside, &journal).unwrap();
        };
        blocked(&place, &|place| assert!(place.seen.see(vec![place.looked("a.md")]).is_err()));
        assert_eq!(place.list(), ["a.md changed 1"]);
        place.see("a.md");
        assert_eq!(place.list(), [""; 0]);
        // A save is done all the same; that it was not noted is said, and it shows as a change.
        let base = place.hash("a.md");
        blocked(&place, &|place| place.seen.saving(&place.path("a.md"), Based::On(&base), None, || Ok(place.write("a.md", "mine\n"))).unwrap());
        assert_eq!(fs::read_to_string(place.path("a.md")).unwrap(), "mine\n");
        let found = place.unlooked();
        assert_eq!((found.files.len(), found.trouble.unwrap().code), (1, "unwritten"));
        place.restart();
        assert_eq!(place.list(), ["a.md changed 1"]);
        assert_eq!(place.compare("a.md").old.as_deref(), Some("two\n"));
        // Half a line that did get there is not in the way of the next.
        fs::write(&journal, [fs::read(&journal).unwrap(), b"{\"seen\":{\"pa".to_vec()].concat()).unwrap();
        place.see("a.md");
        place.restart();
        assert_eq!(place.list(), [""; 0]);
    }

    #[test]
    fn a_folder_that_cannot_be_read_is_not_gone() {
        let mut found = Vec::new();
        let mut unread = Vec::new();
        assert!(walk(Path::new("/no/such/folder"), "", &[], &|_, _| true, &mut found, &mut unread).is_err());
        let place = Place::new(&[("a.md", "one\n")]);
        place.list();
        fs::rename(place.path(""), place.dir.path().join("away")).unwrap();
        assert!(place.seen.unlooked(&place.root(), &names()).is_err());
        fs::rename(place.dir.path().join("away"), place.path("")).unwrap();
        assert_eq!(place.list(), [""; 0]);
    }

    #[test]
    fn typing_for_long_does_not_fill_the_disk() {
        let mut place = Place::new(&[("a.md", "one\n")]);
        place.list();
        let mut text = "z".repeat(100_000);
        for i in 0..30 {
            let base = place.hash("a.md");
            text += &i.to_string();
            place.seen.saving(&place.path("a.md"), Based::On(&base), None, || Ok(place.write("a.md", &text))).unwrap();
        }
        assert!(place.seen.size().unwrap() < 250_000, "{}", place.seen.size().unwrap());
        // Many lines about few files are written anew at the next start, with nothing lost.
        for _ in 0..40 {
            for name in ["a.md", "a.md"] {
                let base = place.hash(name);
                place.seen.saving(&place.path(name), Based::On(&base), None, || Ok(place.write(name, "short\n"))).unwrap();
            }
        }
        place.write("a.md", "theirs\n");
        place.restart();
        assert_eq!(place.compare("a.md").old.as_deref(), Some("short\n"));
        let book = place.seen.store(&place.path("")).unwrap();
        let mut book = book.book.lock().unwrap();
        let steps = 10_000;
        book.tidy(&place.path(""), steps, false).unwrap();
        drop(book);
        assert_eq!(fs::read_dir(place.journal().parent().unwrap()).unwrap().count(), 2);
        place.restart();
        assert_eq!(place.compare("a.md").old.as_deref(), Some("short\n"));
    }

    #[test]
    fn logs_generated_and_hidden_folders_and_unknown_files_are_left_alone() {
        let place = Place::new(&[("a.md", "a\n"), ("data.bin", "\0\0")]);
        place.list();
        for name in ["app.log", "node_modules/x/readme.md", ".cache/page.md", "tool.exe\0".trim_end_matches('\0')] {
            place.write(name, "\0binary");
        }
        place.write("data.bin", "\0\0\0");
        place.write("notes", "readable\n");
        assert_eq!(place.list(), ["notes new"]);
    }

    #[test]
    fn switched_off_nothing_new_is_kept_and_on_again_it_goes_on_from_what_was_seen() {
        let dir = tempfile::tempdir().unwrap();
        let services = Services::open(&dir.path().join("data")).unwrap();
        let root = dir.path().join("work");
        fs::create_dir(&root).unwrap();
        fs::write(root.join("a.md"), "one\n").unwrap();
        let list = || services.seen.unlooked(&root.to_string_lossy(), &names()).unwrap().files.len();
        let set = |on: bool| drop(services.update_prefs(json!({ "trackChanges": on }).as_object().unwrap().clone()).unwrap());
        list();
        fs::write(root.join("a.md"), "two\n").unwrap();
        assert_eq!(list(), 1);
        set(false);
        assert_eq!(list(), 0);
        let size = services.seen.size().unwrap();
        fs::write(root.join("a.md"), "three\n").unwrap();
        services.write_document(&root.join("b.md").to_string_lossy(), "b", LineEnding::Lf, &Expected::Any).unwrap();
        assert_eq!(services.seen.size().unwrap(), size);
        // Kept across a start.
        assert!(!Services::open(&dir.path().join("data")).unwrap().seen.is_on());
        set(true);
        // Another program's, and the one saved here meanwhile.
        assert_eq!(list(), 2);
        fs::remove_file(root.join("b.md")).unwrap();
        fs::write(root.join("a.md"), "four\n").unwrap();
        assert_eq!(list(), 1);
        services.seen.clear().unwrap();
        assert_eq!(services.seen.size().unwrap(), 0);
        assert_eq!(list(), 0);
    }

    #[test]
    fn what_happened_while_switched_off_shows_when_it_is_on_again() {
        for restarts in [false, true] {
            let mut place = Place::new(&[("a.md", "one\n"), ("same.md", "same\n"), ("gone.md", "text of it\n"), ("old.md", "moved\n"), ("waits.md", "w\n")]);
            place.list();
            place.write("waits.md", "W\n");
            assert_eq!(place.list(), ["waits.md changed 1"]);
            place.seen.switch(false);
            place.write("a.md", "ONE\n");
            place.write("new.md", "new\n");
            fs::remove_file(place.path("gone.md")).unwrap();
            fs::rename(place.path("old.md"), place.path("other.md")).unwrap();
            if restarts {
                place.restart();
            }
            place.seen.switch(true);
            assert_eq!(place.list(), ["a.md changed 1", "gone.md deleted", "new.md new", "other.md renamed", "waits.md changed 1"]);
            assert_eq!(place.compare("a.md").old.as_deref(), Some("one\n"));
            // All of a new file is new: no text of it is said to have changed.
            let new = place.compare("new.md");
            assert_eq!((new.state, new.old, new.changes), (State::New, None, vec![]));
        }
        // A folder opened for the first time while it was off starts from how it is when it is on.
        let place = Place::new(&[("a.md", "one\n")]);
        place.seen.switch(false);
        place.list();
        place.write("a.md", "two\n");
        place.seen.switch(true);
        assert_eq!(place.list(), [""; 0]);
        // Forgotten while it was off: so it does, too.
        place.write("a.md", "three\n");
        place.seen.switch(false);
        place.seen.clear().unwrap();
        assert_eq!(place.seen.size().unwrap(), 0);
        place.seen.switch(true);
        assert_eq!(place.list(), [""; 0]);
    }

    #[test]
    fn on_again_keys_large_files_and_what_is_not_watched_are_left_out_as_before() {
        let place = Place::with(&[(".env", "PASSWORD=first\n"), ("plain.md", "plain\n"), ("as-is.md", "just words\n"), ("small.md", "s\n"), ("docs/b.md", "b\n")], TINY);
        place.list();
        place.seen.switch(false);
        place.write(".env", "PASSWORD=second\n");
        // These become files with keys, one of them with the same text.
        fs::remove_file(place.path("plain.md")).unwrap();
        place.write("credentials.md", "PASSWORD=third\n");
        fs::rename(place.path("as-is.md"), place.path("my-secret.md")).unwrap();
        place.write("small.md", "grown ".repeat(50));
        place.write("app.log", "log\n");
        place.write("node_modules/x.md", "x\n");
        fs::create_dir(place.path(".hidden")).unwrap();
        fs::rename(place.path("docs/b.md"), place.path(".hidden/b.md")).unwrap();
        place.seen.switch(true);
        assert_eq!(place.list(), ["docs/b.md deleted", ".env changed secret", "credentials.md new", "my-secret.md renamed", "plain.md deleted", "small.md changed 1"]);
        let env = place.compare(".env");
        assert_eq!((env.why, env.old), (Some(Why::Secret), None));
        assert_eq!(place.compare("my-secret.md").old, None);
        for name in [".env", "credentials.md", "my-secret.md", "small.md"] {
            place.see(name);
        }
        let kept = place.kept();
        assert!(!kept.contains("PASSWORD") && !kept.contains("grown"), "{kept}");
        place.write("small.md", "short\n");
        assert_eq!(place.compare("small.md").why, Some(Why::Large));

        // The folder's share: 1000 bytes.
        place.seen.switch(false);
        for i in 0..9 {
            place.write(&format!("n{i}.md"), format!("{i}").repeat(150));
        }
        place.seen.switch(true);
        place.list();
        for i in 0..9 {
            place.see(&format!("n{i}.md"));
        }
        let store = place.seen.store(&place.path("")).unwrap();
        let book = store.book.lock().unwrap();
        assert!(book.kept <= TINY.folder);
        assert_eq!(book.files["n8.md"].why, Some(Why::Full));
    }

    /// Saves and looks at the same time: what is written here never shows, not even for a moment.
    #[test]
    fn a_look_during_a_save_does_not_mistake_it() {
        let place = Place::new(&[("a.md", "0\n"), ("b.md", "b\n")]);
        place.list();
        std::thread::scope(|scope| {
            let writer = scope.spawn(|| {
                for i in 1..60 {
                    let base = place.hash("a.md");
                    place.seen.saving(&place.path("a.md"), Based::On(&base), None, || Ok(place.write("a.md", format!("{i}\n")))).unwrap();
                }
            });
            while !writer.is_finished() {
                assert_eq!(place.list(), [""; 0]);
            }
        });
        assert_eq!(place.list(), [""; 0]);
    }

    /// The macOS app writes first and says so afterwards, maybe much later.
    #[cfg(unix)]
    #[test]
    fn what_the_app_says_it_wrote_is_seen() {
        let mut place = Place::new(&[("a.md", "one\n"), ("b.md", "b\n")]);
        place.list();
        let (path, first) = (place.path("a.md"), place.hash("a.md"));
        // Two saves, told of only after the second.
        place.write("a.md", "mine 1\n");
        place.write("a.md", "mine 2\n");
        let second = place.seen.saved(&path, Based::On(&first), b"mine 1\n");
        let third = place.seen.saved(&path, Based::On(&second), b"mine 2\n");
        assert_eq!((place.list(), third), (vec![], place.hash("a.md")));

        // Another program wrote between the save and the word of it.
        place.write("a.md", "mine 3\ntheirs\n");
        let fourth = place.seen.saved(&path, Based::On(&place.hash("a.md")), b"");
        assert_eq!(place.list(), ["a.md changed 1"], "based on what was not seen");
        assert_ne!(fourth, "");
        place.see("a.md");
        let base = place.hash("a.md");
        place.write("a.md", "mine 4\ntheirs\n");
        place.seen.saved(&path, Based::On(&base), b"mine 4\n");
        assert_eq!(place.list(), ["a.md changed 1"]);
        assert_eq!(place.compare("a.md").old.as_deref(), Some("mine 4\n"));

        // A new file of the app's own, and one with keys.
        place.write("new.md", "made here\n");
        place.write(".env", "PASSWORD=hunter1\n");
        for (name, bytes) in [("new.md", &b"made here\n"[..]), (".env", b"PASSWORD=hunter1\n")] {
            place.seen.saved(&place.path(name), Based::Own, bytes);
        }
        assert_eq!(place.list(), ["a.md changed 1"]);
        place.restart();
        assert_eq!(place.list(), ["a.md changed 1"]);
        assert!(!place.kept().contains("hunter"));

        // The app ended after the write, before it could say so: then it shows, and nothing is lost.
        place.see("a.md");
        place.write("b.md", "typed\n");
        place.restart();
        assert_eq!(place.list(), ["b.md changed 1"]);
    }
}

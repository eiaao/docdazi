//! Earlier versions of each file (macOS History.swift): before a save replaces a file, the text on
//! disk is kept, at most every few minutes, the last 50 per file. They stay on this computer.
//! Of files with passwords and keys (seen.rs) none is kept; services.rs decides which those are.

use crate::disk;
use crate::error::{AppError, AppResult};
use serde::Serialize;
use std::collections::HashSet;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const KEEP: usize = 50;
const SPACING: Duration = Duration::from_secs(180);

/// Milliseconds since 1970; also the version's file name.
pub type Moment = u64;

#[derive(Debug, Serialize, PartialEq)]
pub struct Version {
    pub time: Moment,
}

/// What could not be deleted: the keys it was said of, and what is still to be said.
#[derive(Default)]
struct Left {
    known: HashSet<String>,
    untold: Vec<String>,
}

pub struct History {
    root: PathBuf,
    left: Mutex<Left>,
    /// Called when there is something in `take_left`.
    pub on_left: OnceLock<Box<dyn Fn() + Send + Sync>>,
}

fn moment(at: SystemTime) -> Moment {
    at.duration_since(UNIX_EPOCH).unwrap_or_default().as_millis() as Moment
}

/// One file that is held by another program does not keep the others.
fn remove(folder: &Path) -> io::Result<()> {
    let gone = |result: io::Result<()>| result.or_else(|err| if err.kind() == io::ErrorKind::NotFound { Ok(()) } else { Err(err) });
    let entries = match fs::read_dir(folder) {
        Ok(entries) => entries,
        Err(err) => return gone(Err(err)),
    };
    let mut failed = None;
    for entry in entries {
        if let Err(err) = gone(fs::remove_file(entry?.path())) {
            failed.get_or_insert(err);
        }
    }
    failed.map_or_else(|| gone(fs::remove_dir(folder)), Err)
}

impl History {
    pub fn open(dir: &Path) -> Self {
        History { root: dir.join("history"), left: Mutex::default(), on_left: OnceLock::new() }
    }

    /// `key` is the file's path key (pathkey.rs), so every spelling of a path has the same history.
    fn folder(&self, key: &str) -> PathBuf {
        self.root.join(format!("{:032x}", xxhash_rust::xxh3::xxh3_128(key.as_bytes())))
    }

    fn file(&self, key: &str, time: Moment) -> PathBuf {
        self.folder(key).join(format!("{time}.snapshot"))
    }

    pub fn is_empty(&self) -> io::Result<bool> {
        match fs::read_dir(&self.root) {
            Ok(mut entries) => Ok(entries.next().is_none()),
            Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(true),
            Err(err) => Err(err),
        }
    }

    /// Deletes all that is kept of a file. What fails is also left for `take_left`, once for each file.
    pub fn clear(&self, key: &str) -> AppResult<()> {
        let folder = self.folder(key);
        let Err(err) = remove(&folder) else { return Ok(()) };
        let err = AppError::io_at(err, folder.display());
        eprintln!("DocDazi: earlier versions of {key} are still there: {err}");
        let mut left = self.left.lock().expect("history left");
        if left.known.insert(key.to_string()) {
            left.untold.push(format!("{key}: {err}"));
            drop(left);
            if let Some(tell) = self.on_left.get() {
                tell();
            }
        }
        Err(err)
    }

    /// What could not be deleted and nobody was told of yet.
    pub fn take_left(&self) -> Vec<String> {
        std::mem::take(&mut self.left.lock().expect("history left").untold)
    }

    /// Newest first.
    pub fn versions(&self, key: &str) -> io::Result<Vec<Version>> {
        let entries = match fs::read_dir(self.folder(key)) {
            Ok(entries) => entries,
            Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(err) => return Err(err),
        };
        let mut times = Vec::new();
        for entry in entries {
            let name = entry?.file_name();
            times.extend(name.to_string_lossy().strip_suffix(".snapshot").and_then(|n| n.parse::<Moment>().ok()));
        }
        times.sort_unstable_by(|a, b| b.cmp(a));
        Ok(times.into_iter().map(|time| Version { time }).collect())
    }

    pub fn text(&self, key: &str, time: Moment) -> AppResult<String> {
        fs::read_to_string(self.file(key, time)).map_err(|e| AppError::io_at(e, "history"))
    }

    /// Whether the next save keeps what it replaces: not again so soon after the last version.
    pub fn due(&self, key: &str, now: SystemTime) -> io::Result<bool> {
        let latest = self.versions(key)?.first().map(|v| v.time);
        Ok(latest.is_none_or(|time| moment(now).saturating_sub(time) >= SPACING.as_millis() as Moment))
    }

    /// Keeps `text` as a version, unless it is empty or the same as the newest one.
    pub fn keep(&self, key: &str, text: &str, now: SystemTime) -> AppResult<()> {
        self.add(key, text, now)?;
        self.trim(key)
    }

    /// The same without deleting the oldest. Returns the version, if one was made. It is on the disk afterwards: what it
    /// is a version of may be written over next (replace.rs).
    pub fn add(&self, key: &str, text: &str, now: SystemTime) -> AppResult<Option<Moment>> {
        let at = |e| AppError::io_at(e, "history");
        let versions = self.versions(key).map_err(at)?;
        let latest = versions.first().map(|v| v.time);
        if text.is_empty() || latest.map(|time| self.text(key, time)).transpose()?.is_some_and(|last| last == text) {
            return Ok(None);
        }
        fs::create_dir_all(self.folder(key)).map_err(at)?;
        // Later than the last one even when both are kept within a millisecond.
        let time = moment(now).max(latest.map_or(0, |time| time + 1));
        // Under a name that is not listed until it is whole.
        disk::atomic_replace(&self.file(key, time), text.as_bytes(), || Ok(())).map_err(at)?;
        Ok(Some(time))
    }

    pub fn trim(&self, key: &str) -> AppResult<()> {
        for old in self.versions(key).map_err(|e| AppError::io_at(e, "history"))?.iter().skip(KEEP) {
            self.forget(key, old.time)?;
        }
        Ok(())
    }

    pub fn forget(&self, key: &str, time: Moment) -> AppResult<()> {
        fs::remove_file(self.file(key, time)).map_err(|e| AppError::io_at(e, "history"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_spaced_versions_newest_first_up_to_fifty() {
        let dir = tempfile::tempdir().unwrap();
        let history = History::open(dir.path());
        let start = UNIX_EPOCH + Duration::from_secs(1_800_000_000);
        assert!(history.due("k", start).unwrap());
        history.keep("k", "one", start).unwrap();
        history.keep("k", "", start).unwrap();
        history.keep("k", "one", start + SPACING).unwrap();
        assert_eq!(history.versions("k").unwrap().len(), 1);
        assert!(!history.due("k", start + SPACING - Duration::from_secs(1)).unwrap());
        assert!(history.due("k", start + SPACING).unwrap());
        for i in 0..60 {
            history.keep("k", &format!("v{i}"), start).unwrap();
        }
        let versions = history.versions("k").unwrap();
        assert_eq!(versions.len(), KEEP);
        assert_eq!(history.text("k", versions[0].time).unwrap(), "v59");
        assert_eq!(history.versions("other").unwrap(), []);
    }

    /// Whenever the process ends, what is listed is whole.
    #[test]
    fn a_version_is_listed_once_it_is_whole() {
        let dir = tempfile::tempdir().unwrap();
        let history = History::open(dir.path());
        let done = std::sync::atomic::AtomicBool::new(false);
        std::thread::scope(|scope| {
            scope.spawn(|| {
                for round in 0..30 {
                    history.add("k", &round.to_string().repeat(500_000), SystemTime::now()).unwrap();
                }
                done.store(true, std::sync::atomic::Ordering::Relaxed);
            });
            while !done.load(std::sync::atomic::Ordering::Relaxed) {
                if let Some(version) = history.versions("k").unwrap().first() {
                    assert!(history.text("k", version.time).unwrap().len() >= 500_000);
                }
            }
        });
        assert_eq!(history.versions("k").unwrap().len(), 30);
    }
}

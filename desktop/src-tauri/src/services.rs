//! The write services behind the commands, without Tauri: startup with the data directory lock,
//! file ownership plus disk access, recovery, and the shared store.

use crate::disk::{self, Baseline, Expected, Format, KeyLocks, Known, LineEnding, ReadResult};
use crate::error::{AppError, AppResult};
use crate::history::{History, Moment, Version};
use crate::inbox::Inbox;
use crate::lifecycle::SessionSink;
use crate::pathkey;
use crate::recovery::{RecoveryEntry, RecoveryStore};
use crate::registry::{ClaimResult, Registry, SaveAsSlot};
use crate::compare::Change;
use crate::seen::{self, Asked, Based, Restored, Seen, Undone};
use crate::session::SessionData;
use crate::store::{self, Prefs, Recent, SharedStore};
use serde::Serialize;
use serde_json::{Map, Value};
use std::collections::HashSet;
use std::fs::{self, File, OpenOptions, TryLockError};
use std::io;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

/// Held for the life of the process: `<appData>/lock`, exclusive.
pub struct DataLock(File);

impl Drop for DataLock {
    /// Closing it alone would leave it held for a moment when a program is being started just then: until that
    /// runs, it has every open file of this one.
    fn drop(&mut self) {
        if let Err(err) = self.0.unlock() {
            eprintln!("DocDazi: lock: {err}");
        }
    }
}

pub fn lock_data_dir(dir: &Path) -> AppResult<DataLock> {
    fs::create_dir_all(dir).map_err(|e| AppError::io_at(e, dir.display()))?;
    let path = dir.join("lock");
    let file = OpenOptions::new().read(true).write(true).create(true).truncate(false).open(&path).map_err(|e| AppError::io_at(e, path.display()))?;
    match file.try_lock() {
        Ok(()) => Ok(DataLock(file)),
        Err(TryLockError::WouldBlock) => Err(AppError::new("locked", format!("{} is held by another DocDazi process", path.display()))),
        Err(TryLockError::Error(err)) => Err(AppError::io_at(err, path.display())),
    }
}

/// What the app kept while it was called MD Lite CN, in a folder beside the present one. The first
/// start under the new name copies it; the old folder stays as it was.
/// What was open or recent keeps its path, so drafts in the old Recovered folder open from there.
pub fn adopt_old_data(dir: &Path) -> AppResult<()> {
    let old = dir.with_file_name("io.github.eiaao.mdlite");
    let exists = |path: &Path| path.try_exists().map_err(|e| AppError::io_at(e, path.display()));
    if exists(dir)? || !exists(&old)? {
        return Ok(());
    }
    // Held while copying, so MD Lite CN cannot change it; one that is running still has drafts to save.
    let _held = lock_data_dir(&old).map_err(|err| match err.code {
        "locked" => AppError::new("locked", "请先退出 MD Lite CN，再启动文档搭子，这样才能带过设置和标签页。\nQuit MD Lite CN first, so that its settings and tabs can come along."),
        _ => err,
    })?;
    // Under another name until it is complete: a copy cut short starts over.
    let partial = dir.with_file_name("io.github.eiaao.docdazi.partial");
    let copied = || -> io::Result<()> {
        if partial.exists() {
            fs::remove_dir_all(&partial)?;
        }
        copy_folder(&old, &partial)?;
        fs::rename(&partial, dir)
    };
    copied().map_err(|e| AppError::io_at(e, old.display()))
}

fn copy_folder(from: &Path, to: &Path) -> io::Result<()> {
    fs::create_dir_all(to)?;
    for entry in fs::read_dir(from)? {
        let entry = entry?;
        let target = to.join(entry.file_name());
        if entry.file_type()?.is_dir() {
            copy_folder(&entry.path(), &target)?;
        } else if entry.file_name() != "lock" {
            fs::copy(entry.path(), target)?;
        }
    }
    Ok(())
}

pub struct Started {
    pub lock: DataLock,
    pub services: Services,
    pub session: SessionData,
    pub recovery: Vec<RecoveryEntry>,
    /// For `forget_secrets`.
    pub secrets: Vec<String>,
}

/// Takes the lock first; nothing else in the data directory is touched without it.
pub fn start(dir: &Path) -> AppResult<Started> {
    let lock = lock_data_dir(dir)?;
    let services = Services::open(dir).map_err(|e| AppError::io_at(e, dir.display()))?;
    let session: SessionData = store::load_json(&dir.join("session.json")).map_err(|e| AppError::io_at(e, "session.json"))?;
    let recovery = services.recovery.take().map_err(|e| AppError::io_at(e, "recovery"))?;
    let tabs = session.windows.iter().flat_map(|window| window.snapshot.files());
    let drafts = recovery.iter().flat_map(|entry| [entry.record.path.clone(), entry.record.saving_as.clone()]).flatten();
    let remembered = tabs.chain(drafts).chain(session.pending_opens.iter().cloned()).chain(services.store.files()).chain(services.inbox.files());
    let secrets = remembered.filter(|path| is_secret(path)).collect();
    Ok(Started { lock, services, session, recovery, secrets })
}

/// Whether a file is one with keys, by its name in a path of any spelling.
fn is_secret(path: &str) -> bool {
    seen::is_secret(&path.replace('\\', "/"))
}

/// Under the name it was opened by, or, for a link, that of the file it leads to.
fn holds_keys(file: &pathkey::Resolved) -> bool {
    is_secret(&file.path.to_string_lossy()) || is_secret(&file.key)
}

#[derive(Debug, Serialize)]
pub struct Versions {
    /// It may hold keys: nothing is kept of it.
    pub secret: bool,
    /// Why what was kept of it earlier is still there.
    pub left: Option<String>,
    pub versions: Vec<Version>,
}

pub struct FileSink(pub PathBuf);

impl SessionSink for FileSink {
    fn write(&mut self, data: &SessionData) -> io::Result<()> {
        store::save_json(&self.0, data)
    }
}

#[derive(Debug, Serialize)]
pub struct SaveAsResult {
    pub key: String,
    pub baseline: Baseline,
}

pub struct Services {
    pub registry: Registry,
    locks: KeyLocks,
    pub recovery: RecoveryStore,
    pub store: SharedStore,
    pub history: History,
    pub seen: Seen,
    pub inbox: Inbox,
}

/// On unless it was switched off.
pub fn follows_changes(prefs: &Prefs) -> bool {
    prefs.values.get("trackChanges") != Some(&Value::Bool(false))
}

impl Services {
    pub fn open(dir: &Path) -> io::Result<Self> {
        let store = SharedStore::open(dir)?;
        let seen = Seen::open(dir, follows_changes(&store.prefs()));
        Ok(Services { registry: Registry::default(), locks: KeyLocks::default(), recovery: RecoveryStore::open(dir)?, store, history: History::open(dir), seen, inbox: Inbox::open(dir)? })
    }

    pub fn claim_open(&self, path: &str, window: &str, tab: &str, request: &str) -> AppResult<ClaimResult> {
        Ok(self.registry.claim_open(&pathkey::resolve(path)?, window, tab, request))
    }

    pub fn read_document(&self, path: &str, known: Option<&Known>) -> AppResult<ReadResult> {
        let file = pathkey::resolve(path)?;
        let lock = self.locks.get(&file.key);
        let _guard = lock.lock().expect("path lock");
        if holds_keys(&file) {
            // It opens all the same; what is left is told by `take_left`.
            let _ = self.history.clear(&file.key);
        }
        disk::read_document(&file.path, known)
    }

    pub fn versions(&self, path: &str) -> AppResult<Versions> {
        let file = pathkey::resolve(path)?;
        if holds_keys(&file) {
            let left = self.history.clear(&file.key).err().map(|err| err.to_string());
            return Ok(Versions { secret: true, left, versions: Vec::new() });
        }
        let versions = self.history.versions(&file.key).map_err(|e| AppError::io_at(e, "history"))?;
        Ok(Versions { secret: false, left: None, versions })
    }

    pub fn keep_version(&self, path: &str, text: &str) -> AppResult<()> {
        let file = pathkey::resolve(path)?;
        if holds_keys(&file) { self.history.clear(&file.key) } else { self.history.keep(&file.key, text, SystemTime::now()) }
    }

    /// Deletes the earlier versions of files with keys, kept before that was left off. The folder of a
    /// file's versions does not tell whose they are, so only files the app remembers are found:
    /// `remembered` (Started) and those in seen.rs. Paths may be on drives that take long to answer.
    pub fn forget_secrets(&self, remembered: Vec<String>) {
        match self.history.is_empty() {
            Ok(true) => return,
            Ok(false) => {}
            Err(err) => eprintln!("DocDazi: history: {err}"),
        }
        let seen = self.seen.secrets().into_iter().map(|path| path.to_string_lossy().into_owned());
        let paths: HashSet<String> = remembered.into_iter().chain(seen).collect();
        for path in paths {
            let mut keys = pathkey::keys_by_spelling(&path).unwrap_or_default();
            match pathkey::resolve(&path) {
                Ok(file) if !keys.contains(&file.key) => keys.push(file.key),
                Ok(_) => {}
                // Moved, deleted or not connected: its spelling has to do.
                Err(err) => eprintln!("DocDazi: {path}: {err}"),
            }
            for key in keys {
                // Said by `take_left`.
                let _ = self.history.clear(&key);
            }
        }
    }

    pub fn read_text(&self, path: &str) -> AppResult<String> {
        let file = pathkey::resolve(path)?;
        let lock = self.locks.get(&file.key);
        let _guard = lock.lock().expect("path lock");
        disk::read_text(&file.path)
    }

    /// Keeps the text that is there as an earlier version, then writes the file: a crash in the middle of that can leave
    /// half of each (replace.rs). When the last version is too recent, this one goes again after the save. A version
    /// that cannot be kept does not stop a save.
    fn write_keeping(&self, file: &pathkey::Resolved, text: &str, format: Format, expected: &Expected, based: Based) -> AppResult<Baseline> {
        let bytes = format.encode(text)?;
        let now = SystemTime::now();
        let report = |err: AppError| eprintln!("DocDazi: no version kept of {}: {err}", file.path.display());
        let secret = holds_keys(file);
        if secret {
            // The save goes on; what is left is told by `take_left`.
            let _ = self.history.clear(&file.key);
        }
        let due = self.history.due(&file.key, now).unwrap_or_else(|err| {
            report(err.into());
            true
        });
        // A new file, or one that is not text, has nothing to keep.
        let old = if secret { None } else { disk::read_document(&file.path, None).ok().map(|read| read.text).filter(|old| old != text) };
        let kept = old.and_then(|old| {
            self.history.add(&file.key, &old, now).unwrap_or_else(|err| {
                report(err);
                None
            })
        });
        let written = self.seen.saving(&file.path, based, Some(&bytes), || disk::write(&file.path, &bytes, expected));
        if let Some(time) = kept {
            let stays = match &written {
                Ok(_) => due,
                Err(err) => err.code == "half-written",
            };
            if stays { self.history.trim(&file.key) } else { self.history.forget(&file.key, time) }.unwrap_or_else(report);
        }
        written
    }

    #[cfg(test)]
    pub fn write_document(&self, path: &str, text: &str, format: impl Into<Format>, expected: &Expected) -> AppResult<Baseline> {
        self.write_based(path, text, format, expected, None)
    }

    /// Writes an earlier version over a file that is no text, as a crash in the middle of a save can leave it. Its lines
    /// end as those of the file. One that can be read is a conflict: it goes back in its tab, where its text is kept.
    pub fn restore_version(&self, path: &str, time: Moment) -> AppResult<()> {
        let file = pathkey::resolve(path)?;
        let there = disk::stat(&file.path)?.ok_or_else(|| AppError::conflict(None))?;
        match disk::read_document(&file.path, None) {
            Ok(_) => return Err(AppError::conflict(Some(there))),
            Err(err) if err.code == "not-text" => {}
            Err(err) => return Err(err),
        }
        let bytes = disk::read_bytes(&file.path).map_err(|e| AppError::io_at(e, path))?;
        let line_ending = if bytes.windows(2).any(|pair| pair == b"\r\n") { LineEnding::Crlf } else { LineEnding::Lf };
        self.write_based(path, &self.history.text(&file.key, time)?, line_ending, &Expected::Baseline(there), None)?;
        Ok(())
    }

    /// `based`: the hash the document was read or saved with last; without it all of the text was made here.
    pub fn write_based(&self, path: &str, text: &str, format: impl Into<Format>, expected: &Expected, based: Option<&str>) -> AppResult<Baseline> {
        let file = pathkey::resolve(path)?;
        let lock = self.locks.get(&file.key);
        let _guard = lock.lock().expect("path lock");
        let baseline = self.write_keeping(&file, text, format.into(), expected, based.map_or(Based::Own, Based::On))?;
        self.registry.refresh_id(&file.key, baseline.file_id.clone());
        Ok(baseline)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn save_as(
        &self,
        from_key: Option<&str>,
        path: &str,
        window: &str,
        tab: &str,
        text: &str,
        format: impl Into<Format>,
        expected: &Expected,
    ) -> AppResult<SaveAsResult> {
        let file = pathkey::resolve(path)?;
        let slot = self.registry.begin_save_as(&file, from_key, window, tab)?;
        let written = {
            let lock = self.locks.get(&file.key);
            let _guard = lock.lock().expect("path lock");
            self.write_keeping(&file, text, format.into(), expected, Based::Own)
        };
        match (slot, written) {
            (SaveAsSlot::Reserved { key }, Ok(baseline)) => {
                self.registry.finish_save_as(&key, from_key, window, tab, Some(baseline.file_id.clone()));
                Ok(SaveAsResult { key, baseline })
            }
            (SaveAsSlot::Own { key }, Ok(baseline)) => {
                self.registry.refresh_id(&key, baseline.file_id.clone());
                Ok(SaveAsResult { key, baseline })
            }
            (SaveAsSlot::Reserved { key }, Err(err)) => {
                self.registry.abort_save_as(&key, window, tab);
                Err(err)
            }
            (SaveAsSlot::Own { .. }, Err(err)) => Err(err),
        }
    }

    /// Puts back what was seen last in a file (seen/steps.rs); the text it has until then is kept as a version.
    pub fn restore_place(&self, asked: &Asked, place: &Change) -> AppResult<Restored> {
        self.changing(Path::new(&asked.path), |keep| self.seen.restore_place(asked, place, keep), |done| done.document.as_ref())
    }

    /// `discard` moves a file to the recycle bin and says where it is there.
    pub fn restore_file(&self, asked: &Asked, discard: impl FnOnce(&Path) -> AppResult<Option<PathBuf>>) -> AppResult<Restored> {
        self.changing(Path::new(&asked.path), |keep| self.seen.restore_file(asked, &self.inbox, keep, discard), |done| done.document.as_ref())
    }

    pub fn undo_step(&self, step: u64) -> AppResult<Undone> {
        match self.seen.file_of_step(step) {
            Some(path) => self.changing(&path, |keep| self.seen.undo_step(step, &self.inbox, keep), |undone| undone.document.as_ref()),
            None => self.seen.undo_step(step, &self.inbox, |_| Ok(())),
        }
    }

    /// Writes a file under its lock. Nothing is written when the present text cannot be kept.
    fn changing<T>(&self, path: &Path, write: impl FnOnce(&dyn Fn(&str) -> AppResult<()>) -> AppResult<T>, written: impl Fn(&T) -> Option<&ReadResult>) -> AppResult<T> {
        // The folder of one that is gone may be gone too: nobody has it open then.
        let file = match pathkey::resolve(&path.to_string_lossy()) {
            Ok(file) => file,
            Err(err) if err.code == "not-found" => return write(&|_| Ok(())),
            Err(err) => return Err(err),
        };
        let lock = self.locks.get(&file.key);
        let _guard = lock.lock().expect("path lock");
        let done = write(&|text| if holds_keys(&file) { Ok(()) } else { self.history.keep(&file.key, text, SystemTime::now()) })?;
        if let Some(document) = written(&done) {
            self.registry.refresh_id(&file.key, document.baseline.file_id.clone());
        }
        Ok(done)
    }

    pub fn stat_document(&self, path: &str) -> AppResult<Option<Baseline>> {
        disk::stat(&pathkey::normalize(path)?)
    }

    pub fn update_prefs(&self, patch: Map<String, Value>) -> AppResult<Prefs> {
        let prefs = self.store.update_prefs(patch).map_err(|e| AppError::io_at(e, "prefs.json"))?;
        self.seen.switch(follows_changes(&prefs));
        Ok(prefs)
    }

    /// Files the app makes besides documents are nobody's changes either.
    pub fn made(&self, path: &Path) -> AppResult<()> {
        self.seen.saving(path, Based::Own, None, || Ok(()))
    }

    /// The same for an image in `place`, from the document's folder.
    pub fn made_beside(&self, document: &str, place: &str) -> AppResult<()> {
        let document = pathkey::normalize(document)?;
        self.made(&pathkey::normalize(&document.with_file_name(place).to_string_lossy())?)
    }

    /// Writes the draft to Recovered and adds it to the recent files.
    pub fn preserve_draft(&self, doc_id: &str, suggested_name: &str, text: &str, now: chrono::NaiveDateTime) -> AppResult<(String, Recent)> {
        let path = self.recovery.preserve_draft(doc_id, suggested_name, text, now)?;
        let path = path.to_string_lossy().into_owned();
        let recent = self.store.add_recent(&path).map_err(|e| AppError::io_at(e, "recent.json"))?;
        Ok((path, recent))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lifecycle::Coordinator;
    use crate::folder::Names;
    use crate::session::{tests::snapshot, Debouncer, WindowLayout, SESSION_DELAY};
    use std::sync::{Arc, Mutex};

    fn p(path: &Path) -> String {
        path.to_string_lossy().into_owned()
    }

    // W7: two writes to one path at once → one after the other, the later one wins, no half file.
    /// A crash while the file is written can leave half of each text in it (replace.rs).
    #[test]
    fn the_text_from_before_is_a_version_before_the_file_is_written() {
        let dir = tempfile::tempdir().unwrap();
        let services = Services::open(&dir.path().join("data")).unwrap();
        let path = dir.path().join("a.md");
        let name = path.to_string_lossy().into_owned();
        fs::write(&path, "one").unwrap();
        let key = pathkey::resolve(&name).unwrap().key;
        let kept = || services.history.versions(&key).unwrap().iter().map(|version| services.history.text(&key, version.time).unwrap()).collect::<Vec<_>>();
        services.write_document(&name, "two", LineEnding::Lf, &Expected::Any).unwrap();
        assert_eq!(kept(), ["one"]);
        // The next save comes too soon for another version, but until it is done there is one.
        let held = OpenOptions::new().append(true).open(&path).unwrap();
        std::thread::scope(|scope| {
            let save = scope.spawn(|| services.write_document(&name, "three", LineEnding::Lf, &Expected::Any).unwrap_err().code);
            std::thread::sleep(std::time::Duration::from_millis(100));
            assert!(!save.is_finished());
            assert_eq!(kept(), ["two", "one"]);
            assert_eq!(save.join().unwrap(), "in-use");
        });
        assert_eq!(kept(), ["one"]);
        drop(held);
        services.write_document(&name, "three", LineEnding::Lf, &Expected::Any).unwrap();
        assert_eq!((kept(), fs::read_to_string(&path).unwrap().as_str()), (vec!["one".to_string()], "three"));
    }

    #[test]
    fn w7_concurrent_writes_are_serialized() {
        let dir = tempfile::tempdir().unwrap();
        let services = Arc::new(Services::open(&dir.path().join("data")).unwrap());
        let target = dir.path().join("w.md");
        let (first, second) = ("a".repeat(3_000_000), "b".repeat(3_000_000));
        // One after the other: the later one wins, and all that is ever read is whole.
        let started = Arc::new(std::sync::Barrier::new(2));
        let reader = {
            let (target, texts, started) = (target.clone(), [first.clone(), second.clone()], started.clone());
            // On a busy machine all tries of a read can meet the lock of a write (Windows).
            std::thread::spawn(move || {
                started.wait();
                loop {
                    match disk::read_document(&target, None) {
                        Ok(read) => {
                            assert!(texts.contains(&read.text), "{} long, not whole", read.text.len());
                            if read.text == texts[1] {
                                return;
                            }
                        }
                        Err(err) => assert!(["not-found", "in-use"].contains(&err.code), "{err}"),
                    }
                }
            })
        };
        started.wait();
        let t1 = {
            let (services, target, text) = (services.clone(), p(&target), first.clone());
            std::thread::spawn(move || services.write_document(&target, &text, LineEnding::Lf, &Expected::Any).unwrap())
        };
        std::thread::sleep(std::time::Duration::from_millis(5));
        let t2 = {
            let (services, target, text) = (services.clone(), p(&target), second.clone());
            std::thread::spawn(move || services.write_document(&target, &text, LineEnding::Lf, &Expected::Any).unwrap())
        };
        let (b1, b2) = (t1.join().unwrap(), t2.join().unwrap());
        reader.join().unwrap();
        assert_eq!(fs::read_to_string(&target).unwrap(), second);
        assert_eq!((b1.hash, b2.hash), (disk::hash(first.as_bytes()), disk::hash(second.as_bytes())));
        let leftovers: Vec<_> = fs::read_dir(dir.path()).unwrap().filter(|e| e.as_ref().unwrap().file_name().to_string_lossy().ends_with(".docdazi-tmp")).collect();
        assert!(leftovers.is_empty());

        // While the key's lock is held (an earlier write in progress), a write waits for it.
        let key = pathkey::resolve(&p(&target)).unwrap().key;
        let lock = services.locks.get(&key);
        let guard = lock.lock().unwrap();
        let waiting = {
            let (services, target) = (services.clone(), p(&target));
            std::thread::spawn(move || services.write_document(&target, "third", LineEnding::Lf, &Expected::Any).unwrap())
        };
        std::thread::sleep(std::time::Duration::from_millis(200));
        assert_eq!(fs::read_to_string(&target).unwrap(), second, "the write ran without the key's lock");
        drop(guard);
        waiting.join().unwrap();
        assert_eq!(fs::read_to_string(&target).unwrap(), "third");
    }

    /// What a crash in the middle of a save leaves need not be text.
    #[test]
    fn a_version_goes_over_a_file_that_is_no_text() {
        let dir = tempfile::tempdir().unwrap();
        let services = Services::open(&dir.path().join("data")).unwrap();
        let path = dir.path().join("a.md");
        let name = p(&path);
        services.write_document(&name, "one\ntwo\n", LineEnding::Crlf, &Expected::Absent).unwrap();
        services.write_document(&name, "new\n", LineEnding::Crlf, &Expected::Any).unwrap();
        let time = services.versions(&name).unwrap().versions[0].time;
        // Its text would not be kept.
        assert_eq!(services.restore_version(&name, time).unwrap_err().code, "conflict");
        fs::write(&path, b"ne\0\0\r\n\xff").unwrap();
        assert_eq!(disk::read_document(&path, None).unwrap_err().code, "not-text");
        services.restore_version(&name, time).unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "one\r\ntwo\r\n");
    }

    // 3.4: a save keeps the text it replaces, once every few minutes; a refused one keeps nothing.
    #[test]
    fn saves_keep_earlier_versions() {
        let dir = tempfile::tempdir().unwrap();
        let services = Services::open(&dir.path().join("data")).unwrap();
        let path = p(&dir.path().join("a.md"));
        let versions = || services.history.versions(&pathkey::resolve(&path).unwrap().key).unwrap();
        services.write_document(&path, "first", LineEnding::Lf, &Expected::Absent).unwrap();
        services.write_document(&path, "x", LineEnding::Lf, &Expected::Absent).unwrap_err();
        assert!(versions().is_empty());
        services.write_document(&path, "second", LineEnding::Lf, &Expected::Any).unwrap();
        services.write_document(&path, "third", LineEnding::Lf, &Expected::Any).unwrap();
        let kept = versions();
        assert_eq!(kept.len(), 1);
        assert_eq!(services.history.text(&pathkey::resolve(&path).unwrap().key, kept[0].time).unwrap(), "first");
    }

    // Before each write of a restore, and before each that takes one back, the present text is kept as a version.
    #[test]
    fn restoring_keeps_versions_and_the_tab_keeps_its_file() {
        let dir = tempfile::tempdir().unwrap();
        let services = Services::open(&dir.path().join("data")).unwrap();
        let work = dir.path().join("work");
        fs::create_dir(&work).unwrap();
        let path = p(&work.join("a.md"));
        fs::write(&path, "one\n\ntwo\n").unwrap();
        let names = Names { extensions: vec!["md".into()], names: vec![], prefixes: vec![], generated: vec![] };
        let list = || services.seen.unlooked(&p(&work), &names).unwrap().files;
        assert!(list().is_empty());
        fs::write(&path, "ONE\n\nTWO\n").unwrap();
        list();
        assert!(matches!(services.claim_open(&path, "w", "t", "r").unwrap(), ClaimResult::Claimed { .. }));
        let key = pathkey::resolve(&path).unwrap().key;
        services.registry.commit_open(&key, "r").unwrap();
        let ask = || Asked { folder: p(&work), path: path.clone(), hash: Some(disk::hash(&fs::read(&path).unwrap())), encoding: None, state: None };
        let place = Change { start: 0, end: 1, old_start: 0, old_end: 1 };
        let first = services.restore_place(&ask(), &place).unwrap();
        let second = services.restore_file(&ask(), |_| Ok(None)).unwrap();
        services.undo_step(second.step).unwrap();
        services.undo_step(first.step).unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "ONE\n\nTWO\n");
        let kept: Vec<String> = services.history.versions(&key).unwrap().iter().map(|v| services.history.text(&key, v.time).unwrap()).collect();
        assert_eq!(kept, ["one\n\nTWO\n", "one\n\ntwo\n", "one\n\nTWO\n", "ONE\n\nTWO\n"]);
        // Another spelling of the path still finds the tab.
        fs::hard_link(&path, work.join("link.md")).unwrap();
        assert!(matches!(services.claim_open(&p(&work.join("link.md")), "w", "t2", "r2").unwrap(), ClaimResult::Owned { .. }));
        // Nothing is written when it cannot be kept.
        let history = dir.path().join("data/history");
        fs::remove_dir_all(&history).unwrap();
        fs::write(&history, "").unwrap();
        services.restore_place(&ask(), &place).unwrap_err();
        assert_eq!(fs::read_to_string(&path).unwrap(), "ONE\n\nTWO\n");
    }

    /// Everything in a folder as one text; the lock is held, and empty.
    fn all_in(dir: &Path) -> String {
        fs::read_dir(dir).unwrap().map(|entry| entry.unwrap().path()).filter(|path| !path.ends_with("lock")).map(|path| if path.is_dir() { all_in(&path) } else { String::from_utf8_lossy(&fs::read(path).unwrap()).into_owned() }).collect()
    }

    // Of a file with keys no earlier version is kept, whichever way it is written.
    #[test]
    fn saves_keep_nothing_of_a_file_with_keys() {
        let dir = tempfile::tempdir().unwrap();
        let data = dir.path().join("data");
        let services = Services::open(&data).unwrap();
        for name in [".env", "Secret plan.md", "id_rsa"] {
            let path = p(&dir.path().join(name));
            // As Windows and as web views write it.
            for path in [path.clone(), path.replace('\\', "/")] {
                services.write_document(&path, "PASSWORD=hunter1\n", LineEnding::Lf, &Expected::Any).unwrap();
                services.write_document(&path, "PASSWORD=hunter2\n", LineEnding::Lf, &Expected::Any).unwrap();
            }
            services.save_as(None, &path, "doc-1", "t1", "PASSWORD=hunter3\n", LineEnding::Lf, &Expected::Any).unwrap();
        }
        services.keep_version(&p(&dir.path().join(".env")), "PASSWORD=hunter4\n").unwrap();
        assert!(!all_in(&data).contains("hunter"));
        assert!(services.versions(&p(&dir.path().join(".env"))).unwrap().secret);
    }

    /// What was kept of `path` before files with keys were left out.
    fn kept_before(services: &Services, path: &str) {
        services.history.keep(&pathkey::resolve(path).unwrap().key, "PASSWORD=hunter1\n", SystemTime::now()).unwrap();
    }

    /// A program that is being started has every open file of this one until it runs.
    #[cfg(unix)]
    #[test]
    fn the_data_is_free_as_soon_as_it_is_let_go() {
        use std::sync::atomic::{AtomicBool, Ordering};
        let dir = tempfile::tempdir().unwrap();
        let done = AtomicBool::new(false);
        let held = std::thread::scope(|scope| {
            for _ in 0..4 {
                scope.spawn(|| while !done.load(Ordering::Relaxed) { std::process::Command::new("true").status().unwrap(); });
            }
            let held = (0..5000).filter(|_| lock_data_dir(dir.path()).is_err()).count();
            done.store(true, Ordering::Relaxed);
            held
        });
        assert_eq!(held, 0);
    }

    #[test]
    fn what_was_kept_of_files_with_keys_goes_at_the_start() {
        let dir = tempfile::tempdir().unwrap();
        let (data, work) = (dir.path().join("data"), dir.path().join("Work"));
        // Its folder only has a name that sounds like keys.
        let plain = work.join("Secrets").join("plan.md");
        fs::create_dir_all(work.join("Secrets")).unwrap();
        fs::create_dir_all(work.join("gone")).unwrap();
        let file = |name: &str| p(&work.join(name));
        let names = ["recent.pem", "favorite.key", "read.pfx", "Folder-Secret.md", "tab.env.secret", ".env.pending", ".env.draft", ".env.saving", ".env.remark", ".env", ".env.deleted", "gone/id_rsa"];
        {
            let services = Services::open(&data).unwrap();
            for name in names {
                fs::write(file(name), "x").unwrap();
                kept_before(&services, &file(name));
            }
            services.write_document(&p(&plain), "first", LineEnding::Lf, &Expected::Any).unwrap();
            services.write_document(&p(&plain), "second", LineEnding::Lf, &Expected::Any).unwrap();
            services.store.add_recent(&file("recent.pem").replace('\\', "/")).unwrap();
            services.store.add_recent(&p(&plain)).unwrap();
            services.store.toggle_favorite(&file("favorite.key")).unwrap();
            services.store.remember_position(&file("read.pfx"), 4.0).unwrap();
            services.store.add_recent_folder(&p(&work)).unwrap();
            services.store.remember_folder_tabs(&p(&work), snapshot(&[("t", Some(&file("Folder-Secret.md")))])).unwrap();
            let record = |id: &str, path: Option<String>, saving_as: Option<String>| crate::recovery::RecoveryRecord {
                doc_id: format!("{id}1111111-0000-4000-8000-000000000000"), tab_id: "t".into(), window_label: "doc-1".into(), path, origin: "file".into(), kind: "text".into(),
                baseline_hash: None, saving_as, text: "draft".into(), version: 1, time: 1.into(),
            };
            services.recovery.write(&record("1", Some(file(".env.draft")), None)).unwrap();
            services.recovery.write(&record("2", None, Some(file(".env.saving")))).unwrap();
            services.inbox.begin(&file(".env.remark"), "x", crate::place::Place::default()).unwrap();
            // Seen in the folder; one is deleted by now, and so is the folder of another.
            let names = Names { extensions: vec!["md".into()], names: Vec::new(), prefixes: vec![".env".into(), "id_rsa".into()], generated: Vec::new() };
            services.seen.unlooked(&p(&work), &names).unwrap();
            fs::remove_file(file(".env.deleted")).unwrap();
            fs::remove_dir_all(work.join("gone")).unwrap();
        }
        let window = WindowLayout { label: "doc-1".into(), seq: 1, snapshot: snapshot(&[("t", Some(&file("tab.env.secret")))]) };
        store::save_json(&data.join("session.json"), &SessionData { windows: vec![window], pending_opens: vec![file(".env.pending")] }).unwrap();
        // Of a file nothing names any more: whose it is cannot be told, so it stays.
        let unknown = data.join("history").join("0".repeat(32));
        fs::create_dir(&unknown).unwrap();
        fs::write(unknown.join("1.snapshot"), "whose").unwrap();
        assert_eq!(fs::read_dir(data.join("history")).unwrap().count(), names.len() + 2);

        let started = start(&data).unwrap();
        started.services.forget_secrets(started.secrets);
        assert!(!all_in(&data).contains("hunter"));
        assert_eq!(started.services.history.take_left(), [""; 0]);
        let kept = started.services.versions(&p(&plain)).unwrap();
        assert_eq!((kept.secret, kept.versions.len()), (false, 1));
        assert_eq!(started.services.history.text(&pathkey::resolve(&p(&plain)).unwrap().key, kept.versions[0].time).unwrap(), "first");
        assert_eq!(fs::read_dir(data.join("history")).unwrap().count(), 2);
    }

    #[test]
    fn what_was_kept_of_a_file_with_keys_goes_when_it_is_used() {
        let dir = tempfile::tempdir().unwrap();
        let data = dir.path().join("data");
        let services = Services::open(&data).unwrap();
        let path = p(&dir.path().join(".env"));
        fs::write(&path, "x").unwrap();
        let uses: [&dyn Fn(); 4] = [
            &|| drop(services.read_document(&path, None).unwrap()),
            &|| drop(services.write_document(&path, "y", LineEnding::Lf, &Expected::Any).unwrap()),
            &|| drop(services.versions(&path).unwrap()),
            &|| services.keep_version(&path, "z").unwrap(),
        ];
        for (i, used) in uses.iter().enumerate() {
            kept_before(&services, &path);
            assert!(all_in(&data).contains("hunter"));
            used();
            assert!(!all_in(&data).contains("hunter"), "{i}");
        }
    }

    // Held by another program: the others go, the file opens and saves, and what stays is said, once.
    #[cfg(windows)]
    #[test]
    fn what_cannot_be_deleted_is_said() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = tempfile::tempdir().unwrap();
        let data = dir.path().join("data");
        let services = Services::open(&data).unwrap();
        let path = p(&dir.path().join(".env"));
        fs::write(&path, "x").unwrap();
        let key = pathkey::resolve(&path).unwrap().key;
        for text in ["PASSWORD=hunter1", "PASSWORD=hunter2", "PASSWORD=hunter3"] {
            services.history.keep(&key, text, SystemTime::now()).unwrap();
        }
        let folder = fs::read_dir(data.join("history")).unwrap().next().unwrap().unwrap().path();
        let held = OpenOptions::new().read(true).share_mode(1).open(folder.join(format!("{}.snapshot", services.history.versions(&key).unwrap()[1].time))).unwrap();
        services.forget_secrets(vec![path.clone()]);
        assert_eq!(fs::read_dir(&folder).unwrap().count(), 1);
        services.read_document(&path, None).unwrap();
        services.write_document(&path, "y", LineEnding::Lf, &Expected::Any).unwrap();
        let left = services.history.take_left();
        assert!(left.len() == 1 && left[0].contains(".env"), "{left:?}");
        assert!(services.versions(&path).unwrap().left.is_some());
        assert_eq!(services.history.take_left(), [""; 0]);
        drop(held);
        assert!(services.versions(&path).unwrap().left.is_none());
        assert!(!folder.exists());
    }

    // O3 end to end: save-as onto a path that is being opened is busy; a landed save-as frees the old key.
    #[test]
    fn o3_save_as_through_services() {
        let dir = tempfile::tempdir().unwrap();
        let services = Services::open(&dir.path().join("data")).unwrap();
        let (a, b) = (p(&dir.path().join("a.md")), p(&dir.path().join("b.md")));
        fs::write(&a, "A").unwrap();
        let ClaimResult::Claimed { key: a_key } = services.claim_open(&a, "doc-1", "t1", "r1").unwrap() else { panic!() };
        services.registry.commit_open(&a_key, "r1").unwrap();

        let ClaimResult::Claimed { .. } = services.claim_open(&b, "doc-2", "t2", "r2").unwrap() else { panic!() };
        let err = services.save_as(Some(&a_key), &b, "doc-1", "t1", "x", LineEnding::Lf, &Expected::Absent).unwrap_err();
        assert_eq!(err.code, "busy");
        assert!(!Path::new(&b).exists());

        let c = p(&dir.path().join("c.md"));
        let saved = services.save_as(Some(&a_key), &c, "doc-1", "t1", "x", LineEnding::Lf, &Expected::Absent).unwrap();
        assert!(matches!(services.claim_open(&a, "doc-3", "t3", "r3").unwrap(), ClaimResult::Claimed { .. }));
        assert!(matches!(services.claim_open(&c, "doc-3", "t3", "r4").unwrap(), ClaimResult::Owned { .. }));
        // Saving again after the replace still finds the owner (the key does not change).
        services.write_document(&c, "y", LineEnding::Lf, &Expected::Baseline(saved.baseline)).unwrap();
        assert!(matches!(services.claim_open(&c, "doc-3", "t3", "r5").unwrap(), ClaimResult::Owned { .. }));

        // A failed save-as takes its reservation back.
        let d = p(&dir.path().join("d.md"));
        fs::write(&d, "exists").unwrap();
        let err = services.save_as(Some(&saved.key), &d, "doc-1", "t1", "x", LineEnding::Lf, &Expected::Absent).unwrap_err();
        assert_eq!(err.code, "conflict");
        assert!(matches!(services.claim_open(&d, "doc-3", "t3", "r6").unwrap(), ClaimResult::Claimed { .. }));
    }

    // C7: two drafts with the same name in the same second → two files, both in the recent list.
    #[test]
    fn c7_same_name_same_second_drafts() {
        let dir = tempfile::tempdir().unwrap();
        let services = Services::open(dir.path()).unwrap();
        let now = chrono::NaiveDate::from_ymd_opt(2026, 12, 21).unwrap().and_hms_opt(10, 30, 5).unwrap();
        let (one, _) = services.preserve_draft("11111111-0000-4000-8000-000000000000", "Note", "first", now).unwrap();
        let (two, recent) = services.preserve_draft("22222222-0000-4000-8000-000000000000", "Note", "second", now).unwrap();
        assert_ne!(one, two);
        assert!(one.ends_with("Note 2026-12-21 10-30-05 11111111.md"), "{one}");
        assert_eq!(fs::read_to_string(&one).unwrap(), "first");
        assert_eq!(fs::read_to_string(&two).unwrap(), "second");
        assert_eq!(recent.files, [two.clone(), one.clone()]);
        // Even the same document twice in one second gets a second file.
        let (three, _) = services.preserve_draft("22222222-0000-4000-8000-000000000000", "Note", "third", now).unwrap();
        assert!(three.ends_with("22222222 2.md"), "{three}");
    }

    // B1: with the data directory locked, a second start initializes nothing.
    #[test]
    fn b1_locked_data_dir_starts_no_services() {
        let dir = tempfile::tempdir().unwrap();
        let data = dir.path().join("data");
        let first = start(&data).unwrap();
        let before: Vec<_> = fs::read_dir(&data).unwrap().map(|e| e.unwrap().file_name()).collect();
        let err = start(&data).err().expect("second start must fail");
        assert_eq!(err.code, "locked");
        let after: Vec<_> = fs::read_dir(&data).unwrap().map(|e| e.unwrap().file_name()).collect();
        assert_eq!(before, after);

        let empty = dir.path().join("fresh");
        let held = lock_data_dir(&empty).unwrap();
        assert!(start(&empty).is_err());
        let names: Vec<_> = fs::read_dir(&empty).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
        assert_eq!(names, ["lock"], "no recovery folder, session or prefs written");
        drop(held);
        drop(first);
        assert!(start(&empty).is_ok(), "lock is released with its holder");
    }

    // The first start under the new name takes the old data along, once, and leaves it where it was.
    #[test]
    fn old_data_is_copied_once() {
        let dir = tempfile::tempdir().unwrap();
        let (old, new) = (dir.path().join("io.github.eiaao.mdlite"), dir.path().join("io.github.eiaao.docdazi"));
        adopt_old_data(&new).unwrap();
        assert!(!new.exists(), "nothing to take along");

        fs::create_dir_all(old.join("history/a")).unwrap();
        fs::write(old.join("prefs.json"), "old").unwrap();
        fs::write(old.join("history/a/1"), "text").unwrap();
        let running = lock_data_dir(&old).unwrap();
        assert_eq!(adopt_old_data(&new).unwrap_err().code, "locked");
        assert!(!new.exists());
        drop(running);

        // Left by a copy that was cut short.
        fs::create_dir(new.with_file_name("io.github.eiaao.docdazi.partial")).unwrap();
        fs::write(new.with_file_name("io.github.eiaao.docdazi.partial").join("stale"), "").unwrap();
        adopt_old_data(&new).unwrap();
        assert_eq!(fs::read_to_string(new.join("history/a/1")).unwrap(), "text");
        assert!(!new.join("stale").exists() && !new.join("lock").exists());
        assert_eq!(fs::read_to_string(old.join("prefs.json")).unwrap(), "old");

        fs::write(new.join("prefs.json"), "new").unwrap();
        adopt_old_data(&new).unwrap();
        assert_eq!(fs::read_to_string(new.join("prefs.json")).unwrap(), "new");
    }

    // S4: a layout change reaches session.json about 1.5 s later, without quitting.
    #[test]
    fn s4_layout_written_after_debounce() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("session.json");
        let coordinator = Arc::new(Mutex::new(Coordinator::new(FileSink(file.clone()), SessionData::default(), Vec::new())));
        coordinator.lock().unwrap().window_created("doc-1");
        let job = coordinator.clone();
        let debouncer = Debouncer::spawn(SESSION_DELAY, move || job.lock().unwrap().flush_session().unwrap());
        let effects = coordinator.lock().unwrap().report_layout("doc-1", 1, snapshot(&[("t", Some("/a.md"))]));
        assert!(!effects.is_empty());
        debouncer.poke();
        std::thread::sleep(SESSION_DELAY / 2);
        assert!(!file.exists(), "not before the delay");
        std::thread::sleep(SESSION_DELAY);
        let written: SessionData = serde_json::from_slice(&fs::read(&file).unwrap()).unwrap();
        assert_eq!(written.windows[0].snapshot.panes[0].tabs[0].path.as_deref(), Some("/a.md"));
    }
}

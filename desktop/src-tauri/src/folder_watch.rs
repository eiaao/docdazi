//! `watch_folder`: tells a window that something in its working folder changed, so that the tree and
//! the Git letters follow what other programs do. What changed is not said: the folder is read again.
//!
//! Changes that come close together are told once. Inside generated folders (`node_modules`, `dist`)
//! they are told only when the writing is over. Of what Git writes, only what the letters depend on
//! counts; reading the state writes nothing there (git.rs), so telling never causes another change.
//! From folders in WSL nothing is heard: there a change is assumed every few seconds.

use crate::error::{AppError, AppResult};
use crate::git;
use crate::pathkey;
use notify::{RecommendedWatcher, RecursiveMode, Watcher as _};
use serde::Serialize;
use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

/// Told this long after the last change of a burst,
const SETTLE: Duration = Duration::from_millis(200);
/// but not later than this after its first.
const LONGEST: Duration = Duration::from_secs(1);
/// How long generated folders must have been still.
const STILL: Duration = Duration::from_secs(2);
const WSL_POLL: Duration = Duration::from_secs(5);

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct FolderChanged {
    pub path: String,
    /// Files, not only Git's index or branches.
    pub files: bool,
    /// Git's index or branches: something was staged, committed or checked out.
    pub git: bool,
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum Change {
    Files,
    Generated,
    Git,
    /// More changed at once than the system could list.
    Unknown,
}

struct Places {
    root: PathBuf,
    generated: Vec<String>,
    /// Where Git keeps its records, when that is not inside `root`.
    git: OnceLock<Vec<PathBuf>>,
}

/// `path` is relative to a `.git` folder. The names are those of the files the state of the tree depends on.
fn is_git_state(path: &Path) -> bool {
    if path.extension().is_some_and(|e| e == "lock") {
        return false;
    }
    // Branches are files, or in tables of their own.
    path.starts_with("refs") || path.starts_with("reftable") || ["index", "HEAD", "packed-refs", "info/exclude"].iter().any(|name| path == Path::new(name))
}

impl Places {
    fn change(&self, path: &Path) -> Option<Change> {
        for dir in self.git.get().into_iter().flatten() {
            if let Ok(inside) = path.strip_prefix(dir) {
                if inside.as_os_str().is_empty() {
                    return Some(Change::Git);
                }
                return is_git_state(inside).then_some(Change::Git);
            }
        }
        let inside = path.strip_prefix(&self.root).ok()?;
        // Windows names the folder itself when its list of changes was full.
        if inside.as_os_str().is_empty() {
            return Some(Change::Unknown);
        }
        let parts: Vec<Component> = inside.components().collect();
        if let Some(at) = parts.iter().position(|part| part.as_os_str() == ".git") {
            return is_git_state(&parts[at + 1..].iter().collect::<PathBuf>()).then_some(Change::Git);
        }
        let generated = parts.iter().any(|part| self.generated.iter().any(|name| part.as_os_str() == name.as_str()));
        Some(if generated { Change::Generated } else { Change::Files })
    }
}

/// Changes of one sort that were not told yet: when the first and the last came.
#[derive(Clone, Copy)]
struct Burst(Instant, Instant);

fn add(burst: &mut Option<Burst>, now: Instant) {
    *burst = Some(Burst(burst.map_or(now, |b| b.0), now));
}

/// Runs until the watcher is dropped. `poll`: how often to tell of a change without having heard of one.
fn report(changes: &mpsc::Receiver<Change>, path: &str, poll: Option<Duration>, tell: impl Fn(FolderChanged)) {
    let (mut files, mut git, mut generated) = (None, None, None);
    let mut told = Instant::now();
    loop {
        let soon = [files, git].into_iter().flatten().map(|Burst(first, last)| (last + SETTLE).min(first + LONGEST));
        let due = soon.chain(generated.map(|Burst(_, last)| last + STILL)).chain(poll.map(|poll| told + poll)).min();
        let change = match due {
            Some(due) => changes.recv_timeout(due.saturating_duration_since(Instant::now())),
            None => changes.recv().map_err(RecvTimeoutError::from),
        };
        match change {
            Ok(first) => {
                let now = Instant::now();
                for change in std::iter::once(first).chain(changes.try_iter()) {
                    match change {
                        Change::Files => add(&mut files, now),
                        Change::Generated => add(&mut generated, now),
                        Change::Git => add(&mut git, now),
                        Change::Unknown => {
                            add(&mut files, now);
                            add(&mut git, now);
                        }
                    }
                }
            }
            Err(RecvTimeoutError::Disconnected) => return,
            Err(RecvTimeoutError::Timeout) => {
                let still = generated.is_some_and(|Burst(_, last)| last.elapsed() >= STILL);
                let polled = poll.is_some_and(|poll| told.elapsed() >= poll);
                told = Instant::now();
                tell(FolderChanged { path: path.to_string(), files: files.is_some() || still || polled, git: git.is_some() || polled });
                (files, git) = (None, None);
                if still {
                    generated = None;
                }
            }
        }
    }
}

/// The folder each window watches. Dropping a watcher ends it.
#[derive(Default)]
pub struct FolderWatches(Mutex<HashMap<String, RecommendedWatcher>>);

impl FolderWatches {
    /// In place of the folder the window watched before. `tell` runs on a thread of its own.
    pub fn watch(&self, window: &str, path: &str, generated: Vec<String>, tell: impl Fn(FolderChanged) + Send + 'static) -> AppResult<()> {
        self.unwatch(window);
        let failed = |e: notify::Error| AppError::new("io", format!("{path}: {e}"));
        let places = Arc::new(Places { root: PathBuf::from(path), generated, git: OnceLock::new() });
        let (changed, changes) = mpsc::channel();
        let seen = places.clone();
        let again = changed.clone();
        let mut watcher = notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
            let found: Vec<Change> = match event {
                Ok(event) if event.need_rescan() => vec![Change::Unknown],
                Ok(event) if event.kind.is_access() => return,
                Ok(event) => event.paths.iter().filter_map(|path| seen.change(path)).collect(),
                Err(err) => return eprintln!("DocDazi: folder watcher: {err}"),
            };
            for change in found {
                // Fails only when the reporting thread is gone, which ends with the watcher.
                let _ = changed.send(change);
            }
        })
        .map_err(failed)?;
        watcher.watch(&places.root, RecursiveMode::Recursive).map_err(failed)?;
        let told = path.to_string();
        let poll = pathkey::is_in_wsl(&places.root).then_some(WSL_POLL);
        std::thread::spawn(move || report(&changes, &told, poll, tell));
        // A folder inside a repository, a linked work tree and a submodule have Git's records elsewhere.
        let elsewhere: Vec<PathBuf> = git::records(&places.root)?.into_iter().filter(|dir| !dir.starts_with(&places.root)).collect();
        if !elsewhere.is_empty() {
            places.git.set(elsewhere.clone()).expect("set once");
            for dir in &elsewhere {
                watcher.watch(dir, RecursiveMode::Recursive).map_err(failed)?;
            }
            // They may have changed before they were watched.
            let _ = again.send(Change::Git);
        }
        drop(again);
        self.0.lock().expect("folder watches").insert(window.to_string(), watcher);
        Ok(())
    }

    pub fn unwatch(&self, window: &str) {
        self.0.lock().expect("folder watches").remove(window);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::git::FileState;
    use std::fs;
    use std::process::Command;

    fn git(folder: &Path, args: &[&str]) {
        let output = Command::new("git").env("GIT_CONFIG_GLOBAL", "/dev/null").arg("-C").arg(folder).args(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "core.autocrlf=false"]).args(args).output().unwrap();
        assert!(output.status.success(), "{args:?}: {}", String::from_utf8_lossy(&output.stderr));
    }

    struct Watching {
        told: mpsc::Receiver<FolderChanged>,
        _watches: FolderWatches,
    }

    fn watching(folder: &Path) -> Watching {
        let watches = FolderWatches::default();
        let (tx, told) = mpsc::channel();
        watches.watch("doc-a", &folder.to_string_lossy(), vec!["node_modules".into(), "dist".into(), ".git".into()], move |change| tx.send(change).unwrap_or(())).unwrap();
        // What was written just before may still be on its way.
        while told.recv_timeout(Duration::from_millis(700)).is_ok() {}
        Watching { told, _watches: watches }
    }

    impl Watching {
        fn next(&self) -> FolderChanged {
            self.told.recv_timeout(Duration::from_secs(5)).expect("the change is told")
        }

        fn silent(&self, time: Duration) {
            assert_eq!(self.told.recv_timeout(time), Err(RecvTimeoutError::Timeout));
        }

        /// Until nothing more is told; whether files and whether Git's records were among it.
        fn all(&self) -> (bool, bool) {
            let first = self.next();
            let mut all = (first.files, first.git);
            while let Ok(more) = self.told.recv_timeout(Duration::from_millis(700)) {
                all = (all.0 || more.files, all.1 || more.git);
            }
            all
        }
    }

    #[test]
    fn files_made_changed_renamed_and_deleted_anywhere_inside_are_told() {
        let dir = tempfile::tempdir().unwrap();
        fs::create_dir_all(dir.path().join("a/b")).unwrap();
        let watching = watching(dir.path());
        let file = dir.path().join("a/b/note.md");
        fs::write(&file, "one").unwrap();
        assert_eq!(watching.all(), (true, false));
        fs::write(&file, "two").unwrap();
        assert_eq!(watching.all(), (true, false));
        fs::rename(&file, dir.path().join("a/b/other.md")).unwrap();
        assert_eq!(watching.all(), (true, false));
        fs::remove_file(dir.path().join("a/b/other.md")).unwrap();
        assert_eq!(watching.all(), (true, false));
        watching.silent(Duration::from_millis(500));
    }

    #[test]
    fn a_burst_is_told_once_or_a_few_times() {
        let dir = tempfile::tempdir().unwrap();
        let watching = watching(dir.path());
        let start = Instant::now();
        for i in 0..400 {
            fs::write(dir.path().join(format!("{i}.md")), "x").unwrap();
        }
        // One for each second it took, and one at the end.
        let most = start.elapsed().as_secs() + 2;
        let mut told = 0;
        while watching.told.recv_timeout(Duration::from_secs(2)).is_ok() {
            told += 1;
        }
        assert!((1..=most).contains(&told), "told {told} times, at most {most}");
    }

    #[test]
    fn a_flood_in_generated_folders_is_told_once_it_is_over() {
        let dir = tempfile::tempdir().unwrap();
        let folder = dir.path().join("node_modules");
        fs::create_dir(&folder).unwrap();
        let watching = watching(dir.path());
        let start = Instant::now();
        let mut early = 0;
        // Few enough at a time for the system to list them all.
        while start.elapsed() < Duration::from_millis(2500) {
            for i in 0..20 {
                fs::write(folder.join(format!("{i}.js")), "x").unwrap();
            }
            std::thread::sleep(Duration::from_millis(50));
            early += watching.told.try_iter().count();
        }
        assert_eq!(early, 0);
        assert!(watching.next().files);
        // A file outside them does not wait.
        fs::write(folder.join("more.js"), "x").unwrap();
        fs::write(dir.path().join("note.md"), "x").unwrap();
        let start = Instant::now();
        assert!(watching.next().files);
        assert!(start.elapsed() < STILL);
    }

    #[test]
    fn where_nothing_is_heard_a_change_is_told_every_so_often() {
        assert!(pathkey::is_in_wsl(Path::new(r"\\wsl.localhost\Ubuntu\home\me")) && pathkey::is_in_wsl(Path::new(r"\\wsl$\Ubuntu\home")));
        assert!(!pathkey::is_in_wsl(Path::new(r"\\server\share")) && !pathkey::is_in_wsl(Path::new(r"D:\wsl.localhost")));
        let (_changed, changes) = mpsc::channel();
        let (tx, told) = mpsc::channel();
        std::thread::spawn(move || report(&changes, "p", Some(Duration::from_millis(50)), move |change| tx.send(change).unwrap_or(())));
        for _ in 0..3 {
            assert_eq!(told.recv_timeout(Duration::from_secs(5)).unwrap(), FolderChanged { path: "p".into(), files: true, git: true });
        }
    }

    /// With a real repository: the state as it is read after each change is told.
    #[test]
    fn staging_and_committing_elsewhere_are_told_and_reading_the_state_is_not() {
        let dir = tempfile::tempdir().unwrap();
        git(dir.path(), &["init", "-q"]);
        let file = dir.path().join("note.md");
        let watching = watching(dir.path());
        let state = || git::status(dir.path()).unwrap().unwrap().entries.get("note.md").copied();
        fs::write(&file, "one").unwrap();
        assert!(watching.all().0);
        assert_eq!(state(), Some(FileState::Untracked));
        // No loop: this wrote nothing that counts.
        watching.silent(Duration::from_millis(1500));
        git(dir.path(), &["add", "note.md"]);
        assert_eq!(watching.all(), (false, true));
        assert_eq!(state(), Some(FileState::Added));
        git(dir.path(), &["commit", "-qm", "one"]);
        assert_eq!(watching.all(), (false, true));
        assert_eq!(state(), None);
        fs::write(&file, "two").unwrap();
        assert!(watching.all().0);
        assert_eq!(state(), Some(FileState::Modified));
        watching.silent(Duration::from_millis(1500));
        // Only the branch moves.
        git(dir.path(), &["commit", "-qam", "two"]);
        watching.all();
        git(dir.path(), &["reset", "-q", "--soft", "HEAD~1"]);
        assert_eq!(watching.all(), (false, true));
        assert_eq!(state(), Some(FileState::Modified));
    }

    #[test]
    fn a_folder_inside_a_repository_and_a_linked_work_tree_follow_git_too() {
        let dir = tempfile::tempdir().unwrap();
        let (main, linked) = (dir.path().join("main"), dir.path().join("linked"));
        fs::create_dir_all(main.join("docs")).unwrap();
        fs::write(main.join("docs/a.md"), "a").unwrap();
        git(&main, &["init", "-q"]);
        git(&main, &["add", "."]);
        git(&main, &["commit", "-qm", "init"]);
        git(&main, &["worktree", "add", "-q", &linked.to_string_lossy()]);
        for folder in [main.join("docs"), linked.join("docs")] {
            let watching = watching(&folder);
            fs::write(folder.join("a.md"), "changed").unwrap();
            assert_eq!(watching.all(), (true, false), "{folder:?}");
            git(&folder, &["add", "a.md"]);
            assert_eq!(watching.all(), (false, true), "{folder:?}");
            git(&folder, &["commit", "-qm", "changed"]);
            assert_eq!(watching.all(), (false, true), "{folder:?}");
        }
    }

    #[test]
    fn a_window_watches_one_folder_at_a_time() {
        let (one, two) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        let watches = FolderWatches::default();
        let (tx, told) = mpsc::channel();
        for dir in [&one, &two] {
            let tx = tx.clone();
            watches.watch("doc-a", &dir.path().to_string_lossy(), Vec::new(), move |change| tx.send(change.path).unwrap()).unwrap();
        }
        fs::write(one.path().join("a.md"), "x").unwrap();
        fs::write(two.path().join("b.md"), "x").unwrap();
        assert_eq!(told.recv_timeout(Duration::from_secs(5)).unwrap(), two.path().to_string_lossy());
        watches.unwatch("doc-a");
        fs::write(two.path().join("c.md"), "x").unwrap();
        assert!(told.recv_timeout(Duration::from_secs(1)).is_err());
        assert!(watches.watch("doc-a", &one.path().join("gone").to_string_lossy(), Vec::new(), |_| {}).is_err());
    }
}

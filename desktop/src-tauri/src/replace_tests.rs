//! Other programs write to a file while the app does: no line of theirs may be lost. Runs on macOS and Windows.

use crate::disk::{self, Expected, LineEnding};
use std::collections::HashSet;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

/// All that is to be had in the folder, also in a file the app put beside; no temporary file may be left.
fn everything(dir: &Path) -> String {
    fs::read_dir(dir)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        // What macOS notes beside a file on a disk that has no room for it in the file.
        .filter(|path| !path.file_name().unwrap().to_string_lossy().starts_with("._"))
        .inspect(|path| assert!(!path.to_string_lossy().contains("docdazi-tmp"), "left behind: {}", path.display()))
        .map(|path| String::from_utf8(fs::read(path).unwrap()).unwrap())
        .collect()
}

/// `write` runs `rounds` times beside a program that appends lines, `pause` after each few of them. Returns how many
/// times it went through.
fn beside_a_writer(rounds: usize, pause: Duration, write: impl Fn(&Path, usize) -> crate::error::AppResult<()>) -> usize {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("a.md");
    fs::write(&path, "start\n").unwrap();
    let stop = AtomicBool::new(false);
    let (written, done) = std::thread::scope(|scope| {
        let writer = scope.spawn(|| {
            let mut written = Vec::new();
            while !stop.load(Ordering::Relaxed) {
                let line = format!("line {}\n", written.len());
                // On Windows it is refused for the moment the app takes, and tries again as editors do.
                let Ok(mut file) = OpenOptions::new().append(true).open(&path) else { continue };
                file.write_all(line.as_bytes()).unwrap();
                drop(file);
                written.push(line);
                if written.len() % 5 == 0 {
                    std::thread::sleep(pause);
                }
            }
            written
        });
        let mut done = 0;
        for round in 0..rounds {
            match write(&path, round) {
                Ok(()) => done += 1,
                Err(err) => assert!(["conflict", "in-use"].contains(&err.code), "{err}"),
            }
        }
        stop.store(true, Ordering::Relaxed);
        (writer.join().unwrap(), done)
    });
    let there = everything(dir.path());
    let there: HashSet<&str> = there.split_inclusive('\n').collect();
    let lost: Vec<_> = written.iter().filter(|line| !there.contains(line.as_str())).collect();
    assert!(lost.is_empty(), "{} of {} lines lost, {done} of {rounds} writes went through", lost.len(), written.len());
    println!("{} lines, {done} of {rounds} writes went through", written.len());
    done
}

/// The same beside a program that writes the whole file anew, a line longer, and renames it over the old one every
/// `pause`, as many editors do. A line of its is in all it writes later, unless the app took it out of the file.
/// On Windows some are lost until the replacing there is done in another way: a file that is held so that nobody
/// writes to it can still be renamed over.
fn beside_a_renaming_writer(rounds: usize, pause: Duration, write: impl Fn(&Path, usize) -> crate::error::AppResult<()>) -> usize {
    let dir = tempfile::tempdir().unwrap();
    let (path, temporary) = (dir.path().join("a.md"), dir.path().join("theirs"));
    fs::write(&path, "start\n").unwrap();
    let stop = AtomicBool::new(false);
    let (written, done) = std::thread::scope(|scope| {
        let writer = scope.spawn(|| {
            let mut written = Vec::new();
            while !stop.load(Ordering::Relaxed) {
                std::thread::sleep(pause);
                let line = format!("line {}\n", written.len());
                // On Windows it can be refused for a moment, and tries again.
                let Ok(there) = fs::read_to_string(&path) else { continue };
                fs::write(&temporary, there + &line).unwrap();
                if fs::rename(&temporary, &path).is_ok() {
                    written.push(line);
                }
            }
            let _ = fs::remove_file(&temporary);
            written
        });
        let mut done = 0;
        for round in 0..rounds {
            // At every moment of the time between two of them.
            std::thread::sleep(pause.mul_f64((round * 37 % 100) as f64 / 100.0));
            match write(&path, round) {
                Ok(()) => done += 1,
                Err(err) => assert!(["conflict", "in-use"].contains(&err.code), "{err}"),
            }
        }
        stop.store(true, Ordering::Relaxed);
        (writer.join().unwrap(), done)
    });
    let there = everything(dir.path());
    let there: HashSet<&str> = there.split_inclusive('\n').collect();
    let lost: Vec<_> = written.iter().filter(|line| !there.contains(line.as_str())).collect();
    println!("{} lines, {} lost, {done} of {rounds} writes went through", written.len(), lost.len());
    assert!(lost.is_empty(), "{} of {} lines lost, {done} of {rounds} writes went through", lost.len(), written.len());
    done
}

/// On Windows a file cannot be opened for the moment in which another takes its place.
fn after_a_moment<T, E: std::fmt::Debug>(read: impl Fn() -> Result<T, E>) -> T {
    (0..100).find_map(|_| read().inspect_err(|_| std::thread::sleep(Duration::from_millis(5))).ok()).unwrap_or_else(|| read().unwrap())
}

/// Changes the first line, as a restore does.
fn restore(path: &Path, round: usize) -> crate::error::AppResult<()> {
    let there = after_a_moment(|| fs::read_to_string(path));
    let changed = format!("start {round}\n{}", there.split_once('\n').unwrap().1);
    disk::overwrite(path, &disk::hash(there.as_bytes()), changed.as_bytes()).map(|_| ())
}

fn save(path: &Path, round: usize) -> crate::error::AppResult<()> {
    let read = after_a_moment(|| disk::read_document(path, None));
    let changed = format!("start {round}\n{}", read.text.split_once('\n').unwrap().1);
    disk::write_document(path, &changed, LineEnding::Lf, &Expected::Baseline(read.baseline)).map(|_| ())
}

#[test]
fn restores_beside_a_program_that_appends_as_fast_as_it_can() {
    beside_a_writer(200, Duration::ZERO, restore);
}

#[test]
fn restores_beside_a_program_that_appends_now_and_then() {
    assert!(beside_a_writer(300, Duration::from_millis(15), restore) > 0);
}

#[test]
fn saves_beside_a_program_that_appends() {
    beside_a_writer(200, Duration::ZERO, save);
    assert!(beside_a_writer(300, Duration::from_millis(15), save) > 0);
}

#[test]
fn restores_beside_a_program_that_renames_a_new_file_over_the_old_one() {
    assert!(beside_a_renaming_writer(200, Duration::from_millis(50), restore) > 0);
}

#[test]
fn saves_beside_a_program_that_renames_a_new_file_over_the_old_one() {
    assert!(beside_a_renaming_writer(200, Duration::from_millis(50), save) > 0);
}

/// So often that it comes at every moment of a replacement.
#[test]
fn restores_and_saves_beside_a_program_that_renames_all_the_time() {
    for write in [restore, save] {
        beside_a_renaming_writer(500, Duration::from_micros(500), write);
    }
}

#[test]
fn a_file_another_program_holds_open_for_writing_is_not_replaced() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("a.md");
    fs::write(&path, "start\n").unwrap();
    let mut held = OpenOptions::new().append(true).open(&path).unwrap();
    for write in [restore, save] {
        let done = AtomicBool::new(false);
        std::thread::scope(|scope| {
            // It is not even there for a moment.
            scope.spawn(|| while !done.load(Ordering::Relaxed) {
                assert!(fs::read_to_string(&path).unwrap().starts_with("start\n"));
            });
            let code = write(&path, 1).unwrap_err().code;
            done.store(true, Ordering::Relaxed);
            assert_eq!(code, "in-use");
        });
        held.write_all(b"theirs\n").unwrap();
    }
    assert_eq!(everything(dir.path()), "start\ntheirs\ntheirs\n");
    drop(held);
    // One that only reads is in nobody's way.
    let _reader = fs::File::open(&path).unwrap();
    restore(&path, 1).unwrap();
    save(&path, 2).unwrap();
    assert_eq!(everything(dir.path()), "start 2\ntheirs\ntheirs\n");
}

#[test]
fn a_file_that_is_read_only_is_said_to_be() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("a.md");
    fs::write(&path, "start\n").unwrap();
    let lock = |on| {
        let mut permissions = fs::metadata(&path).unwrap().permissions();
        permissions.set_readonly(on);
        fs::set_permissions(&path, permissions).unwrap();
    };
    lock(true);
    for write in [restore, save] {
        let err = write(&path, 1).unwrap_err();
        assert_eq!((err.code, err.read_only), ("permission-denied", true));
    }
    assert_eq!(everything(dir.path()), "start\n");
    lock(false);
    restore(&path, 1).unwrap();
}

/// Windows says "access denied" when a program that has the file open does not let it be replaced.
#[cfg(windows)]
#[test]
fn a_file_another_program_does_not_let_be_replaced_is_said_to_be_in_use() {
    use std::os::windows::fs::OpenOptionsExt;
    use windows_sys::Win32::Storage::FileSystem::{FILE_SHARE_READ, FILE_SHARE_WRITE};
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("a.md");
    fs::write(&path, "start\n").unwrap();
    let _held = OpenOptions::new().read(true).share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE).open(&path).unwrap();
    for write in [restore, save] {
        assert_eq!(write(&path, 1).unwrap_err().code, "in-use");
    }
    assert_eq!(crate::replace::remove(&path, &disk::hash(b"start\n")).unwrap_err().code, "in-use");
    assert_eq!(everything(dir.path()), "start\n");
}

/// Deleting is no different: a restored file that is taken back may just be written to.
#[test]
fn a_file_that_is_written_to_while_it_is_deleted_stays() {
    let mut deleted = 0;
    for round in 0..200 {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("a.md");
        fs::write(&path, "made\n").unwrap();
        let (written, done) = std::thread::scope(|scope| {
            let writer = scope.spawn(|| {
                std::thread::sleep(Duration::from_micros(round * 40));
                let Ok(mut file) = OpenOptions::new().append(true).open(&path) else { return false };
                file.write_all(b"theirs\n").unwrap();
                true
            });
            let done = crate::replace::remove(&path, &disk::hash(b"made\n"));
            (writer.join().unwrap(), done)
        });
        if let Err(err) = &done {
            assert!(["conflict", "in-use"].contains(&err.code), "{err}");
        }
        deleted += usize::from(done.is_ok());
        assert_eq!(everything(dir.path()), if done.is_err() || written { "made\ntheirs\n" } else { "" }, "round {round}: {done:?}");
    }
    assert!(deleted > 0);
}

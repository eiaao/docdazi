//! Other programs write to a file while the app does: no line of theirs may be lost. Runs on macOS and Windows.

use crate::disk::{self, Expected, LineEnding};
use crate::replace::in_place::{write_at, write_into};
use std::collections::HashSet;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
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

/// Ends the program beside when the test ends, also by a failure: without it that one would go on for good.
struct Stop<'a>(&'a AtomicBool);

impl Drop for Stop<'_> {
    fn drop(&mut self) {
        self.0.store(true, Ordering::Relaxed);
    }
}

/// What a program beside writes at most: less than the app reads (`disk::MAX_TEXT`).
const PLENTY: usize = 1_000_000;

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
            let mut size = 0;
            while !stop.load(Ordering::Relaxed) && size < PLENTY {
                let line = format!("line {}\n", written.len());
                // On Windows it is refused for the moment the app takes, and tries again as editors do.
                let Ok(mut file) = OpenOptions::new().append(true).open(&path) else { continue };
                file.write_all(line.as_bytes()).unwrap();
                drop(file);
                size += line.len();
                written.push(line);
                if written.len() % 5 == 0 {
                    std::thread::sleep(pause);
                }
            }
            written
        });
        let ends = Stop(&stop);
        let mut done = 0;
        for round in 0..rounds {
            match write(&path, round) {
                Ok(()) => done += 1,
                Err(err) => assert!(["conflict", "in-use"].contains(&err.code), "{err}"),
            }
        }
        drop(ends);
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
/// `at_once`: it writes so soon again that on macOS it can read the text of a write that is refused in the end, before
/// that is taken back (replace.rs). What it then leaves out itself is not the app's doing; nothing else may be lost.
fn beside_a_renaming_writer(rounds: usize, pause: Duration, at_once: bool, write: impl Fn(&Path, usize) -> crate::error::AppResult<()>) -> usize {
    let dir = tempfile::tempdir().unwrap();
    let (path, temporary) = (dir.path().join("a.md"), dir.path().join("theirs"));
    fs::write(&path, "start\n").unwrap();
    let stop = AtomicBool::new(false);
    let ((written, left_out), done) = std::thread::scope(|scope| {
        let writer = scope.spawn(|| {
            let mut written = Vec::new();
            let mut size = 0;
            // Lines that are not in a text it read, with the first line of that one, and which that was before.
            let (mut left_out, mut before) = (Vec::new(), String::new());
            while !stop.load(Ordering::Relaxed) && size < PLENTY {
                std::thread::sleep(pause);
                let line = format!("line {}\n", written.len());
                // On Windows it can be refused for a moment, and tries again.
                let Ok(there) = fs::read_to_string(&path) else { continue };
                let first = there.lines().next().unwrap().to_string();
                let missing: Vec<String> = written.iter().rev().take_while(|line: &&String| !there.contains(line.as_str())).cloned().collect();
                fs::write(&temporary, there + &line).unwrap();
                if fs::rename(&temporary, &path).is_ok() {
                    size += line.len();
                    if first != before {
                        left_out.extend(missing.into_iter().map(|line| (line, first.clone())));
                    }
                    before = first;
                    written.push(line);
                }
            }
            let _ = fs::remove_file(&temporary);
            (written, left_out)
        });
        let ends = Stop(&stop);
        let mut done = Vec::new();
        for round in 0..rounds {
            // At every moment of the time between two of them.
            std::thread::sleep(pause.mul_f64((round * 37 % 100) as f64 / 100.0));
            match write(&path, round) {
                Ok(()) => done.push(round),
                Err(err) => assert!(["conflict", "in-use"].contains(&err.code), "{err}"),
            }
        }
        drop(ends);
        (writer.join().unwrap(), done)
    });
    let there = everything(dir.path());
    let there: HashSet<&str> = there.split_inclusive('\n').collect();
    let refused = |first: &str| first.strip_prefix("start ").is_some_and(|round| !done.contains(&round.parse().unwrap()));
    let own: HashSet<&str> = left_out.iter().filter(|(_, first)| at_once && cfg!(target_os = "macos") && refused(first)).map(|(line, _)| line.as_str()).collect();
    let lost: Vec<_> = written.iter().filter(|line| !there.contains(line.as_str()) && !own.contains(line.as_str())).collect();
    let done = done.len();
    println!("{} lines, {} lost, {} left out by the program itself, {done} of {rounds} writes went through", written.len(), lost.len(), own.len());
    assert!(lost.is_empty(), "{} of {} lines lost, {done} of {rounds} writes went through: {:?}", lost.len(), written.len(), left_out.iter().filter(|(line, _)| lost.contains(&line)).collect::<Vec<_>>());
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
    assert!(beside_a_renaming_writer(200, Duration::from_millis(50), false, restore) > 0);
}

#[test]
fn saves_beside_a_program_that_renames_a_new_file_over_the_old_one() {
    assert!(beside_a_renaming_writer(200, Duration::from_millis(50), false, save) > 0);
}

/// So often that it comes at every moment of a replacement.
#[test]
fn restores_and_saves_beside_a_program_that_renames_all_the_time() {
    for write in [restore, save] {
        beside_a_renaming_writer(200, Duration::from_micros(500), true, write);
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

/// What a disk that is full or fails leaves: the old text, or the new one beside the file and an error that names it.
/// `write` is what fails here.
#[test]
fn an_error_while_writing_leaves_no_mixed_file() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("a.md");
    let old = "the old text, all of it\n";
    for (new, by_name) in ["new\n", "a new text that is longer than the old one\n"].into_iter().flat_map(|new| [(new, false), (new, true)]) {
        fs::write(&path, old).unwrap();
        let open = || OpenOptions::new().read(true).write(true).open(&path).unwrap();
        let was = disk::hash(old.as_bytes());
        // Half of it is written, `times` times, after `first` that go well.
        let failing = |first: usize, times: usize| {
            let count = std::cell::Cell::new(0);
            move |file: &mut fs::File, from: u64, bytes: &[u8]| {
                let at = count.replace(count.get() + 1);
                if at < first || at >= first + times {
                    return write_at(file, from, bytes);
                }
                write_at(file, from, &bytes[..bytes.len() / 2])?;
                Err(io::ErrorKind::StorageFull.into())
            }
        };
        for first in 0..if new.len() > old.len() { 2 } else { 1 } {
            assert_eq!(write_into(open(), &path, new.as_bytes(), &was, by_name, failing(first, 1), fs::File::set_len).unwrap_err().code, "io");
            assert_eq!(everything(dir.path()), old);
        }
        let err = write_into(open(), &path, new.as_bytes(), &was, by_name, failing(0, 2), fs::File::set_len).unwrap_err();
        assert_eq!((err.code, err.message.as_str()), ("half-written", "a (2).md"));
        assert_eq!(fs::read_to_string(dir.path().join("a (2).md")).unwrap(), new);
        fs::remove_file(dir.path().join("a (2).md")).unwrap();
        fs::write(&path, old).unwrap();
        write_into(open(), &path, new.as_bytes(), &was, by_name, write_at, fs::File::set_len).unwrap();
        assert_eq!(everything(dir.path()), new);
        // Another text than was meant.
        assert_eq!(write_into(open(), &path, b"x", &was, by_name, write_at, fs::File::set_len).unwrap_err().code, "conflict");
        assert_eq!(everything(dir.path()), new);
    }
}

/// Also when it ends early, and while a program that is being started has the file too, as the copy here.
#[test]
fn the_lock_goes_with_the_writing() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("a.md");
    let open = || OpenOptions::new().read(true).write(true).open(&path).unwrap();
    type Fails = fn(&mut fs::File, u64, &[u8]) -> io::Result<()>;
    let full: Fails = |_, _, _| Err(io::ErrorKind::StorageFull.into());
    for (was, write, code) in [("old\n", write_at as Fails, None), ("another\n", write_at, Some("conflict")), ("old\n", full, Some("half-written"))] {
        fs::write(&path, "old\n").unwrap();
        let file = open();
        let copy = file.try_clone().unwrap();
        assert_eq!(write_into(file, &path, b"new\n", &disk::hash(was.as_bytes()), false, write, fs::File::set_len).err().map(|err| err.code), code);
        open().try_lock().unwrap();
        drop(copy);
    }
}

/// Whenever the process ends, there is only text of the two in the file, and only a shorter one needs it cut.
#[test]
fn a_file_that_grows_never_has_anything_but_text_in_it() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("a.md");
    let old = "old\n".repeat(1000);
    for new in ["new\n".repeat(5000), "new\n".repeat(1000), "new\n".repeat(10)] {
        fs::write(&path, &old).unwrap();
        let file = OpenOptions::new().read(true).write(true).open(&path).unwrap();
        let cuts = std::cell::Cell::new(0);
        // Not locked, to look into it.
        write_into(file, &path, new.as_bytes(), &disk::hash(old.as_bytes()), true, |file, from, bytes| {
            for (index, piece) in bytes.chunks(512).enumerate() {
                write_at(file, from + index as u64 * 512, piece)?;
                let text = fs::read_to_string(&path)?;
                assert!(text.lines().all(|line| ["old", "new"].contains(&line)));
            }
            Ok(())
        }, |file, size| {
            cuts.set(cuts.get() + 1);
            file.set_len(size)
        }).unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), new);
        assert_eq!(cuts.get(), usize::from(new.len() < old.len()));
    }
}

/// As a program inside WSL can, on a disk that cuts what has the name: theirs is untouched, and it is a conflict.
#[cfg(unix)]
#[test]
fn what_comes_to_the_name_while_the_file_is_written_stays() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("a.md");
    let old = "old\n".repeat(10);
    let renamed = |text: &str| {
        fs::write(dir.path().join("theirs"), text).unwrap();
        fs::rename(dir.path().join("theirs"), &path).unwrap();
    };
    let append = |text: &str| OpenOptions::new().append(true).open(&path).unwrap().write_all(text.as_bytes()).unwrap();
    let write = |new: &str, before: &dyn Fn(), after: &dyn Fn()| {
        fs::write(&path, &old).unwrap();
        let file = OpenOptions::new().read(true).write(true).open(&path).unwrap();
        let rounds = std::cell::Cell::new(0);
        write_into(file, &path, new.as_bytes(), &disk::hash(old.as_bytes()), true, |file, from, bytes| {
            let first = rounds.replace(rounds.get() + 1) == 0;
            if first {
                before();
            }
            write_at(file, from, bytes)?;
            if first {
                after();
            }
            Ok(())
        }, |_, size| OpenOptions::new().write(true).open(&path)?.set_len(size)).map_err(|err| err.code)
    };
    let nothing = || {};
    for new in ["new\n".repeat(3), "new\n".repeat(10), "new\n".repeat(30)] {
        for theirs in ["theirs\n".repeat(100), "theirs\n".to_string()] {
            let rename = || renamed(&theirs);
            assert_eq!(write(&new, &rename, &nothing), Err("conflict"));
            assert_eq!(everything(dir.path()), theirs);
            assert_eq!(write(&new, &nothing, &rename), Err("conflict"));
            assert_eq!(everything(dir.path()), theirs);
        }
        assert_eq!(write(&new, &nothing, &nothing), Ok(()));
        assert_eq!(everything(dir.path()), new);
    }
    // More in the same file: the old text is back in front of it.
    assert_eq!(write("new\n", &nothing, &|| append("theirs\n")), Err("conflict"));
    assert_eq!(everything(dir.path()), old.clone() + "theirs\n");
    // Written anew there.
    assert_eq!(write("new\n", &nothing, &|| fs::write(&path, "theirs\n").unwrap()), Err("conflict"));
    assert_eq!(everything(dir.path()), "theirs\n");
}

#[cfg(windows)]
mod windows {
    use super::*;
    use crate::replace::remove;
    use std::os::windows::{fs::{MetadataExt, OpenOptionsExt}, io::AsRawHandle};
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::Storage::FileSystem::{FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE};
    use windows_sys::Win32::System::Memory::{CreateFileMappingW, MapViewOfFile, UnmapViewOfFile, FILE_MAP_READ, PAGE_READONLY};

    fn start() -> (tempfile::TempDir, std::path::PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("a.md");
        fs::write(&path, "start\n").unwrap();
        (dir, path)
    }

    /// A program that only reads is in nobody's way, unless it lets nobody write.
    #[test]
    fn a_file_another_program_reads() {
        let (dir, path) = start();
        let reader = OpenOptions::new().read(true).share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE).open(&path).unwrap();
        for write in [restore, save] {
            write(&path, 1).unwrap();
        }
        assert_eq!(remove(&path, &disk::hash(b"start 1\n")).unwrap_err().code, "in-use");
        drop(reader);
        let reader = OpenOptions::new().read(true).share_mode(FILE_SHARE_READ).open(&path).unwrap();
        for write in [restore, save] {
            assert_eq!(write(&path, 2).unwrap_err().code, "in-use");
        }
        assert_eq!(everything(dir.path()), "start 1\n");
        drop(reader);
        // The name goes though one still reads it.
        let _reader = OpenOptions::new().read(true).share_mode(FILE_SHARE_READ | FILE_SHARE_DELETE).open(&path).unwrap();
        remove(&path, &disk::hash(b"start 1\n")).unwrap();
        assert!(!path.exists());
    }

    /// It cannot get shorter then. The new text was written by that time: the old one is back.
    #[test]
    fn a_file_another_program_has_mapped() {
        let (dir, path) = start();
        let file = fs::File::open(&path).unwrap();
        let (mapping, view) = unsafe {
            let mapping = CreateFileMappingW(file.as_raw_handle(), std::ptr::null(), PAGE_READONLY, 0, 0, std::ptr::null());
            (mapping, MapViewOfFile(mapping, FILE_MAP_READ, 0, 0, 0))
        };
        assert!(!view.Value.is_null());
        assert_eq!(disk::overwrite(&path, &disk::hash(b"start\n"), b"new\n").unwrap_err().code, "in-use");
        assert_eq!(everything(dir.path()), "start\n");
        unsafe {
            UnmapViewOfFile(view);
            CloseHandle(mapping);
        }
        disk::overwrite(&path, &disk::hash(b"start\n"), b"new\n").unwrap();
        assert_eq!(everything(dir.path()), "new\n");
    }

    /// Other streams, attributes and the date it was made.
    #[test]
    fn what_else_a_file_has_stays_with_it() {
        let (_dir, path) = start();
        let stream = format!("{}:mine", path.display());
        fs::write(&stream, "theirs").unwrap();
        let made = fs::metadata(&path).unwrap().creation_time();
        std::thread::sleep(Duration::from_millis(30));
        for write in [restore, save] {
            write(&path, 1).unwrap();
            assert_eq!(fs::read_to_string(&stream).unwrap(), "theirs");
            assert_eq!(fs::metadata(&path).unwrap().creation_time(), made);
        }
    }

    /// What the app reads while a DocDazi writes: all of one text or all of the other, and no error.
    #[test]
    fn a_reader_waits_for_the_one_that_writes() {
        let (_dir, path) = start();
        let (one, other) = ("one\n".repeat(50_000), "other\n".repeat(50_000));
        fs::write(&path, &one).unwrap();
        let done = AtomicBool::new(false);
        std::thread::scope(|scope| {
            scope.spawn(|| while !done.load(Ordering::Relaxed) {
                let text = disk::read_document(&path, None).unwrap().text;
                assert!(text == one || text == other, "{} long", text.len());
                assert!(disk::stat(&path).unwrap().is_some());
            });
            let _ends = Stop(&done);
            for _ in 0..100 {
                for (was, new) in [(&one, &other), (&other, &one)] {
                    disk::overwrite(&path, &disk::hash(was.as_bytes()), new.as_bytes()).unwrap();
                }
            }
        });
        // Not while it is in the middle of it.
        let file = OpenOptions::new().read(true).write(true).open(&path).unwrap();
        write_into(file, &path, b"new\n", &disk::hash(one.as_bytes()), false, |file, from, bytes| {
            assert_eq!(fs::read(&path).unwrap_err().raw_os_error(), Some(33));
            write_at(file, from, bytes)
        }, fs::File::set_len).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"new\n");
    }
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

/// Tags and other extended attributes, the quarantine mark, the access list and the creation date.
#[cfg(target_os = "macos")]
#[test]
fn what_else_a_file_has_stays_with_it() {
    use std::os::macos::fs::FileTimesExt;
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("a.md");
    let run = |tool: &str, arguments: &[&str]| {
        let out = std::process::Command::new(tool).args(arguments).arg(&path).output().unwrap();
        String::from_utf8(out.stdout).unwrap()
    };
    fs::write(&path, "start\n").unwrap();
    run("/usr/bin/xattr", &["-w", "user.mine", "theirs"]);
    run("/usr/bin/xattr", &["-w", "com.apple.quarantine", "0081;5f000000;Safari;ABC"]);
    run("/bin/chmod", &["+a", "everyone allow read"]);
    let born = std::time::UNIX_EPOCH + Duration::from_secs(1_500_000_000);
    fs::File::open(&path).unwrap().set_times(fs::FileTimes::new().set_created(born)).unwrap();
    // exFAT and FAT have no access lists.
    let list = run("/bin/ls", &["-le"]).lines().nth(1).map(str::to_string);
    for write in [restore, save] {
        write(&path, 7).unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "start 7\n");
        assert_eq!(run("/usr/bin/xattr", &["-p", "user.mine"]), "theirs\n");
        assert_eq!(run("/usr/bin/xattr", &["-p", "com.apple.quarantine"]), "0081;5f000000;Safari;ABC\n");
        assert_eq!(run("/bin/ls", &["-le"]).lines().nth(1).map(str::to_string), list);
        let meta = fs::metadata(&path).unwrap();
        assert_eq!(meta.created().unwrap(), born);
        assert!(meta.modified().unwrap().elapsed().unwrap() < Duration::from_secs(5));
    }
    assert_eq!(everything(dir.path()), "start 7\n");
}

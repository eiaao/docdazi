//! Putting other text in a file without losing what a third program writes to it meanwhile. When that one was first,
//! nothing is written and it is a conflict.
//!
//! - Windows, on every disk: the text is written into the file itself. From before it is compared until it is written
//!   nobody else can write to the file, rename it or put another at its name, and it is not to be had while a program has
//!   it open for writing. Who reads it in the moment of writing is refused (`disk::reading` tries again). An error while
//!   writing brings the old text back; what a crash or a power cut leaves half done is in the version history, which
//!   gets the old text before (services.rs). Files with keys have no history, and what is not text has none.
//!   Programs inside WSL do not know of all this for files on `\\wsl$`, and a file is cut there by its name, not by the
//!   handle. So before it is cut, and once it is written, what has the name is read again: anything else is a conflict
//!   and stays. What one writes there in the milliseconds between a comparison and the writing or cutting after it is
//!   lost, and one that reads just then can get half of each.
//! - macOS: the two files are swapped, and the one that was displaced is looked at afterwards, once no program has it
//!   open for writing any more. When it is not the one that was meant, they are swapped back; at once when another
//!   file had been renamed over it, or a program that reads the file meanwhile goes on without what was in that one.
//!   One that does read it in that moment, writes it anew from that and renames it here takes away what it had itself
//!   put here right before. Only a program that writes again at once, on a busy machine, was seen to do so.
//! - Where files cannot be swapped (anything but APFS; other systems): the old one is set aside and looked at before
//!   the new one takes its place, which must be free. When it is not the one that was meant it goes back, or beside
//!   the file when its place is taken. exFAT has no way to take a place only when it is free: there a file that is
//!   renamed to it in that very moment is lost.

use crate::disk;
use crate::error::{AppError, AppResult};
use crate::pathkey;
use std::ffi::OsString;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// How long a program may have the file open for writing before that is said: most only take a moment.
const PATIENCE: Duration = Duration::from_millis(250);

fn temporary_beside(target: &Path) -> io::Result<PathBuf> {
    let dir = target.parent().ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "no parent folder"))?;
    // Without the target's name, which may already be as long as the file system allows.
    Ok(dir.join(format!(".{}.docdazi-tmp", uuid::Uuid::new_v4().simple())))
}

/// A temporary file beside `target` with its permissions (Unix).
pub fn write_beside(target: &Path, mut bytes: impl Read) -> io::Result<PathBuf> {
    let temporary = temporary_beside(target)?;
    let mut file = OpenOptions::new().write(true).create_new(true).open(&temporary)?;
    let written = (|| {
        io::copy(&mut bytes, &mut file)?;
        #[cfg(unix)]
        match fs::metadata(target) {
            Ok(meta) => file.set_permissions(meta.permissions())?,
            Err(err) if err.kind() == io::ErrorKind::NotFound => {}
            Err(err) => return Err(err),
        }
        file.sync_all()
    })();
    drop(file);
    match written {
        Ok(()) => Ok(temporary),
        Err(err) => {
            // The write already failed; that error is the one to report.
            let _ = fs::remove_file(&temporary);
            Err(err)
        }
    }
}

/// `conflict` unless the open file, which is or was at `path`, has the content with this hash.
fn same(file: File, path: &Path, was: &str) -> AppResult<()> {
    let now = disk::stat_open(file, path).map_err(|e| AppError::io_at(e, path.display()))?;
    if now.hash == was { Ok(()) } else { Err(AppError::conflict(Some(now))) }
}

#[cfg(unix)]
fn same_at(path: &Path, was: &str) -> AppResult<()> {
    match File::open(path) {
        Ok(file) => same(file, path, was),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Err(AppError::conflict(None)),
        Err(err) => Err(AppError::io_at(err, path.display())),
    }
}

/// Puts `bytes` at `target`. `was`: the hash of what is there and may go; none when there must be no file.
pub fn replace(target: &Path, bytes: &[u8], was: Option<&str>) -> AppResult<()> {
    let at = |e| AppError::io_at(e, target.display());
    let Some(was) = was else {
        let new = write_beside(target, bytes).map_err(at)?;
        return disk::rename_new(&new, target).map_err(|err| {
            let _ = fs::remove_file(&new);
            match disk::stat(target) {
                Ok(Some(there)) => AppError::conflict(Some(there)),
                _ => at(err),
            }
        });
    };
    system::put(target, bytes, was)
}

/// Deletes a file with this content.
pub fn remove(path: &Path, was: &str) -> AppResult<()> {
    system::remove(path, was)
}

/// What it is that does not let a file be written or deleted.
fn refused(err: io::Error, path: &Path) -> AppError {
    let read_only = err.kind() == io::ErrorKind::PermissionDenied && fs::metadata(path).is_ok_and(|meta| meta.permissions().readonly());
    let error = AppError::io_at(err, path.display());
    AppError { read_only: error.read_only || read_only, ..error }
}

/// Gives a file whose text would be lost a name of its own beside `target`: `plan (2).md`.
fn keep_beside(file: &Path, target: &Path) -> AppResult<PathBuf> {
    let (stem, extension) = (target.file_stem().unwrap_or_default(), target.extension());
    for number in 2.. {
        let mut name = OsString::from(stem);
        name.push(format!(" ({number})"));
        if let Some(extension) = extension {
            name.push(".");
            name.push(extension);
        }
        let to = target.with_file_name(name);
        match disk::rename_new(file, &to) {
            Err(err) if err.kind() == io::ErrorKind::AlreadyExists => {}
            // Then it stays under the name it has: better than nowhere.
            other => return other.map(|()| to).map_err(|e| AppError::io_at(e, file.display())),
        }
    }
    unreachable!("there is always a next number")
}

/// Whether the file at `path` is this one, and not one that was renamed over it.
#[cfg(unix)]
fn is_at(file: &File, path: &Path) -> io::Result<bool> {
    match File::open(path) {
        Ok(there) => Ok(pathkey::file_id(&there)? == pathkey::file_id(file)?),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(err) => Err(err),
    }
}

#[cfg(any(windows, test))]
mod in_place {
    use super::*;
    use std::fs::TryLockError;
    use std::io::{Seek, SeekFrom};

    /// Writes `bytes` over the text with the hash `was` in the open file, which is or was at `target`. When that fails
    /// the old text is written back. `by_name`: the disk cuts and locks what has the name now, whatever is open.
    /// `write` and `cut` are `write_at` and `File::set_len`.
    pub fn write_into(
        mut file: File,
        target: &Path,
        bytes: &[u8],
        was: &str,
        by_name: bool,
        write: impl Fn(&mut File, u64, &[u8]) -> io::Result<()>,
        cut: impl Fn(&File, u64) -> io::Result<()>,
    ) -> AppResult<()> {
        let at = |e| AppError::io_at(e, target.display());
        // Who reads it now is refused for a moment instead of getting half of each. Not every disk can do it.
        if !by_name && matches!(file.try_lock(), Err(TryLockError::WouldBlock)) {
            return Err(AppError::new("in-use", target.display().to_string()));
        }
        let done = (|| {
            let mut old = Vec::new();
            file.read_to_end(&mut old).map_err(at)?;
            file.rewind().map_err(at)?;
            same(file.try_clone().map_err(at)?, target, was)?;
            // `text` in the place of `other`. What is longer goes in first: that makes the room, and is text if it ends there.
            let lay = |file: &mut File, text: &[u8], other: &[u8]| {
                let both = text.len().min(other.len());
                if text.len() > both {
                    write(file, both as u64, &text[both..]).map_err(at)?;
                }
                write(file, 0, &text[..both]).map_err(at)?;
                if other.len() > both {
                    if by_name {
                        let there = named(target)?;
                        if !there.strip_prefix(text).is_some_and(|rest| other[both..].starts_with(rest)) {
                            // Another program wrote more to this file: it gets its beginning back. Or it is another file.
                            if there.starts_with(text) {
                                write(file, 0, &other[..both]).map_err(at)?;
                            }
                            return Err(AppError::conflict(disk::stat(target)?));
                        }
                    }
                    cut(file, both as u64).map_err(at)?;
                }
                Ok(())
            };
            let written = lay(&mut file, bytes, &old).and_then(|()| {
                // The text is whole again; it is not on the disk yet. Where there was no lock this fails.
                let _ = file.unlock();
                file.sync_all().map_err(at)
            });
            match written {
                Ok(()) => {}
                Err(err) if err.code == "conflict" => return Err(err),
                Err(err) => {
                    return Err(match lay(&mut file, &old, bytes).and_then(|()| file.sync_all().map_err(at)) {
                        Ok(()) => err,
                        Err(conflict) if conflict.code == "conflict" => conflict,
                        Err(_) => half_written(target, bytes),
                    })
                }
            }
            // Another was renamed over it all the same (WSL): this text went into a file without a name.
            if named(target)? == bytes { Ok(()) } else { Err(AppError::conflict(disk::stat(target)?)) }
        })();
        // Closing the file is not enough: a program that is being started just then has it too, until it runs.
        let _ = file.unlock();
        done
    }

    pub fn write_at(file: &mut File, from: u64, bytes: &[u8]) -> io::Result<()> {
        file.seek(SeekFrom::Start(from))?;
        file.write_all(bytes)
    }

    /// What is in the file that has the name now.
    fn named(target: &Path) -> AppResult<Vec<u8>> {
        fs::read(target).map_err(|err| if err.kind() == io::ErrorKind::NotFound { AppError::conflict(None) } else { AppError::io_at(err, target.display()) })
    }

    /// Neither text is whole in the file. The new one gets a name beside it, which is the message.
    fn half_written(target: &Path, bytes: &[u8]) -> AppError {
        let beside = write_beside(target, bytes).map_err(AppError::from).and_then(|file| keep_beside(&file, target));
        let name = beside.map(|path| path.file_name().unwrap_or_default().to_string_lossy().into_owned());
        AppError::new("half-written", name.unwrap_or_else(|err| {
            eprintln!("DocDazi: {}: {err}", target.display());
            String::new()
        }))
    }
}

/// The file at `target` when it has the content with this hash, and is still there after that was read.
#[cfg(unix)]
fn looked_at(target: &Path, was: &str) -> AppResult<File> {
    let at = |e| AppError::io_at(e, target.display());
    let file = match File::open(target) {
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Err(AppError::conflict(None)),
        other => other.map_err(at)?,
    };
    same(file.try_clone().map_err(at)?, target, was)?;
    if is_at(&file, target).map_err(at)? { Ok(file) } else { Err(AppError::conflict(disk::stat(target)?)) }
}

/// The new file, still beside `target`, once that is one that may be replaced.
#[cfg(unix)]
fn prepared(target: &Path, bytes: &[u8], was: &str) -> AppResult<PathBuf> {
    same_at(target, was)?;
    // Renaming over a file works wherever its folder is writable, even when this user may not
    // write the file itself (read-only, someone else's). Opening it for writing asks the OS.
    OpenOptions::new().write(true).open(target).map_err(|err| refused(err, target))?;
    write_beside(target, bytes).map_err(|e| AppError::io_at(e, target.display()))
}

/// On a disk that cannot swap two: what is there is set aside and looked at, and the new file takes a place that is
/// free. Renaming over it would lose a file that another program puts there right before, unseen. For that moment
/// there is none.
#[cfg(unix)]
fn put_in(new: &Path, target: &Path, was: &str) -> AppResult<()> {
    let at = |e| AppError::io_at(e, target.display());
    let unused = |err| {
        let _ = fs::remove_file(new);
        err
    };
    looked_at(target, was).map_err(unused)?;
    let aside = temporary_beside(target).map_err(at).map_err(unused)?;
    match disk::rename_new(target, &aside) {
        Ok(()) => {}
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Err(unused(AppError::conflict(None))),
        Err(err) => return Err(unused(at(err))),
    }
    let back = |err| {
        disk::rename_new(&aside, target).or_else(|_| keep_beside(&aside, target).map(drop))?;
        Err(unused(err))
    };
    if let Err(err) = same_at(&aside, was) {
        return back(err);
    }
    match disk::rename_new(new, target) {
        Ok(()) => {
            #[cfg(target_os = "macos")]
            system::copy_access(&aside, target);
            discard(&aside, target, was)
        }
        // Another program was first, and has replaced the one that is aside, as it meant to.
        Err(err) if err.kind() == io::ErrorKind::AlreadyExists => {
            let _ = fs::remove_file(new);
            discard(&aside, target, was)?;
            Err(AppError::conflict(disk::stat(target)?))
        }
        Err(err) => back(at(err)),
    }
}

/// Deletes the file that was set aside, unless it went on.
#[cfg(unix)]
fn discard(aside: &Path, target: &Path, was: &str) -> AppResult<()> {
    if let Err(err) = same_at(aside, was) {
        keep_beside(aside, target)?;
        return Err(err);
    }
    fs::remove_file(aside).unwrap_or_else(|err| eprintln!("DocDazi: {}: {err}", aside.display()));
    Ok(())
}

#[cfg(target_os = "macos")]
mod system {
    use super::*;
    use std::fs::FileTimes;
    use std::os::macos::fs::FileTimesExt;
    use std::os::unix::ffi::OsStrExt;
    use std::os::unix::fs::MetadataExt;

    fn in_use(path: &Path) -> AppError {
        AppError::new("in-use", path.display().to_string())
    }

    pub fn put(target: &Path, bytes: &[u8], was: &str) -> AppResult<()> {
        let at = |e| AppError::io_at(e, target.display());
        let new = &prepared(target, bytes, was)?;
        dress(new, target);
        let unused = |err| {
            let _ = fs::remove_file(new);
            err
        };
        // Told before anything is moved. It may still be opened after this.
        if is_written_to(target).map_err(at).map_err(unused)? {
            return Err(unused(in_use(target)));
        }
        if !can_swap(target).map_err(at).map_err(unused)? {
            return put_in(new, target, was);
        }
        let looked = looked_at(target, was).map_err(unused)?;
        let ours = File::open(new).map_err(at).map_err(unused)?;
        match swap(new, target) {
            Ok(()) => {}
            Err(err) if err.kind() == io::ErrorKind::NotFound => return Err(unused(AppError::conflict(None))),
            Err(err) => return Err(unused(at(err))),
        }
        // `new` is the displaced file from here on.
        let old = new;
        copy_access(old, target);
        // Another was renamed over it in between. It goes back at once: who reads the file now goes on without it.
        if !is_at(&looked, old).map_err(at)? {
            put_back(old, target, &ours, bytes)?;
            return Err(AppError::conflict(disk::stat(target)?));
        }
        match last_look(old, target, was) {
            Ok(()) => {
                fs::remove_file(old).unwrap_or_else(|err| eprintln!("DocDazi: {}: {err}", old.display()));
                Ok(())
            }
            Err(err) => {
                put_back(old, target, &ours, bytes)?;
                Err(err)
            }
        }
    }

    /// Gives a new file what else the old one has: Finder tags and other extended attributes, and the date it was made.
    /// The text is written without them too.
    fn dress(new: &Path, old: &Path) {
        let copied = copy_attributes(old, new).and_then(|()| File::open(new)?.set_times(FileTimes::new().set_created(fs::metadata(old)?.created()?)));
        if let Err(err) = copied {
            eprintln!("DocDazi: {}: attributes or date not kept: {err}", old.display());
        }
    }

    /// `copyfile` would write the quarantine mark anew.
    fn copy_attributes(from: &Path, to: &Path) -> io::Result<()> {
        let (from, to) = (name(from)?, name(to)?);
        // What `read` gives with room for nothing is how much there is.
        let whole = |read: &dyn Fn(*mut u8, usize) -> isize| {
            let mut bytes = vec![0u8; usize::try_from(read(std::ptr::null_mut(), 0)).map_err(|_| io::Error::last_os_error())?];
            let size = usize::try_from(read(bytes.as_mut_ptr(), bytes.len())).map_err(|_| io::Error::last_os_error())?;
            bytes.truncate(size);
            Ok::<_, io::Error>(bytes)
        };
        let names = whole(&|into, size| unsafe { libc::listxattr(from.as_ptr(), into.cast(), size, 0) })?;
        for name in names.split_inclusive(|&byte| byte == 0).filter_map(|name| std::ffi::CStr::from_bytes_with_nul(name).ok()) {
            // The system's own note of which program wrote the file.
            if name == c"com.apple.provenance" {
                continue;
            }
            let value = whole(&|into, size| unsafe { libc::getxattr(from.as_ptr(), name.as_ptr(), into.cast(), size, 0, 0) })?;
            if unsafe { libc::setxattr(to.as_ptr(), name.as_ptr(), value.as_ptr().cast(), value.len(), 0, 0) } != 0 {
                return Err(io::Error::last_os_error());
            }
        }
        Ok(())
    }

    /// Not before the new file has its name, or it could keep that one from being deleted.
    pub fn copy_access(old: &Path, new: &Path) {
        let copied = name(old).and_then(|old| Ok((old, name(new)?))).and_then(|(old, new)| unsafe {
            // Null where it has none.
            let list = acl_get_file(old.as_ptr(), ACL_TYPE_EXTENDED);
            let done = list.is_null() || acl_set_file(new.as_ptr(), ACL_TYPE_EXTENDED, list) == 0;
            let err = io::Error::last_os_error();
            acl_free(list);
            if done { Ok(()) } else { Err(err) }
        });
        if let Err(err) = copied {
            eprintln!("DocDazi: {}: access list not kept: {err}", new.display());
        }
    }

    /// <sys/acl.h>
    const ACL_TYPE_EXTENDED: libc::c_int = 0x100;
    unsafe extern "C" {
        fn acl_get_file(path: *const libc::c_char, kind: libc::c_int) -> *mut libc::c_void;
        fn acl_set_file(path: *const libc::c_char, kind: libc::c_int, list: *mut libc::c_void) -> libc::c_int;
        fn acl_free(list: *mut libc::c_void) -> libc::c_int;
    }

    pub fn remove(path: &Path, was: &str) -> AppResult<()> {
        let at = |e| AppError::io_at(e, path.display());
        same_at(path, was)?;
        let aside = temporary_beside(path).map_err(at)?;
        disk::rename_new(path, &aside).map_err(at)?;
        match last_look(&aside, path, was) {
            Ok(()) => fs::remove_file(&aside).map_err(at),
            Err(err) => {
                disk::rename_new(&aside, path).or_else(|_| keep_beside(&aside, path).map(drop))?;
                Err(err)
            }
        }
    }

    /// Whether the file that was at `path` is the one that was meant, for good: no program can open it there any
    /// more, and none writes to it.
    fn last_look(old: &Path, path: &Path, was: &str) -> AppResult<()> {
        let at = |e| AppError::io_at(e, path.display());
        if is_written_to(old).map_err(at)? {
            return Err(in_use(path));
        }
        same(File::open(old).map_err(at)?, path, was)
    }

    /// The displaced file goes back to its place. What was added in between to `new`, the file with `bytes`, follows it.
    /// A file that was renamed over that one stays beside: whose writes files anew would write over what follows.
    fn put_back(old: &Path, target: &Path, new: &File, bytes: &[u8]) -> AppResult<()> {
        let at = |e| AppError::io_at(e, target.display());
        if swap(old, target).is_err() {
            // Gone since: then it is free.
            return disk::rename_new(old, target).or_else(|_| keep_beside(old, target).map(drop));
        }
        let ours = old;
        if is_at(new, ours).map_err(at)? && !is_written_to(ours).map_err(at)? {
            let now = fs::read(ours).map_err(at)?;
            let more = now.strip_prefix(bytes);
            let mut followed = more.is_some_and(<[u8]>::is_empty);
            if let Some(more) = more.filter(|more| !more.is_empty()) {
                let mut file = OpenOptions::new().append(true).open(target).map_err(at)?;
                file.write_all(more).map_err(at)?;
                // Not into a file that was itself replaced.
                followed = file.metadata().map_err(at)?.nlink() > 0;
            }
            if followed {
                return fs::remove_file(ours).map_err(at);
            }
        }
        keep_beside(ours, target).map(drop)
    }

    /// Only APFS. Others have no swap, or say so and lose the names of the files (FAT32 in macOS 27).
    fn can_swap(path: &Path) -> io::Result<bool> {
        let mut disk = std::mem::MaybeUninit::<libc::statfs>::uninit();
        if unsafe { libc::statfs(name(path)?.as_ptr(), disk.as_mut_ptr()) } != 0 {
            return Err(io::Error::last_os_error());
        }
        let disk = unsafe { disk.assume_init() };
        Ok(unsafe { std::ffi::CStr::from_ptr(disk.f_fstypename.as_ptr()) } == c"apfs")
    }

    fn name(path: &Path) -> io::Result<std::ffi::CString> {
        std::ffi::CString::new(path.as_os_str().as_bytes()).map_err(io::Error::other)
    }

    fn swap(a: &Path, b: &Path) -> io::Result<()> {
        let (a, b) = (name(a)?, name(b)?);
        if unsafe { libc::renamex_np(a.as_ptr(), b.as_ptr(), libc::RENAME_SWAP) } == 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
    }

    /// Whether a program keeps the file open for writing. Those of other users cannot be asked, nor other computers.
    fn is_written_to(path: &Path) -> io::Result<bool> {
        let file = match fs::metadata(path) {
            Ok(meta) => (meta.dev(), meta.ino()),
            Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(false),
            Err(err) => return Err(err),
        };
        let since = Instant::now();
        while has_writer(file)? {
            if since.elapsed() > PATIENCE {
                return Ok(true);
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        Ok(false)
    }

    /// `struct vnode_fdinfo` of <sys/proc_info.h>.
    #[repr(C)]
    struct OpenFile {
        flags: u32,
        status: u32,
        offset: i64,
        kind: i32,
        guard: u32,
        node: libc::vnode_info,
    }
    const PROC_PIDFDVNODEINFO: i32 = 1;
    /// `FFLAGS` of the kernel: opened for writing.
    const FWRITE: u32 = 2;

    /// Looks through the open files of all programs of this user, which takes some milliseconds.
    fn has_writer((dev, ino): (u64, u64)) -> io::Result<bool> {
        let mut pids = vec![0i32; 4096];
        loop {
            let found = unsafe { libc::proc_listallpids(pids.as_mut_ptr().cast(), std::mem::size_of_val(&pids[..]) as i32) };
            if found <= 0 {
                return Err(io::Error::last_os_error());
            }
            if (found as usize) < pids.len() {
                pids.truncate(found as usize);
                break;
            }
            pids.resize(pids.len() * 2, 0);
        }
        // Side by side: somebody waits for it.
        std::thread::scope(|scope| {
            let parts: Vec<_> = pids.chunks(pids.len().div_ceil(6)).map(|pids| scope.spawn(move || one_writes(pids, dev, ino))).collect();
            Ok(parts.into_iter().map(|part| part.join().expect("a look at open files")).fold(false, |any, one| any | one))
        })
    }

    fn one_writes(pids: &[i32], dev: u64, ino: u64) -> bool {
        let empty = libc::proc_fdinfo { proc_fd: 0, proc_fdtype: 0 };
        let mut open = vec![empty; 1024];
        for &pid in pids {
            let count = loop {
                let size = std::mem::size_of_val(&open[..]);
                let filled = unsafe { libc::proc_pidinfo(pid, libc::PROC_PIDLISTFDS, 0, open.as_mut_ptr().cast(), size as i32) };
                // It ended, or belongs to someone else.
                if filled <= 0 {
                    break 0;
                }
                if (filled as usize) < size {
                    break filled as usize / std::mem::size_of::<libc::proc_fdinfo>();
                }
                open.resize(open.len() * 2, empty);
            };
            for one in open[..count].iter().filter(|one| one.proc_fdtype == libc::PROX_FDTYPE_VNODE as u32) {
                let mut info = std::mem::MaybeUninit::<OpenFile>::uninit();
                let size = std::mem::size_of::<OpenFile>() as i32;
                // Closed since, when it is not filled.
                if unsafe { libc::proc_pidfdinfo(pid, one.proc_fd, PROC_PIDFDVNODEINFO, info.as_mut_ptr().cast(), size) } != size {
                    continue;
                }
                let info = unsafe { info.assume_init() };
                let stat = &info.node.vi_stat;
                if info.flags & FWRITE != 0 && stat.vst_ino == ino && u64::from(stat.vst_dev) == dev {
                    return true;
                }
            }
        }
        false
    }
}

#[cfg(windows)]
mod system {
    use super::*;
    use std::os::windows::{fs::OpenOptionsExt, io::AsRawHandle};
    use windows_sys::Win32::Foundation::{GENERIC_READ, GENERIC_WRITE};
    use windows_sys::Win32::Storage::FileSystem::{
        FileDispositionInfo, FileDispositionInfoEx, SetFileInformationByHandle, DELETE, FILE_DISPOSITION_FLAG_DELETE, FILE_DISPOSITION_FLAG_POSIX_SEMANTICS, FILE_DISPOSITION_INFO,
        FILE_DISPOSITION_INFO_EX, FILE_SHARE_READ,
    };

    /// While this handle is open others can read the file, but not write to it, rename it, delete it or put another at
    /// its name. It is not to be had while one of them can; most only take a moment.
    fn hold(path: &Path, access: u32) -> AppResult<File> {
        let since = Instant::now();
        loop {
            match OpenOptions::new().access_mode(access).share_mode(FILE_SHARE_READ).open(path) {
                Ok(file) => return Ok(file),
                Err(err) if err.kind() == io::ErrorKind::NotFound => return Err(AppError::conflict(None)),
                // "Access denied" is also what it says of one that is just being replaced.
                Err(err) if (AppError::is_in_use(&err) || err.kind() == io::ErrorKind::PermissionDenied) && since.elapsed() < PATIENCE => std::thread::sleep(Duration::from_millis(5)),
                Err(err) => return Err(refused(err, path)),
            }
        }
    }

    pub fn put(target: &Path, bytes: &[u8], was: &str) -> AppResult<()> {
        in_place::write_into(hold(target, GENERIC_READ | GENERIC_WRITE)?, target, bytes, was, pathkey::is_in_wsl(target), in_place::write_at, File::set_len)
    }

    pub fn remove(path: &Path, was: &str) -> AppResult<()> {
        let at = |e| AppError::io_at(e, path.display());
        let file = hold(path, GENERIC_READ | DELETE)?;
        same(file.try_clone().map_err(at)?, path, was)?;
        let mark = |class, info: *const std::ffi::c_void, size| unsafe { SetFileInformationByHandle(file.as_raw_handle(), class, info, size as u32) } != 0;
        // The name goes at once, also when another program is reading the file. Not every disk can do that.
        let at_once = FILE_DISPOSITION_INFO_EX { Flags: FILE_DISPOSITION_FLAG_DELETE | FILE_DISPOSITION_FLAG_POSIX_SEMANTICS };
        let once_closed = FILE_DISPOSITION_INFO { DeleteFile: 1 };
        if mark(FileDispositionInfoEx, (&raw const at_once).cast(), size_of_val(&at_once)) || mark(FileDispositionInfo, (&raw const once_closed).cast(), size_of_val(&once_closed)) {
            return Ok(());
        }
        Err(refused(io::Error::last_os_error(), path))
    }
}

#[cfg(not(any(windows, target_os = "macos")))]
mod system {
    use super::*;

    pub fn put(target: &Path, bytes: &[u8], was: &str) -> AppResult<()> {
        put_in(&prepared(target, bytes, was)?, target, was)
    }

    pub fn remove(path: &Path, was: &str) -> AppResult<()> {
        same_at(path, was)?;
        fs::remove_file(path).map_err(|e| AppError::io_at(e, path.display()))
    }
}

#[cfg(test)]
#[path = "replace_tests.rs"]
mod tests;

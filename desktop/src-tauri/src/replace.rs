//! Putting a file in the place of another without losing what a third program writes to that one meanwhile.
//!
//! Between looking at a file and renaming another over it there is always a moment. What closes it:
//! - macOS: the two files are swapped, and the one that was displaced is looked at afterwards, once no program has it
//!   open for writing any more. When it is not the one that was meant, they are swapped back; at once when another
//!   file had been renamed over it, or a program that reads the file meanwhile goes on without what was in that one.
//! - Windows: from the look until the replacement the file is held so that nobody else can write to it, and that is
//!   refused while somebody has it open for writing. Only where a file cannot be replaced while it is held (FAT, some
//!   network drives) is it let go right before.
//! - Where files cannot be swapped (anything but APFS; other systems): the old one is set aside and looked at before
//!   the new one takes its place, which must be free. When it is not the one that was meant it goes back, or beside
//!   the file when its place is taken. exFAT has no way to take a place only when it is free: there a file that is
//!   renamed to it in that very moment is lost.

use crate::disk;
use crate::error::{AppError, AppResult};
use std::ffi::OsString;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read};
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
    same_at(target, was)?;
    // Renaming over a file works wherever its folder is writable, even when this user may not
    // write the file itself (read-only, someone else's). Opening it for writing asks the OS.
    patiently(|| OpenOptions::new().write(true).open(target)).map_err(|err| refused(err, target))?;
    let new = write_beside(target, bytes).map_err(at)?;
    system::put(&new, target, was, bytes)
}

/// Deletes a file with this content.
pub fn remove(path: &Path, was: &str) -> AppResult<()> {
    system::remove(path, was)
}

/// What it is that does not let a file be written, replaced or deleted.
fn refused(err: io::Error, path: &Path) -> AppError {
    let denied = err.kind() == io::ErrorKind::PermissionDenied;
    let read_only = denied && fs::metadata(path).is_ok_and(|meta| meta.permissions().readonly());
    // Windows also says "access denied" when a program has the file open and does not let it go.
    if cfg!(windows) && denied && !read_only && OpenOptions::new().write(true).open(path).is_ok() {
        return AppError::new("in-use", path.display().to_string());
    }
    let error = AppError::io_at(err, path.display());
    AppError { read_only: error.read_only || read_only, ..error }
}

/// Tries again for a moment while another program has the file. Only Windows says so.
fn patiently<T>(mut attempt: impl FnMut() -> io::Result<T>) -> io::Result<T> {
    let since = Instant::now();
    loop {
        match attempt() {
            Err(err) if AppError::is_in_use(&err) && since.elapsed() < PATIENCE => std::thread::sleep(Duration::from_millis(5)),
            other => return other,
        }
    }
}

/// Gives a file whose text would be lost a name of its own beside `target`: `plan (2).md`.
#[cfg_attr(windows, allow(dead_code))]
fn keep_beside(file: &Path, target: &Path) -> AppResult<()> {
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
            other => return other.map_err(|e| AppError::io_at(e, file.display())),
        }
    }
    unreachable!("there is always a next number")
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

/// Whether the file at `path` is this one, and not one that was renamed over it.
#[cfg(unix)]
fn is_at(file: &File, path: &Path) -> io::Result<bool> {
    use std::os::unix::fs::MetadataExt;
    let this = file.metadata()?;
    match fs::metadata(path) {
        Ok(there) => Ok((there.dev(), there.ino()) == (this.dev(), this.ino())),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(err) => Err(err),
    }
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
        disk::rename_new(&aside, target).or_else(|_| keep_beside(&aside, target))?;
        Err(unused(err))
    };
    if let Err(err) = same_at(&aside, was) {
        return back(err);
    }
    match disk::rename_new(new, target) {
        Ok(()) => discard(&aside, target, was),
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
    use std::io::Write;
    use std::os::unix::ffi::OsStrExt;
    use std::os::unix::fs::MetadataExt;

    fn in_use(path: &Path) -> AppError {
        AppError::new("in-use", path.display().to_string())
    }

    pub fn put(new: &Path, target: &Path, was: &str, bytes: &[u8]) -> AppResult<()> {
        let at = |e| AppError::io_at(e, target.display());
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
        match swap(new, target) {
            Ok(()) => {}
            Err(err) if err.kind() == io::ErrorKind::NotFound => return Err(unused(AppError::conflict(None))),
            Err(err) => return Err(unused(at(err))),
        }
        // `new` is the displaced file from here on.
        let old = new;
        // Another was renamed over it in between. It goes back at once: who reads the file now goes on without it.
        if !is_at(&looked, old).map_err(at)? {
            put_back(old, target, bytes)?;
            return Err(AppError::conflict(disk::stat(target)?));
        }
        match last_look(old, target, was) {
            Ok(()) => {
                fs::remove_file(old).unwrap_or_else(|err| eprintln!("DocDazi: {}: {err}", old.display()));
                Ok(())
            }
            Err(err) => {
                put_back(old, target, bytes)?;
                Err(err)
            }
        }
    }

    pub fn remove(path: &Path, was: &str) -> AppResult<()> {
        let at = |e| AppError::io_at(e, path.display());
        same_at(path, was)?;
        let aside = temporary_beside(path).map_err(at)?;
        disk::rename_new(path, &aside).map_err(at)?;
        match last_look(&aside, path, was) {
            Ok(()) => fs::remove_file(&aside).map_err(at),
            Err(err) => {
                disk::rename_new(&aside, path).or_else(|_| keep_beside(&aside, path))?;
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

    /// The displaced file goes back to its place. What was written to the one with `bytes` in between follows it.
    fn put_back(old: &Path, target: &Path, bytes: &[u8]) -> AppResult<()> {
        let at = |e| AppError::io_at(e, target.display());
        if swap(old, target).is_err() {
            // Gone since: then it is free.
            return disk::rename_new(old, target).or_else(|_| keep_beside(old, target));
        }
        let ours = old;
        if !is_written_to(ours).map_err(at)? {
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
        keep_beside(ours, target)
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
    use std::os::windows::fs::OpenOptionsExt;
    use windows_sys::Win32::Storage::FileSystem::{FILE_SHARE_DELETE, FILE_SHARE_READ};

    /// While this handle is open others may read the file, rename and delete it, but not write to it. It is not to be
    /// had while one of them can.
    fn hold(path: &Path) -> io::Result<File> {
        OpenOptions::new().read(true).share_mode(FILE_SHARE_READ | FILE_SHARE_DELETE).open(path)
    }

    pub fn put(new: &Path, target: &Path, was: &str, _bytes: &[u8]) -> AppResult<()> {
        let done = held(target, was, || fs::rename(new, target));
        if done.is_err() {
            let _ = fs::remove_file(new);
        }
        done
    }

    pub fn remove(path: &Path, was: &str) -> AppResult<()> {
        held(path, was, || fs::remove_file(path))
    }

    /// Runs `change` while nobody can write to the file, after a look at what it is.
    fn held(path: &Path, was: &str, change: impl Fn() -> io::Result<()>) -> AppResult<()> {
        let at = |e| AppError::io_at(e, path.display());
        let since = Instant::now();
        loop {
            let file = match patiently(|| hold(path)) {
                Ok(file) => file,
                Err(err) if err.kind() == io::ErrorKind::NotFound => return Err(AppError::conflict(None)),
                Err(err) => return Err(at(err)),
            };
            same(file.try_clone().map_err(at)?, path, was)?;
            let done = change().or_else(|_| {
                // Not every disk replaces a file that is open.
                drop(file);
                change()
            });
            match done {
                // A virus scanner or an indexer may be looking at one of the two.
                Err(err) if (AppError::is_in_use(&err) || err.kind() == io::ErrorKind::PermissionDenied) && since.elapsed() < PATIENCE => std::thread::sleep(Duration::from_millis(10)),
                other => return other.map_err(|err| refused(err, path)),
            }
        }
    }
}

#[cfg(not(any(windows, target_os = "macos")))]
mod system {
    use super::*;

    pub fn put(new: &Path, target: &Path, was: &str, _bytes: &[u8]) -> AppResult<()> {
        put_in(new, target, was)
    }

    pub fn remove(path: &Path, was: &str) -> AppResult<()> {
        same_at(path, was)?;
        fs::remove_file(path).map_err(|e| AppError::io_at(e, path.display()))
    }
}

#[cfg(test)]
#[path = "replace_tests.rs"]
mod tests;

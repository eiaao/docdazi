//! Read-only Git queries: the state of the files in a folder (macOS GitStatus). The commands are
//! pinned so that neither the repository nor the user's configuration can start other programs or
//! change the output. What changed inside a file since it was seen is not asked of Git (seen.rs); its history is
//! looked at in git_log.rs.

use crate::error::{AppError, AppResult};
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet};
use std::io;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

pub fn command(folder: &Path) -> Command {
    let mut git = Command::new("git");
    git.args(["-c", "core.fsmonitor=false", "-C"]).arg(folder);
    // Never takes the index lock away from a commit running in a terminal.
    git.env("GIT_OPTIONAL_LOCKS", "0").stdin(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        git.creation_flags(CREATE_NO_WINDOW);
    }
    git
}

/// Standard output, or `None` when the command exits with an error or there is no Git.
fn answer(git: &mut Command) -> io::Result<Option<Vec<u8>>> {
    match git.output() {
        Ok(output) => Ok(output.status.success().then_some(output.stdout)),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum FileState {
    Modified,
    Added,
    Untracked,
    Conflicted,
    Ignored,
}

/// The two status columns of `git status --porcelain`. Deleted files are not on the tree.
fn file_state(x: u8, y: u8) -> Option<FileState> {
    Some(match (x, y) {
        (b'?', b'?') => FileState::Untracked,
        (b'!', b'!') => FileState::Ignored,
        (b'U', _) | (_, b'U') | (b'A', b'A') | (b'D', b'D') => FileState::Conflicted,
        (b'A' | b'C', _) | (_, b'A') => FileState::Added,
        (b'M' | b'R' | b'T', _) | (_, b'M' | b'R' | b'C' | b'T') => FileState::Modified,
        _ => return None,
    })
}

/// Paths are relative to the folder asked about, with `/`. Untracked and ignored folders are
/// reported once, with a trailing `/`, and cover everything inside; the folder itself is `""`.
#[derive(Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub entries: BTreeMap<String, FileState>,
    /// Folders that contain a change, including untracked folders themselves.
    pub dirty_folders: BTreeSet<String>,
}

/// `prefix` is the folder's path inside the repository: porcelain paths start at its root.
fn parse_status(output: &str, prefix: &str) -> Status {
    let mut status = Status::default();
    let mut fields = output.split_terminator('\0');
    while let Some(field) = fields.next() {
        let (x, y) = (field.as_bytes()[0], field.as_bytes()[1]);
        // A rename or copy, staged or in the work tree, is followed by its original path.
        if [x, y].iter().any(|c| b"RC".contains(c)) {
            fields.next();
        }
        let Some(state) = file_state(x, y) else { continue };
        let path = field[3..].strip_prefix(prefix).unwrap_or_default();
        status.entries.insert(path.to_string(), state);
        if state == FileState::Ignored {
            continue;
        }
        let mut folder = path.strip_suffix('/').or_else(|| path.rsplit_once('/').map(|(folder, _)| folder)).unwrap_or_default();
        while !folder.is_empty() && status.dirty_folders.insert(folder.to_string()) {
            folder = folder.rsplit_once('/').map_or("", |(parent, _)| parent);
        }
    }
    status
}

/// `None` without Git or outside a repository.
pub fn status(folder: &Path) -> AppResult<Option<Status>> {
    let at = |e| AppError::io_at(e, "git");
    let Some(prefix) = answer(command(folder).args(["rev-parse", "--show-prefix"])).map_err(at)? else { return Ok(None) };
    // Pinned so a user's status.showUntrackedFiles cannot hide untracked files; edits inside a
    // submodule belong to that repository.
    let arguments = ["status", "--porcelain=v1", "-z", "--ignored", "--untracked-files=normal", "--ignore-submodules=dirty", "--", "."];
    let Some(output) = answer(command(folder).args(arguments)).map_err(at)? else { return Ok(None) };
    let prefix = String::from_utf8_lossy(&prefix);
    Ok(Some(parse_status(&String::from_utf8_lossy(&output), prefix.trim_end_matches(['\r', '\n']))))
}

/// The folders with Git's own records of the repository around `folder`: that of the work tree (the
/// index, HEAD) and the one its work trees share (branches). None without Git or outside a repository.
pub fn records(folder: &Path) -> AppResult<Vec<PathBuf>> {
    let at = |e| AppError::io_at(e, "git");
    let Some(output) = answer(command(folder).args(["rev-parse", "--absolute-git-dir", "--git-common-dir"])).map_err(at)? else { return Ok(Vec::new()) };
    let mut records: Vec<PathBuf> = Vec::new();
    for line in String::from_utf8_lossy(&output).lines() {
        // The second is relative to `folder` unless it is elsewhere.
        let dir = crate::pathkey::normalize(&folder.join(line).to_string_lossy())?;
        if !records.iter().any(|known| dir.starts_with(known)) {
            records.push(dir);
        }
    }
    Ok(records)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    fn git(folder: &Path, args: &[&str]) {
        let output = Command::new("git").env("GIT_CONFIG_GLOBAL", "/dev/null").arg("-C").arg(folder).args(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "core.autocrlf=false"]).args(args).output().unwrap();
        assert!(output.status.success(), "{args:?}: {}", String::from_utf8_lossy(&output.stderr));
    }

    fn repo() -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        git(dir.path(), &["init", "-q"]);
        dir
    }

    #[test]
    fn status_paths_are_relative_to_the_folder() {
        let output = " M docs/a/b/f.md\0R  docs/kept.md\0docs/keep.md\0A  docs/staged.md\0?? docs/newdir/\0!! docs/dist/\0UU docs/merge.md\0 D docs/gone.md\0MM docs/both.md\0 A docs/intent.md\0";
        let status = parse_status(output, "docs/");
        let expected = [
            ("a/b/f.md", FileState::Modified),
            ("kept.md", FileState::Modified),
            ("staged.md", FileState::Added),
            ("newdir/", FileState::Untracked),
            ("dist/", FileState::Ignored),
            ("merge.md", FileState::Conflicted),
            ("both.md", FileState::Modified),
            ("intent.md", FileState::Added),
        ];
        assert_eq!(status.entries, expected.map(|(path, state)| (path.to_string(), state)).into());
        assert_eq!(status.dirty_folders, ["a", "a/b", "newdir"].map(String::from).into());
        // A one-letter original path after a rename in the work tree is not a record of its own.
        assert_eq!(parse_status(" R docs/b.md\0a\0 M docs/next.md\0", "docs/").entries.len(), 2);
        // Run inside an untracked folder, git reports only that folder.
        assert_eq!(parse_status("?? docs/\0", "docs/").entries[""], FileState::Untracked);
    }

    #[test]
    fn status_of_a_real_repository_and_of_a_plain_folder() {
        let plain = tempfile::tempdir().unwrap();
        assert_eq!(status(plain.path()).unwrap(), None);
        let repo = repo();
        let sub = repo.path().join("文档");
        fs::create_dir(&sub).unwrap();
        fs::write(sub.join("tracked.md"), "a").unwrap();
        git(repo.path(), &["add", "."]);
        git(repo.path(), &["commit", "-qm", "init"]);
        fs::write(sub.join("tracked.md"), "b").unwrap();
        fs::write(sub.join("新.md"), "c").unwrap();
        // A user setting must not hide untracked files.
        git(repo.path(), &["config", "status.showUntrackedFiles", "no"]);
        let expected = [("tracked.md", FileState::Modified), ("新.md", FileState::Untracked)];
        assert_eq!(status(&sub).unwrap().unwrap().entries, expected.map(|(path, state)| (path.to_string(), state)).into());
    }

    /// What the front end hides with "Hide Files Ignored by Git" (folder.svelte.js).
    #[test]
    fn ignored_files_are_the_ones_git_ignores() {
        let repo = repo();
        let write = |name: &str, text: &str| {
            let path = repo.path().join(name);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, text).unwrap();
        };
        write(".gitignore", "out/\n*.log\n!keep.log\n");
        write("docs/.gitignore", "private.md\n");
        for name in ["tracked.log", "keep.log", "debug.log", "out/deep/page.md", "private.md", "docs/private.md", "docs/guide.md", "docs/new/draft.md", "docs/new/run.log"] {
            write(name, "x");
        }
        git(repo.path(), &["add", "-f", ".gitignore", "tracked.log", "docs/.gitignore", "docs/guide.md"]);
        let ignored = |folder: &str| {
            let status = status(&repo.path().join(folder)).unwrap().unwrap();
            status.entries.into_iter().filter(|(_, state)| *state == FileState::Ignored).map(|(path, _)| path).collect::<Vec<_>>()
        };
        assert_eq!(ignored(""), ["debug.log", "docs/new/run.log", "docs/private.md", "out/"]);
        assert_eq!(ignored("docs"), ["new/run.log", "private.md"]);
        assert_eq!(ignored("out/deep"), [""]);
    }

    #[test]
    fn the_state_is_read_without_starting_programs_of_the_repository() {
        let repo = repo();
        let file = repo.path().join("note.md");
        fs::write(&file, "staged\n").unwrap();
        git(repo.path(), &["add", "note.md"]);
        // Each of these would leave a file behind if it ran.
        let marker = repo.path().join("ran");
        let script = repo.path().join("script.sh");
        fs::write(&script, format!("#!/bin/sh\ntouch '{}'\nexit 1\n", marker.to_string_lossy().replace('\\', "/"))).unwrap();
        #[cfg(unix)]
        fs::set_permissions(&script, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
        let script = script.to_string_lossy().replace('\\', "/");
        git(repo.path(), &["config", "core.fsmonitor", &script]);
        git(repo.path(), &["config", "diff.external", &script]);
        git(repo.path(), &["config", "diff.interHunkContext", "9"]);

        assert!(status(repo.path()).unwrap().is_some());
        assert!(!marker.exists());
        // The check above would have seen it run.
        let _ = Command::new("git").arg("-C").arg(repo.path()).arg("status").output().unwrap();
        assert!(marker.exists());
    }
}

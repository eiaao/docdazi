//! Git history to look at: the line of a branch, what a commit changed, two versions beside each other. Not to be
//! confused with the versions the app keeps itself (history.rs). Nothing here changes a repository, and nothing of a
//! repository or of the user's configuration is started or decides what comes out.
//!
//! Commits and contents are asked for by their full id only, so that nothing written by anyone can be taken for an
//! option or an expression. Paths are relative to the folder, with `/`, and mean only themselves. In a folder inside a
//! larger repository only what concerns that folder counts.
//!
//! Every request that runs Git names its `Turn`: a later one of the same name ends the programs of an earlier one,
//! which answers `stale`.

use crate::compare::{self, Change};
use crate::disk;
use crate::encoding;
use crate::error::{AppError, AppResult};
use crate::git;
use crate::pathkey;
use serde::{Deserialize, Deserializer, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};

/// The largest text shown with its changes, as for what other programs changed (seen.rs).
const TEXT_LIMIT: u64 = 1 << 20;
/// The largest picture or PDF.
const BYTES_LIMIT: u64 = 50 << 20;

/// The full name of a commit or of what a file held.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
pub struct Id(String);

impl<'de> Deserialize<'de> for Id {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let id = String::deserialize(deserializer)?;
        Id::read(&id).ok_or_else(|| serde::de::Error::custom(format!("not the full id of an object: {id}")))
    }
}

impl std::fmt::Display for Id {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl Id {
    fn read(text: &str) -> Option<Id> {
        (matches!(text.len(), 40 | 64) && text.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))).then(|| Id(text.into()))
    }

    /// Git writes zeros where there is nothing, or nothing that has a name yet.
    fn read_some(text: &str) -> Option<Id> {
        Id::read(text).filter(|id| id.0.bytes().any(|b| b != b'0'))
    }
}

// ---------------------------------------------------------------- running Git

/// `of`: what the answer is for, such as the commit shown in one tab. `no` rises with every request for it.
#[derive(Debug, Clone, Deserialize)]
pub struct Turn {
    pub of: String,
    pub no: u64,
}

/// The programs of one request.
#[derive(Default)]
struct Running {
    /// `None` once a later request took the turn.
    children: Mutex<Option<Vec<Arc<Mutex<Child>>>>>,
}

fn stale() -> AppError {
    AppError::stale("a later request took its place")
}

impl Running {
    fn end(&self) {
        for child in self.children.lock().expect("git programs").take().into_iter().flatten() {
            // It may have ended by itself.
            let _ = child.lock().expect("git program").kill();
        }
    }

    fn is_over(&self) -> bool {
        self.children.lock().expect("git programs").is_none()
    }

    /// Runs a command, whose output `read` takes. When that is satisfied early the program is ended.
    fn read<T>(&self, command: &mut Command, input: Vec<u8>, read: impl FnOnce(&mut BufReader<std::process::ChildStdout>) -> io::Result<(T, bool)>) -> AppResult<T> {
        command.stdin(if input.is_empty() { Stdio::null() } else { Stdio::piped() }).stdout(Stdio::piped()).stderr(Stdio::piped());
        let (child, mut output, mut errors) = {
            // Held while it starts: one that takes the turn meanwhile finds it.
            let mut children = self.children.lock().expect("git programs");
            let Some(children) = children.as_mut() else { return Err(stale()) };
            let mut child = command.spawn().map_err(|e| match e.kind() {
                io::ErrorKind::NotFound => AppError::new("no-git", "git was not found"),
                _ => AppError::io_at(e, "git"),
            })?;
            let (output, errors) = (BufReader::new(child.stdout.take().expect("piped")), child.stderr.take().expect("piped"));
            if let Some(mut stdin) = child.stdin.take() {
                // Beside the reading as well. One that ended already says why itself.
                std::thread::spawn(move || stdin.write_all(&input));
            }
            let child = Arc::new(Mutex::new(child));
            children.push(child.clone());
            (child, output, errors)
        };
        // Read beside the output, so that neither waits for the other.
        let errors = std::thread::spawn(move || {
            let mut said = Vec::new();
            errors.read_to_end(&mut said).map(|_| said)
        });
        let found = read(&mut output);
        let enough = !matches!(found, Ok((_, false)));
        drop(output);
        let status = {
            let mut child = child.lock().expect("git program");
            if enough {
                let _ = child.kill();
            }
            child.wait().map_err(|e| AppError::io_at(e, "git"))?
        };
        let said = errors.join().expect("a panic ends the program").map_err(|e| AppError::io_at(e, "git"))?;
        if self.is_over() {
            return Err(stale());
        }
        let (found, _) = found.map_err(|e| failed(&said).unwrap_or_else(|| AppError::io_at(e, "git")))?;
        if !enough && !status.success() {
            return Err(failed(&said).unwrap_or_else(|| AppError::new("git", status.to_string())));
        }
        Ok(found)
    }

    fn output(&self, command: &mut Command) -> AppResult<Vec<u8>> {
        self.read(command, Vec::new(), |output| {
            let mut all = Vec::new();
            output.read_to_end(&mut all)?;
            Ok((all, false))
        })
    }
}

/// What Git said went wrong, in its words.
fn failed(said: &[u8]) -> Option<AppError> {
    let said = String::from_utf8_lossy(said);
    (!said.trim().is_empty()).then(|| AppError::new("git", said.trim()))
}

fn command(folder: &Path) -> Command {
    let mut command = git::command(folder);
    // What this program was started with says nothing about the repository of the folder. The user's own configuration
    // is where a folder of another user is allowed.
    for (name, _) in std::env::vars_os() {
        let name = name.to_string_lossy();
        if name.starts_with("GIT_") && !["GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GIT_CONFIG_NOSYSTEM", "GIT_EXEC_PATH"].contains(&name.as_ref()) {
            command.env_remove(name.as_ref());
        }
    }
    command
        .env("GIT_OPTIONAL_LOCKS", "0")
        // What a partial clone left out is not fetched; older versions know only the second.
        .env("GIT_NO_LAZY_FETCH", "1")
        .env("GIT_ALLOW_PROTOCOL", "")
        .env("GIT_TERMINAL_PROMPT", "0")
        .args(["--no-pager", "--literal-pathspecs"]);
    for pinned in ["log.showSignature=false", "log.showRoot=true", "log.follow=false", "log.excludeDecoration=", "i18n.logOutputEncoding=UTF-8", "core.warnAmbiguousRefs=false", "diff.renameLimit=400"] {
        command.args(["-c", pinned]);
    }
    command
}

/// `log`, whose records are read by `commits`.
fn log(folder: &Path) -> Command {
    let mut log = command(folder);
    log.args(["log", "-z", "--no-color", "--no-ext-diff", "--no-textconv", "--no-show-signature", "--encoding=UTF-8", "--decorate=full", "--decorate-refs=refs/tags/"]);
    log.arg("--format=tformat:%x01%H%x00%P%x00%ct%x00%an%x00%D%x00%B%x00");
    log
}

/// How files are listed; read by `Entries`.
const RAW: [&str; 11] = ["--raw", "-r", "-z", "--no-abbrev", "--find-renames", "--no-ext-diff", "--no-textconv", "--no-color", "--ignore-submodules=dirty", "-O/dev/null", "--relative"];

/// Latest requests by what they are for.
#[derive(Default)]
pub struct Turns(Mutex<HashMap<String, (u64, Arc<Running>)>>);

impl Turns {
    fn take(&self, turn: &Turn) -> AppResult<Arc<Running>> {
        let mut turns = self.0.lock().expect("git turns");
        if let Some((latest, running)) = turns.get(&turn.of) {
            // Requests may get here in another order than they were made.
            if *latest > turn.no {
                return Err(stale());
            }
            running.end();
        }
        let running = Arc::new(Running { children: Mutex::new(Some(Vec::new())) });
        turns.insert(turn.of.clone(), (turn.no, running.clone()));
        Ok(running)
    }

    /// Ends all that runs for what begins with `of`: a tab that closed.
    pub fn stop(&self, of: &str) {
        self.0.lock().expect("git turns").retain(|name, (_, running)| {
            let stays = !name.starts_with(of);
            if !stays {
                running.end();
            }
            stays
        });
    }
}

// ---------------------------------------------------------------- the repository

#[derive(Debug, PartialEq, Serialize)]
pub struct Branch {
    /// As it is called: `main`, `origin/main`.
    pub name: String,
    pub remote: bool,
    pub id: Id,
    /// When its latest commit was made, in seconds since 1970.
    pub time: i64,
}

#[derive(Debug, PartialEq, Serialize)]
pub struct Repository {
    /// The branch that is checked out; none when a commit is (detached).
    pub branch: Option<String>,
    /// Its latest commit; none when there is no commit yet.
    pub head: Option<Id>,
    /// Local ones, then remote ones, by name.
    pub branches: Vec<Branch>,
    /// The folder is all of the repository.
    pub whole: bool,
}

fn lossy(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes).into_owned()
}

/// `None` outside a repository.
pub fn repository(turns: &Turns, turn: &Turn, folder: &Path) -> AppResult<Option<Repository>> {
    let git = turns.take(turn)?;
    let (place, refs) = std::thread::scope(|threads| {
        // In English, to tell the one failure that is none.
        let place = threads.spawn(|| git.output(command(folder).env("LC_ALL", "C").args(["rev-parse", "--show-prefix"])));
        let refs = git.output(command(folder).args(["for-each-ref", "--format=%(HEAD)%00%(refname)%00%(objectname)%00%(symref)%00%(committerdate:unix)", "refs/heads/", "refs/remotes/"]));
        (place.join().expect("a panic ends the program"), refs)
    });
    let prefix = match place {
        Err(err) if err.code == "git" && err.message.contains("not a git repository") => return Ok(None),
        place => lossy(&place?),
    };
    let (mut branch, mut head) = (None, None);
    let mut branches = Vec::new();
    for line in lossy(&refs?).lines() {
        let mut fields = line.split('\0');
        let mut field = || fields.next().unwrap_or_default();
        let (current, name, id, link, time) = (field() == "*", field(), Id::read(field()), field(), field().parse());
        let (Some(id), Ok(time)) = (id.filter(|_| link.is_empty()), time) else { continue };
        let (name, remote) = match name.strip_prefix("refs/heads/") {
            Some(name) => (name, false),
            None => (name.trim_start_matches("refs/remotes/"), true),
        };
        if current {
            (branch, head) = (Some(name.to_string()), Some(id.clone()));
        }
        branches.push(Branch { name: name.into(), remote, id, time });
    }
    if head.is_none() {
        // Quiet about there being none, which is no failure.
        let ask = |args: &[&str]| match git.output(command(folder).args(args)) {
            Ok(answer) => Ok(Some(lossy(&answer).trim().to_string())),
            Err(err) if err.code == "git" => Ok(None),
            Err(err) => Err(err),
        };
        head = ask(&["rev-parse", "--quiet", "--verify", "HEAD^{commit}"])?.and_then(|id| Id::read(&id));
        branch = ask(&["symbolic-ref", "--quiet", "--short", "HEAD"])?;
    }
    Ok(Some(Repository { branch, head, branches, whole: prefix.trim().is_empty() }))
}

// ---------------------------------------------------------------- commits

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Commit {
    pub id: Id,
    pub parents: Vec<Id>,
    /// The first paragraph of the message, on one line.
    pub subject: String,
    pub message: String,
    pub author: String,
    /// When it was committed, in seconds since 1970.
    pub time: i64,
    pub tags: Vec<String>,
    /// In the history of a file: what it was called then.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
}

#[derive(Debug, PartialEq, Serialize)]
pub struct Line {
    pub commits: Vec<Commit>,
    /// Where the next stretch begins: its commit, and what the file was called there.
    pub next: Option<Next>,
    /// The repository has only the latest part of its history, and this is where that begins.
    pub cut: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Next {
    pub from: Id,
    pub path: Option<String>,
}

/// Git gives messages in UTF-8 when they say what they are in. Others are read as files are.
fn text(bytes: &[u8]) -> String {
    match std::str::from_utf8(bytes) {
        Ok(text) => text.to_string(),
        Err(_) => encoding::decode(bytes).map_or_else(|| lossy(bytes), |(text, _)| text),
    }
}

/// One field of a record that ends with NUL; `None` at the end.
fn field(output: &mut impl BufRead) -> io::Result<Option<Vec<u8>>> {
    let mut bytes = Vec::new();
    if output.read_until(0, &mut bytes)? == 0 {
        return Ok(None);
    }
    if bytes.pop() != Some(0) {
        return Err(io::ErrorKind::UnexpectedEof.into());
    }
    Ok(Some(bytes))
}

/// The commits of `log`, each with the files that were listed for it, until `take` has enough.
fn commits(output: &mut impl BufRead, mut take: impl FnMut(Commit, Vec<Entry>) -> bool) -> io::Result<bool> {
    let odd = || io::Error::new(io::ErrorKind::InvalidData, "git log answered in a form that is not known");
    let mut start = field(output)?;
    while let Some(id) = start {
        let mut next = || field(output)?.ok_or_else(odd);
        let id = id.strip_prefix(b"\x01").and_then(|id| Id::read(&lossy(id))).ok_or_else(odd)?;
        let parents = lossy(&next()?).split_whitespace().filter_map(Id::read).collect();
        let time = lossy(&next()?).trim().parse().map_err(|_| odd())?;
        let author = text(&next()?);
        let tags = lossy(&next()?).split(", ").filter_map(|name| name.strip_prefix("tag: refs/tags/").map(str::to_string)).collect();
        let message = text(&next()?).trim().replace("\r\n", "\n");
        let subject = message.lines().take_while(|line| !line.trim().is_empty()).map(str::trim).collect::<Vec<_>>().join(" ");
        // The end of the record; files begin on a line of their own.
        if !next()?.is_empty() {
            return Err(odd());
        }
        let mut files = Vec::new();
        start = field(output)?;
        while let Some(head) = start.as_deref().and_then(|bytes| bytes.strip_prefix(b"\n").or(Some(bytes))).filter(|bytes| bytes.starts_with(b":")) {
            files.extend(entry(&lossy(head), || field(output)?.ok_or_else(odd))?);
            start = field(output)?;
        }
        if take(Commit { id, parents, subject, message, author, time, tags, path: None }, files) {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Whether a commit without parents had some that this repository does not have.
fn is_cut(git: &Running, folder: &Path, id: &Id) -> AppResult<bool> {
    let commit = git.output(command(folder).args(["cat-file", "commit", &id.0]))?;
    Ok(commit.split(|&b| b == b'\n').take_while(|line| !line.is_empty()).any(|line| line.starts_with(b"parent ")))
}

/// Whether the folder is all of the repository. Limited to a path Git would leave out commits that changed no file.
fn is_whole(git: &Running, folder: &Path) -> AppResult<bool> {
    // Mostly it need not be asked: here is the repository, or in a linked work tree the file that says where.
    let own = folder.join(".git");
    if own.is_file() || own.join("HEAD").exists() {
        return Ok(true);
    }
    Ok(lossy(&git.output(command(folder).args(["rev-parse", "--show-prefix"]))?).trim().is_empty())
}

/// `count` commits by first parents from `from` (HEAD when there is none), the newest first. With `path` those that changed this file,
/// under the names it had.
pub fn line(turns: &Turns, turn: &Turn, folder: &Path, from: Option<&Id>, path: Option<&str>, count: usize) -> AppResult<Line> {
    let git = turns.take(turn)?;
    let mut commits_found: Vec<Commit> = Vec::new();
    let mut from = from.map_or("HEAD".to_string(), |id| id.0.clone());
    let mut path = path.map(str::to_string);
    loop {
        let mut log = log(folder);
        // One more says whether there is more.
        log.args(["--first-parent", &format!("--max-count={}", count + 1 - commits_found.len())]);
        if path.is_some() {
            log.args(RAW).args(["--no-renames", "--diff-merges=first-parent"]);
        }
        log.args([&from, "--"]);
        match &path {
            Some(path) => {
                log.arg(path);
            }
            None if is_whole(&git, folder)? => {}
            None => {
                log.arg(".");
            }
        }
        let mut began = None;
        git.read(&mut log, Vec::new(), |output| {
            let enough = commits(output, |mut commit, files| {
                commit.path.clone_from(&path);
                let first = path.is_some() && files.iter().any(|file| file.state == State::Added);
                commits_found.push(commit);
                // It may have had another name before.
                if first {
                    began = Some(commits_found.len() - 1);
                }
                first || commits_found.len() > count
            })?;
            Ok(((), enough))
        })?;
        let Some(at) = began.filter(|at| *at < count) else { break };
        let begun = commits_found[at].clone();
        let Some(parent) = begun.parents.first() else { break };
        let files = files_of(&git, folder, &begun.id)?;
        if let Some(before) = files.into_iter().find(|file| Some(&file.path) == path.as_ref()).and_then(|file| file.from) {
            path = Some(before);
        }
        // Without another name it may have been there earlier, and deleted.
        from = parent.0.clone();
    }
    let next = (commits_found.len() > count).then(|| commits_found.pop()).flatten().map(|commit| Next { from: commit.id, path: commit.path });
    let cut = match commits_found.last() {
        Some(last) if next.is_none() && last.parents.is_empty() => is_cut(&git, folder, &last.id)?,
        _ => false,
    };
    Ok(Line { commits: commits_found, next, cut })
}

/// How many commits each merge brought in, for the merges among the commits by first parents from `from` until before `until`.
pub fn merges(turns: &Turns, turn: &Turn, folder: &Path, from: &Id, until: Option<&Id>) -> AppResult<HashMap<Id, usize>> {
    let git = turns.take(turn)?;
    let range = |command: &mut Command| {
        command.arg(&from.0);
        if let Some(until) = until {
            command.arg(format!("^{}", until.0));
        }
        command.arg("--");
    };
    let mut known: HashMap<String, Vec<String>> = HashMap::new();
    let mut all = command(folder);
    all.args(["rev-list", "--parents"]);
    range(&mut all);
    for line in lossy(&git.output(&mut all)?).lines() {
        let mut ids = line.split(' ').map(str::to_string);
        known.insert(ids.next().unwrap_or_default(), ids.collect());
    }
    // In a folder of a larger repository only commits that changed something there count; merges inside a merge did not.
    let here: Option<HashSet<String>> = if is_whole(&git, folder)? {
        None
    } else {
        let mut here = command(folder);
        here.args(["rev-list", "--full-history", "--no-merges"]);
        range(&mut here);
        here.arg(".");
        Some(lossy(&git.output(&mut here)?).lines().map(str::to_string).collect())
    };
    let mut line = Vec::new();
    let mut at = Some(&from.0);
    while let Some((id, parents)) = at.and_then(|id| known.get_key_value(id)) {
        line.push((id, parents));
        at = parents.first();
    }
    // From the oldest: what is reachable from a merge and was not from the ones before came with it.
    let mut taken: HashSet<&String> = HashSet::new();
    let mut counts = HashMap::new();
    for (id, parents) in line.into_iter().rev() {
        taken.insert(id);
        if parents.len() < 2 {
            continue;
        }
        let mut waiting: Vec<&String> = parents[1..].iter().collect();
        let mut count = 0;
        while let Some(id) = waiting.pop() {
            let Some((id, parents)) = known.get_key_value(id) else { continue };
            if taken.insert(id) {
                count += usize::from(here.as_ref().is_none_or(|here| here.contains(id)));
                waiting.extend(parents);
            }
        }
        counts.insert(Id(id.clone()), count);
    }
    Ok(counts)
}

/// Commits, and how many were gone through until the last of them; none when that were all.
#[derive(Debug, PartialEq, Serialize)]
pub struct Part {
    pub commits: Vec<Commit>,
    pub next: Option<usize>,
}

/// What a merge brought in, the newest first, without the first `skip`.
pub fn merged(turns: &Turns, turn: &Turn, folder: &Path, id: &Id, skip: usize, count: usize) -> AppResult<Part> {
    let git = turns.take(turn)?;
    let mut log = log(folder);
    log.args(["--date-order", "--full-history", &format!("--skip={skip}"), &format!("--max-count={}", count + 1), &format!("{}^@", id.0), &format!("^{}^1", id.0)]);
    if !is_whole(&git, folder)? {
        log.args(["--no-merges", "--", "."]);
    }
    let mut found = Vec::new();
    git.read(&mut log, Vec::new(), |output| {
        commits(output, |commit, _| {
            found.push(commit);
            false
        })?;
        Ok(((), false))
    })?;
    let more = found.len() > count;
    found.truncate(count);
    Ok(Part { commits: found, next: more.then_some(skip + count) })
}

/// Commits reachable from `from`, also inside merges, whose message or author has `query` in it or whose id begins
/// with it. `skip`: how many were gone through before.
pub fn search(turns: &Turns, turn: &Turn, folder: &Path, from: &Id, query: &str, skip: usize, count: usize) -> AppResult<Part> {
    let git = turns.take(turn)?;
    let query = query.trim().to_lowercase();
    let mut log = log(folder);
    log.args(["--full-history", &format!("--skip={skip}"), &from.0, "--"]);
    if !is_whole(&git, folder)? {
        log.arg(".");
    }
    let (mut found, mut gone) = (Vec::new(), skip);
    let enough = git.read(&mut log, Vec::new(), |output| {
        let enough = commits(output, |commit, _| {
            gone += 1;
            if commit.id.0.starts_with(&query) || commit.message.to_lowercase().contains(&query) || commit.author.to_lowercase().contains(&query) {
                found.push(commit);
            }
            found.len() == count
        })?;
        Ok((enough, enough))
    })?;
    Ok(Part { commits: found, next: enough.then_some(gone) })
}

// ---------------------------------------------------------------- files

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum State {
    Added,
    Deleted,
    Modified,
    Renamed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    File,
    /// What it holds is where it leads.
    Link,
    /// A repository of its own: only that it is another commit now can be told.
    Submodule,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Entry {
    pub path: String,
    /// Its earlier path, when it was renamed.
    pub from: Option<String>,
    pub state: State,
    pub kind: Kind,
    /// What it held before and after. No `new` on a file that is on the disk only.
    pub old: Option<Id>,
    pub new: Option<Id>,
    /// Git only knows that it was written since; not whether it holds something else now.
    #[serde(skip)]
    touched: bool,
}

/// `:100644 100644 <id> <id> M`, with the paths that follow it.
fn entry(head: &str, mut path: impl FnMut() -> io::Result<Vec<u8>>) -> io::Result<Option<Entry>> {
    let fields: Vec<&str> = head.trim_start_matches(':').split(' ').collect();
    let [old_mode, new_mode, old, new, state] = fields[..] else { return Err(io::Error::new(io::ErrorKind::InvalidData, head.to_string())) };
    let first = lossy(&path()?);
    let (state, path, from) = match state.as_bytes()[0] {
        b'A' => (State::Added, first, None),
        b'D' => (State::Deleted, first, None),
        b'R' => (State::Renamed, lossy(&path()?), Some(first)),
        // A conflict is listed once more, as what it is on the disk.
        b'U' => return Ok(None),
        _ => (State::Modified, first, None),
    };
    let kind = match (old_mode, new_mode) {
        ("160000", _) | (_, "160000") => Kind::Submodule,
        (_, "120000") | ("120000", "000000") => Kind::Link,
        _ => Kind::File,
    };
    let (old, new) = (Id::read_some(old), Id::read_some(new));
    let touched = state == State::Modified && kind != Kind::Submodule && new.is_none() && old_mode == new_mode;
    Ok(Some(Entry { path, from, state, kind, old, new, touched }))
}

fn entries(git: &Running, command: &mut Command) -> AppResult<Vec<Entry>> {
    git.read(command, Vec::new(), |output| {
        let mut found = Vec::new();
        while let Some(head) = field(output)? {
            found.extend(entry(&lossy(&head), || field(output)?.ok_or_else(|| io::ErrorKind::UnexpectedEof.into()))?);
        }
        Ok((found, false))
    })
}

/// Against the first parent, or against nothing.
fn files_of(git: &Running, folder: &Path, id: &Id) -> AppResult<Vec<Entry>> {
    Ok(files_and_parents(git, folder, id)?.0)
}

fn files_and_parents(git: &Running, folder: &Path, id: &Id) -> AppResult<(Vec<Entry>, bool)> {
    let mut log = log(folder);
    log.args(["--no-walk", "--diff-merges=first-parent"]).args(RAW).arg(&id.0);
    git.read(&mut log, Vec::new(), |output| {
        let mut found = (Vec::new(), false);
        commits(output, |commit, files| {
            found = (files, !commit.parents.is_empty());
            true
        })?;
        Ok((found, false))
    })
}

#[derive(Debug, PartialEq, Serialize)]
pub struct Changed {
    pub files: Vec<Entry>,
    /// What came before is not in this repository, which has only a part of its history.
    pub cut: bool,
}

/// What a commit changed.
pub fn commit(turns: &Turns, turn: &Turn, folder: &Path, id: &Id) -> AppResult<Changed> {
    let git = turns.take(turn)?;
    let (files, has_parents) = files_and_parents(&git, folder, id)?;
    if !has_parents && is_cut(&git, folder, id)? {
        return Ok(Changed { files: Vec::new(), cut: true });
    }
    Ok(Changed { files, cut: false })
}

#[derive(Debug, PartialEq, Serialize)]
pub struct Compared {
    pub files: Vec<Entry>,
    /// What `from` was taken to be: where the two parted, when only what `to` did itself was asked for.
    pub base: Option<Id>,
    /// They have no common beginning, or this repository does not go back to it.
    pub apart: bool,
}

/// From one commit to another, or to the files as they are now. `own`: only what `to` did itself since the two parted.
pub fn compare(turns: &Turns, turn: &Turn, folder: &Path, from: &Id, to: Option<&Id>, own: bool) -> AppResult<Compared> {
    let git = turns.take(turn)?;
    let Some(to) = to else { return Ok(Compared { files: not_committed(&git, folder, from)?, base: Some(from.clone()), apart: false }) };
    let base = if own {
        let output = git.read(command(folder).args(["merge-base", &from.0, &to.0]), Vec::new(), |output| {
            let mut line = String::new();
            output.read_line(&mut line)?;
            // It answers nothing, and calls that a failure, when there is none.
            Ok((line, true))
        })?;
        match Id::read(output.trim()) {
            Some(base) => base,
            None => return Ok(Compared { files: Vec::new(), base: None, apart: true }),
        }
    } else {
        from.clone()
    };
    let files = entries(&git, command(folder).arg("diff-tree").args(RAW).args([&base.0, &to.0]))?;
    Ok(Compared { files, base: Some(base), apart: false })
}

/// The files on the disk against a commit, with those Git does not know yet.
fn not_committed(git: &Running, folder: &Path, from: &Id) -> AppResult<Vec<Entry>> {
    let set = match git.output(command(folder).args(["config", "-z", "--name-only", "--get-regexp", r"^filter\..*\.(clean|process|required)$"])) {
        Ok(set) => lossy(&set),
        // There are none.
        Err(err) if err.code == "git" => String::new(),
        Err(err) => return Err(err),
    };
    // Not `git diff`, which writes down what it found out about files that were touched.
    let (files, others) = std::thread::scope(|threads| {
        let others = threads.spawn(|| git.output(command(folder).args(["ls-files", "-z", "--others", "--exclude-standard"])));
        (entries(git, unfiltered(folder, &set).arg("diff-index").args(RAW).args([&from.0, "--"])), others.join().expect("a panic ends the program"))
    });
    let mut files = files?;
    let same = touched_only(git, folder, &set, &files)?;
    files.retain(|file| !same.contains(&file.path));
    let known: HashMap<String, usize> = files.iter().enumerate().map(|(at, file)| (file.path.clone(), at)).collect();
    for path in lossy(&others?).split_terminator('\0') {
        match known.get(path) {
            // Taken out of Git, and still there.
            Some(&at) => files[at].state = State::Modified,
            None => {
                let (path, kind) = path.strip_suffix('/').map_or((path, Kind::File), |path| (path, Kind::Submodule));
                files.push(Entry { path: path.into(), from: None, state: State::Added, kind, old: None, new: None, touched: false });
            }
        }
    }
    files.sort_by(|a, b| a.path.cmp(&b.path));
    Ok(files)
}

/// Programs that are `set` to translate files on their way into Git are not started; what they made counts as a change.
fn unfiltered(folder: &Path, set: &str) -> Command {
    let mut command = command(folder);
    for (at, name) in set.split_terminator('\0').enumerate() {
        command.env(format!("GIT_CONFIG_KEY_{at}"), name).env(format!("GIT_CONFIG_VALUE_{at}"), if name.ends_with(".required") { "false" } else { "" });
        command.env("GIT_CONFIG_COUNT", (at + 1).to_string());
    }
    command
}

/// Which of the files that were written since hold the same as before: by the id Git would give them.
fn touched_only(git: &Running, folder: &Path, set: &str, files: &[Entry]) -> AppResult<HashSet<String>> {
    let mut same = HashSet::new();
    let (links, files): (Vec<&Entry>, Vec<&Entry>) = files.iter().filter(|file| file.touched).partition(|file| file.kind == Kind::Link);
    for link in links {
        let old = contents(git, folder, &[link.old.as_ref().expect("it was there before")], TEXT_LIMIT)?;
        if old.is_some_and(|old| fs::read_link(folder.join(&link.path)).is_ok_and(|to| to.to_string_lossy().as_bytes() == old[0])) {
            same.insert(link.path.clone());
        }
    }
    if files.is_empty() {
        return Ok(same);
    }
    // On its input a name is a line, and one in quotes is spelled out.
    let (odd, plain): (Vec<&Entry>, Vec<&Entry>) = files.into_iter().partition(|file| file.path.contains('\n') || file.path.starts_with('"'));
    for some in [plain].into_iter().chain(odd.into_iter().map(|file| vec![file])).filter(|some| !some.is_empty()) {
        let mut command = unfiltered(folder, set);
        command.arg("hash-object");
        let mut input = String::new();
        if let [file] = some[..] {
            command.args(["--", &file.path]);
        } else {
            command.arg("--stdin-paths");
            input = some.iter().map(|file| format!("{}\n", file.path)).collect();
        }
        let ids = git.read(&mut command, input.into_bytes(), |output| {
            let mut ids = String::new();
            output.read_to_string(&mut ids)?;
            Ok((ids, false))
        })?;
        same.extend(some.iter().zip(ids.lines()).filter(|(file, id)| file.old.as_ref().is_some_and(|old| old.0 == *id)).map(|(file, _)| file.path.clone()));
    }
    Ok(same)
}

/// Why the two texts are not shown.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Why {
    /// Not text.
    Binary,
    Large,
}

/// Two versions of a file. A side without a file has an empty text.
#[derive(Debug, Default, PartialEq, Serialize)]
pub struct Versions {
    pub why: Option<Why>,
    pub old: String,
    pub new: String,
    pub changes: Vec<Change>,
    pub rewritten: bool,
}

/// What contents have in them, as long as none is larger than `limit`: then nothing.
fn contents(git: &Running, folder: &Path, ids: &[&Id], limit: u64) -> AppResult<Option<Vec<Vec<u8>>>> {
    if ids.is_empty() {
        return Ok(Some(Vec::new()));
    }
    let asked: String = ids.iter().map(|id| format!("{}\n", id.0)).collect();
    git.read(command(folder).args(["cat-file", "--batch"]), asked.into_bytes(), |output| {
        let mut found = Vec::new();
        for _ in ids {
            // `<id> blob <size>`, then the bytes and a line end; or `<id> missing`.
            let mut head = String::new();
            output.read_line(&mut head)?;
            let size = head.trim_end().rsplit_once(' ').and_then(|(_, size)| size.parse::<u64>().ok()).ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, head.trim().to_string()))?;
            if size > limit {
                return Ok((None, true));
            }
            let mut bytes = vec![0; size as usize + 1];
            output.read_exact(&mut bytes)?;
            bytes.pop();
            found.push(bytes);
        }
        Ok((Some(found), false))
    })
}

/// What a file on the disk holds; a link, where it leads.
fn on_disk(path: &Path, limit: u64) -> io::Result<Option<Vec<u8>>> {
    if fs::symlink_metadata(path)?.is_symlink() {
        return Ok(Some(fs::read_link(path)?.to_string_lossy().into_owned().into_bytes()));
    }
    let mut bytes = Vec::new();
    File::open(path)?.take(limit + 1).read_to_end(&mut bytes)?;
    Ok((bytes.len() as u64 <= limit).then_some(bytes))
}

/// Two versions of the file `path`: `old` and `new`, or with `disk` the file as it is now.
pub fn file(turns: &Turns, turn: &Turn, folder: &Path, path: &str, old: Option<&Id>, new: Option<&Id>, disk: bool) -> AppResult<Versions> {
    let git = turns.take(turn)?;
    let ids: Vec<&Id> = old.into_iter().chain(new.filter(|_| !disk)).collect();
    let too_large = || Ok(Versions { why: Some(Why::Large), ..Versions::default() });
    let Some(found) = contents(&git, folder, &ids, TEXT_LIMIT)? else { return too_large() };
    let mut found = found.into_iter();
    let before = old.and_then(|_| found.next()).unwrap_or_default();
    let after = if disk {
        let path = pathkey::normalize(&folder.join(path).to_string_lossy())?;
        match on_disk(&path, TEXT_LIMIT).map_err(|e| AppError::io_at(e, path.display()))? {
            Some(bytes) => bytes,
            None => return too_large(),
        }
    } else {
        found.next().unwrap_or_default()
    };
    let read = |bytes: &[u8]| encoding::decode(bytes).map(|(text, _)| text.strip_prefix('\u{feff}').unwrap_or(&text).replace("\r\n", "\n"));
    let (Some(old), Some(new)) = (read(&before), read(&after)) else { return Ok(Versions { why: Some(Why::Binary), ..Versions::default() }) };
    let found = compare::compare(&old, &new);
    Ok(Versions { why: None, old, new, changes: found.changes, rewritten: found.rewritten })
}

/// What a picture or a PDF held, up to 50 MB.
pub fn bytes(turns: &Turns, turn: &Turn, folder: &Path, id: &Id) -> AppResult<Vec<u8>> {
    let git = turns.take(turn)?;
    let found = contents(&git, folder, &[id], BYTES_LIMIT)?.ok_or_else(|| AppError::new("too-large", "more than 50 MB"))?;
    Ok(found.into_iter().next().expect("one was asked for"))
}

/// Writes a version of a file, as Git has it, to `to`. Whether something there may be replaced was asked before.
pub fn save(folder: &Path, id: &Id, to: &Path) -> AppResult<()> {
    let git = Running { children: Mutex::new(Some(Vec::new())) };
    let bytes = contents(&git, folder, &[id], u64::MAX - 1)?.expect("no limit");
    disk::atomic_replace(to, &bytes[0][..], || Ok(())).map_err(|e| AppError::io_at(e, to.display()))
}

#[cfg(test)]
#[path = "git_log_tests.rs"]
mod tests;

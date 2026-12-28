//! With real repositories, made anew in temporary folders and without the user's settings.

use super::*;
use crate::encoding::Encoding;
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

struct Repo {
    dir: tempfile::TempDir,
    turns: Turns,
    no: AtomicU64,
}

fn git_with(folder: &Path, args: &[&str], input: &[u8]) -> Vec<u8> {
    let mut child = Command::new("git")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .arg("-C")
        .arg(folder)
        .args(["-c", "user.name=作者", "-c", "user.email=t@t", "-c", "init.defaultBranch=main", "-c", "protocol.file.allow=always"])
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(input).unwrap();
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success(), "{args:?}: {}", lossy(&output.stderr));
    output.stdout
}

fn git(folder: &Path, args: &[&str]) -> String {
    lossy(&git_with(folder, args, b"")).trim().to_string()
}

impl Repo {
    fn new() -> Repo {
        let dir = tempfile::tempdir().unwrap();
        git(dir.path(), &["init", "-q"]);
        git(dir.path(), &["config", "core.autocrlf", "false"]);
        Repo { dir, turns: Turns::default(), no: AtomicU64::new(0) }
    }

    fn path(&self) -> &Path {
        self.dir.path()
    }

    fn turn(&self) -> Turn {
        Turn { of: "tab:x".into(), no: self.no.fetch_add(1, Ordering::Relaxed) }
    }

    fn git(&self, args: &[&str]) -> String {
        git(self.path(), args)
    }

    fn write(&self, name: &str, bytes: impl AsRef<[u8]>) {
        let path = self.path().join(name);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, bytes).unwrap();
    }

    fn commit(&self, message: &str) -> Id {
        self.git(&["add", "-A"]);
        self.git(&["commit", "-q", "--allow-empty", "-m", message]);
        self.id("HEAD")
    }

    fn change(&self, name: &str, text: &str) -> Id {
        self.write(name, text);
        self.commit(&format!("{name}: {text}"))
    }

    fn id(&self, name: &str) -> Id {
        Id::read(&self.git(&["rev-parse", name])).unwrap()
    }

    fn line_in(&self, folder: &str, from: Option<&Id>, path: Option<&str>, count: usize) -> Line {
        line(&self.turns, &self.turn(), &self.path().join(folder), from, path, count).unwrap()
    }

    fn files(&self, id: &Id) -> Vec<(String, State)> {
        commit(&self.turns, &self.turn(), self.path(), Some(id), false, None).unwrap().files.into_iter().map(|file| (file.path, file.state)).collect()
    }

    fn files_with_ids(&self, id: &Id) -> Vec<Entry> {
        commit(&self.turns, &self.turn(), self.path(), Some(id), false, None).unwrap().files
    }

    fn work(&self, from: &Id) -> Vec<(String, State)> {
        compare(&self.turns, &self.turn(), self.path(), from, None, false).unwrap().files.into_iter().map(|file| (file.path, file.state)).collect()
    }

    fn versions(&self, path: &str, old: Option<&Id>, new: Option<&Id>, disk: bool) -> Versions {
        file(&self.turns, &self.turn(), self.path(), path, old, new, disk).unwrap()
    }
}

fn subjects(commits: &[Commit]) -> Vec<&str> {
    commits.iter().map(|commit| commit.subject.as_str()).collect()
}

fn listed(files: &[(&str, State)]) -> Vec<(String, State)> {
    files.iter().map(|(path, state)| (path.to_string(), *state)).collect()
}

#[test]
fn the_line_goes_by_first_parents_in_stretches_and_a_merge_tells_what_it_brought() {
    let repo = Repo::new();
    repo.change("a", "1");
    repo.git(&["checkout", "-qb", "one"]);
    repo.change("b", "1");
    repo.change("b", "2");
    repo.git(&["checkout", "-qb", "two", "main"]);
    repo.change("c", "1");
    repo.git(&["checkout", "-qb", "three", "main"]);
    repo.change("d", "1");
    repo.git(&["checkout", "-q", "main"]);
    repo.change("a", "2");
    // One with four parents.
    repo.git(&["merge", "-q", "-m", "all", "one", "two", "three"]);
    let all = repo.id("HEAD");
    repo.git(&["tag", "v1"]);
    repo.git(&["tag", "-a", "v1, really", "-m", "x"].map(|word| if word == "v1, really" { "发布/1.0" } else { word }));
    repo.change("a", "3");

    let first = repo.line_in("", None, None, 2);
    assert_eq!(subjects(&first.commits), ["a: 3", "all"]);
    assert_eq!((first.commits[1].parents.len(), first.commits[1].author.as_str(), first.cut), (4, "作者", false));
    assert_eq!(first.commits[1].tags.iter().map(String::as_str).collect::<HashSet<_>>(), HashSet::from(["v1", "发布/1.0"]));
    let next = first.next.unwrap();
    let rest = repo.line_in("", Some(&next.from), None, 2);
    assert_eq!((subjects(&rest.commits), rest.next, rest.cut), (vec!["a: 2", "a: 1"], None, false));

    let counts = merges(&repo.turns, &repo.turn(), repo.path(), &repo.id("HEAD"), Some(&next.from)).unwrap();
    assert_eq!(counts, HashMap::from([(all.clone(), 4)]));
    assert_eq!(merges(&repo.turns, &repo.turn(), repo.path(), &repo.id("HEAD"), None).unwrap(), counts);
    let part = |skip, count| merged(&repo.turns, &repo.turn(), repo.path(), &all, skip, count).unwrap();
    assert_eq!(subjects(&part(0, 9).commits).into_iter().collect::<HashSet<_>>(), HashSet::from(["b: 1", "b: 2", "c: 1", "d: 1"]));
    assert_eq!((part(0, 3).next, part(3, 3).next, part(3, 3).commits.len()), (Some(3), None, 1));
    // Against its first parent.
    assert_eq!(repo.files(&all), listed(&[("b", State::Added), ("c", State::Added), ("d", State::Added)]));
    // The first commit, against nothing.
    assert_eq!(repo.files(&rest.commits[1].id), listed(&[("a", State::Added)]));
}

/// Merges of merges, merges back and forth, several beginnings: what is counted is what is listed.
#[test]
fn as_many_are_counted_as_are_listed() {
    let repo = Repo::new();
    let mut seed = 11u32;
    let mut next = |n: usize| {
        seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (seed >> 16) as usize % n
    };
    let mut stream = String::new();
    for i in 1..=160usize {
        let parents: Vec<usize> = if i < 3 { Vec::new() } else { (0..1 + next(3)).map(|_| i - 1 - next((i - 1).min(9))).collect::<std::collections::BTreeSet<_>>().into_iter().rev().collect() };
        stream += &format!("commit refs/heads/c{i}\nmark :{i}\ncommitter t <t@t> {} +0000\ndata 1\nx", 1_700_000_000 + i * 10 - next(30));
        for (at, parent) in parents.iter().enumerate() {
            stream += &format!("\n{} :{parent}", if at == 0 { "from" } else { "merge" });
        }
        stream += &format!("\nM 644 inline {}\ndata 3\n{i:03}\n", if next(3) == 0 { "docs/a" } else { "other" });
    }
    git_with(repo.path(), &["fast-import", "--quiet"], stream.as_bytes());
    let mut seen = 0;
    for folder in ["", "docs"] {
        let at = repo.path().join(folder);
        fs::create_dir_all(&at).unwrap();
        let all = repo.line_in(folder, Some(&repo.id("c160")), None, 1000).commits;
        for until in [None, Some(&all[all.len() / 2])] {
            let counts = merges(&repo.turns, &repo.turn(), &at, &all[0].id, until.map(|commit| &commit.id)).unwrap();
            for commit in all.iter().take_while(|commit| Some(*commit) != until).filter(|commit| commit.parents.len() > 1) {
                let listed = merged(&repo.turns, &repo.turn(), &at, &commit.id, 0, 1000).unwrap().commits.len();
                assert_eq!(counts[&commit.id], listed, "{folder} {}", commit.id);
                seen += 1;
            }
        }
    }
    assert!(seen > 30, "{seen}");
}

#[test]
fn names_of_every_kind_and_files_that_moved() {
    let repo = Repo::new();
    let mut names = vec!["with space.md", "计划 第四季度.md", "a/b/c.md", "-n", "~HEAD"];
    // Windows has none of these.
    #[cfg(unix)]
    names.extend([":(top)x.md", "quo\"te'.md", "\"all\"", "two\nlines.md", "back\\slash.md", "tab\t.md", "\u{1}x"]);
    names.sort();
    for name in &names {
        repo.write(name, format!("{name}\nsome text that is long enough to be known again\n"));
    }
    let first = repo.commit("all");
    assert_eq!(repo.files(&first), names.iter().map(|name| (name.to_string(), State::Added)).collect::<Vec<_>>());
    for name in &names {
        repo.write(name, "other\n");
    }
    // As they are on the disk now.
    assert_eq!(repo.work(&first), names.iter().map(|name| (name.to_string(), State::Modified)).collect::<Vec<_>>());
    let second = repo.commit("changed");
    for name in &names {
        let line = repo.line_in("", None, Some(name), 10);
        assert_eq!(line.commits.iter().map(|commit| commit.id.clone()).collect::<Vec<_>>(), [second.clone(), first.clone()], "{name}");
    }
}

#[test]
fn the_history_of_a_file_follows_its_names() {
    let repo = Repo::new();
    let text = "one\ntwo\nthree\nfour\nfive\nsix\n";
    repo.change("old.md", text);
    repo.change("other.md", "x");
    repo.change("old.md", &format!("{text}seven\n"));
    repo.git(&["mv", "old.md", "旧 的.md"]);
    let moved = repo.commit("moved");
    repo.change("旧 的.md", &format!("{text}seven\neight\n"));
    // Moved on a branch, together with a change.
    repo.git(&["checkout", "-qb", "side"]);
    fs::create_dir(repo.path().join("docs")).unwrap();
    repo.git(&["mv", "旧 的.md", "docs/new.md"]);
    repo.change("docs/new.md", &format!("{text}seven\neight\nnine\n"));
    repo.git(&["checkout", "-q", "main"]);
    repo.change("other.md", "y");
    repo.git(&["merge", "-q", "-m", "merged", "side"]);

    let line = repo.line_in("", None, Some("docs/new.md"), 10);
    let names: Vec<_> = line.commits.iter().map(|commit| commit.path.clone().unwrap()).collect();
    assert_eq!(names, ["docs/new.md", "旧 的.md", "旧 的.md", "old.md", "old.md"]);
    assert_eq!((line.commits[0].subject.as_str(), &line.commits[2].id, &line.next), ("merged", &moved, &None));
    // The same in stretches of every length.
    for count in 1..5 {
        let mut found = Vec::new();
        let mut next = Some(Next { from: repo.id("HEAD"), path: Some("docs/new.md".into()) });
        while let Some(Next { from, path }) = next {
            let part = repo.line_in("", Some(&from), path.as_deref(), count);
            assert!(part.commits.len() <= count);
            found.extend(part.commits);
            next = part.next;
        }
        assert_eq!(found, line.commits, "{count}");
    }
    let file = commit(&repo.turns, &repo.turn(), repo.path(), Some(&moved), false, None).unwrap().files.remove(0);
    assert_eq!((file.path.as_str(), file.from.as_deref(), file.state), ("旧 的.md", Some("old.md"), State::Renamed));
    assert_eq!(file.old, file.new);

    // Deleted, and there again.
    fs::remove_file(repo.path().join("other.md")).unwrap();
    let gone = repo.commit("gone");
    assert_eq!(repo.files(&gone), listed(&[("other.md", State::Deleted)]));
    repo.change("other.md", "again");
    assert_eq!(subjects(&repo.line_in("", None, Some("other.md"), 10).commits), ["other.md: again", "gone", "other.md: y", "other.md: x"]);
}

/// How many programs the latest request started.
fn starts(repo: &Repo) -> usize {
    let turns = repo.turns.0.lock().unwrap();
    let children = turns["tab:x"].1.children.lock().unwrap();
    children.as_ref().unwrap().len()
}

#[test]
fn what_a_commit_changed_is_told_by_one_program_as_git_log_lists_it() {
    let repo = Repo::new();
    let mut commits = vec![repo.change("a.md", "one\n")];
    repo.write("docs/deep/er/b.md", "b\n");
    repo.write("docs-x.md", "x\n");
    repo.write("docs.md", "x\n");
    commits.push(repo.commit("folders"));
    repo.write("docs/deep/er/b.md", "b2\n");
    repo.write("docs/c.md", "");
    repo.write("计划 四.md", "x\n");
    commits.push(repo.commit("in several"));
    repo.git(&["update-index", "--chmod=+x", "a.md"]);
    repo.git(&["commit", "-qm", "may run"]);
    commits.push(repo.id("HEAD"));
    // A link and a repository, put in without the disk.
    let blob = lossy(&git_with(repo.path(), &["hash-object", "-w", "--stdin"], b"docs.md")).trim().to_string();
    for mode in [format!("120000,{blob},docs-x.md"), format!("160000,{},vendor", commits[0])] {
        repo.git(&["update-index", "--add", "--cacheinfo", &mode]);
        repo.git(&["commit", "-qm", "of another kind"]);
        commits.push(repo.id("HEAD"));
    }
    repo.git(&["reset", "-q", "--hard"]);
    repo.git(&["rm", "-rq", "--cached", "docs/deep"]);
    repo.git(&["commit", "-qm", "gone"]);
    commits.push(repo.id("HEAD"));
    repo.git(&["reset", "-q", "--hard"]);
    repo.git(&["checkout", "-qb", "side"]);
    repo.change("side/s.md", "s\n");
    repo.git(&["checkout", "-q", "main"]);
    repo.change("a.md", "two\n");
    repo.git(&["merge", "-qm", "merged", "side"]);
    commits.push(repo.id("HEAD"));
    commits.push(repo.commit("nothing"));
    let git = Running { children: Mutex::new(Some(Vec::new())) };
    for id in &commits {
        let found = commit(&repo.turns, &repo.turn(), repo.path(), Some(id), true, None).unwrap();
        assert_eq!(starts(&repo), 1, "{found:?}");
        assert_eq!(found.files, files_of(&git, repo.path(), id).unwrap());
        // A folder: also in commits that do not have it yet, and where it is not touched.
        let folder = repo.path().join("docs");
        fs::create_dir_all(&folder).unwrap();
        assert_eq!(commit(&repo.turns, &repo.turn(), &folder, Some(id), false, None).unwrap().files, files_of(&git, &folder, id).unwrap());
    }
    // What went and what came may be the same file: Git is asked, beside the program that reads the texts.
    repo.git(&["mv", "docs.md", "moved.md"]);
    let moved = repo.commit("moved");
    let found = commit(&repo.turns, &repo.turn(), repo.path(), Some(&moved), true, None).unwrap();
    assert_eq!((found.files[0].state, starts(&repo)), (State::Renamed, 2));
    assert_eq!(found.shown.unwrap().versions.unwrap().new, "x\n");
}

#[test]
fn a_commit_comes_with_the_file_that_is_shown_next() {
    let repo = Repo::new();
    repo.write("a.md", "one\n");
    repo.write("b.md", "b\n");
    repo.commit("first");
    repo.write("a.md", "two\n");
    repo.write("b.md", vec![b'x'; TEXT_LIMIT as usize + 1]);
    let head = repo.commit("both");
    let show = |id: Option<&Id>, path: Option<&str>| commit(&repo.turns, &repo.turn(), repo.path(), id, true, path).unwrap().shown.unwrap();
    // Without an id: what is checked out.
    let first = show(None, None);
    assert_eq!((&first.commit, first.path.as_deref()), (&head, Some("a.md")));
    let file = &repo.files_with_ids(&head)[0];
    assert_eq!(first.versions, Some(repo.versions("a.md", file.old.as_ref(), file.new.as_ref(), false)));
    assert_eq!(show(Some(&head), Some("b.md")).versions.unwrap().why, Some(Why::Large));
    assert_eq!(show(Some(&head), Some("not in it")).path.as_deref(), Some("a.md"));
    assert_eq!(commit(&repo.turns, &repo.turn(), repo.path(), None, false, None).unwrap().shown, None);
    // Without a commit there is none to tell about.
    let empty = Repo::new();
    assert_eq!(commit(&empty.turns, &empty.turn(), empty.path(), None, true, None).unwrap_err().code, "git");
}

#[test]
fn a_repository_that_is_here_is_told_by_one_program() {
    let repo = Repo::new();
    repo.change("a.md", "1");
    repo.change("docs/b.md", "1");
    assert!(repository(&repo.turns, &repo.turn(), repo.path()).unwrap().unwrap().whole);
    assert_eq!(starts(&repo), 1);
    // Also the end of the line, which is the beginning of the project.
    assert!(!repo.line_in("", None, None, 9).cut);
    assert_eq!(starts(&repo), 1);
    assert!(!repository(&repo.turns, &repo.turn(), &repo.path().join("docs")).unwrap().unwrap().whole);
}

#[test]
fn messages_and_files_in_other_encodings() {
    let repo = Repo::new();
    let gbk = |text: &str| Encoding::Gbk.encode(text).unwrap();
    repo.write("表.csv", gbk("地区,十月\r\n华东,331\r\n华南,287\r\n"));
    repo.git(&["add", "."]);
    // It says what it is in; one that does not; and one that is in nothing.
    git_with(repo.path(), &["-c", "i18n.commitEncoding=GBK", "commit", "-qF", "-"], &gbk("更正华南的数字\n\n说明"));
    let first = repo.id("HEAD");
    let tree = repo.git(&["rev-parse", "HEAD^{tree}"]);
    let raw = |message: &[u8]| {
        let mut bytes = format!("tree {tree}\nparent {}\nauthor ", repo.id("HEAD")).into_bytes();
        bytes.extend(gbk("林小满"));
        bytes.extend(b" <t@t> 1700000000 +0800\ncommitter t <t@t> 1700000000 +0800\n\n");
        bytes.extend(message);
        let id = lossy(&git_with(repo.path(), &["hash-object", "-t", "commit", "-w", "--stdin"], &bytes));
        repo.git(&["reset", "-q", "--soft", id.trim()]);
    };
    raw(&gbk("没有说明编码的提交说明\n"));
    raw(b"\xff\x01\x80 bytes\n");
    raw(b"");
    let commits = repo.line_in("", None, None, 9).commits;
    assert_eq!(commits.len(), 4);
    assert_eq!((commits[0].subject.as_str(), commits[0].author.as_str()), ("", "林小满"));
    assert!(commits[1].subject.ends_with("bytes"));
    assert_eq!(commits[2].subject, "没有说明编码的提交说明");
    assert_eq!((commits[3].subject.as_str(), commits[3].message.as_str()), ("更正华南的数字", "更正华南的数字\n\n说明"));

    let before = commit(&repo.turns, &repo.turn(), repo.path(), Some(&first), false, None).unwrap().files.remove(0).new;
    // Only the line endings and the encoding are others: nothing to see. And then a word.
    repo.write("表.csv", "地区,十月\n华东,331\n华南,287\n");
    let same = repo.versions("表.csv", before.as_ref(), None, true);
    assert_eq!((same.why, &same.changes, same.old == same.new), (None, &Vec::new(), true));
    repo.write("表.csv", gbk("地区,十月\r\n华东,331\r\n华南,278\r\n"));
    let found = repo.versions("表.csv", before.as_ref(), None, true);
    assert_eq!((found.changes, found.new.as_str()), (vec![Change { start: 2, end: 3, old_start: 2, old_end: 3 }], "地区,十月\n华东,331\n华南,278\n"));
}

#[test]
fn what_is_not_text_or_too_large_is_only_said() {
    let repo = Repo::new();
    repo.write("a.bin", b"\0\x01\x02");
    repo.write("p.png", b"\x89PNG\0one");
    repo.write("big.md", vec![b'x'; TEXT_LIMIT as usize + 1]);
    repo.write("edge.md", vec![b'x'; TEXT_LIMIT as usize]);
    let id = repo.commit("all");
    let files: BTreeMap<_, _> = commit(&repo.turns, &repo.turn(), repo.path(), Some(&id), false, None).unwrap().files.into_iter().map(|file| (file.path, file.new.unwrap())).collect();
    let why = |name: &str| repo.versions(name, None, Some(&files[name]), false).why;
    assert_eq!((why("a.bin"), why("big.md"), why("edge.md")), (Some(Why::Binary), Some(Why::Large), None));
    assert_eq!(repo.versions("big.md", None, None, true).why, Some(Why::Large));
    assert_eq!(bytes(&repo.turns, &repo.turn(), repo.path(), &files["p.png"]).unwrap(), b"\x89PNG\0one");
    let to = repo.path().join("saved 1.png");
    save(repo.path(), &files["p.png"], &to).unwrap();
    assert_eq!(fs::read(to).unwrap(), b"\x89PNG\0one");
    // One Git does not have.
    let none = Id("1".repeat(40));
    assert_eq!(bytes(&repo.turns, &repo.turn(), repo.path(), &none).unwrap_err().code, "not-found");
}

#[test]
fn what_was_not_committed() {
    let repo = Repo::new();
    for name in ["same.md", "touched.md", "changed.md", "gone.md", "let go.md", "staged.md", "back.md"] {
        repo.write(name, format!("{name}\r\n"));
    }
    repo.write(".gitignore", "*.log\n");
    let first = repo.commit("all");
    repo.change("back.md", "other");
    let head = repo.id("HEAD");
    assert_eq!(repo.work(&head), []);
    std::thread::sleep(Duration::from_millis(20));
    repo.write("touched.md", "touched.md\r\n");
    repo.write("changed.md", "new\n");
    fs::remove_file(repo.path().join("gone.md")).unwrap();
    repo.git(&["rm", "-q", "--cached", "let go.md"]);
    repo.write("staged.md", "x\n");
    repo.write("staged new.md", "x\n");
    repo.git(&["add", "staged.md", "staged new.md"]);
    repo.write("not known/新.md", "x\n");
    repo.write("a.log", "x\n");
    // As it was in the first commit.
    repo.write("back.md", "back.md\r\n");
    let all = [("changed.md", State::Modified), ("gone.md", State::Deleted), ("let go.md", State::Modified), ("not known/新.md", State::Added), ("staged new.md", State::Added), ("staged.md", State::Modified)];
    let mut with_back = listed(&all);
    with_back.insert(0, ("back.md".into(), State::Modified));
    assert_eq!(repo.work(&head), with_back);
    assert_eq!(repo.work(&first), listed(&all));
    // Line endings that Git translates are no change.
    repo.git(&["reset", "-q", "--hard"]);
    repo.git(&["config", "core.autocrlf", "true"]);
    repo.write("lf.md", "one\ntwo\n");
    repo.commit("lf");
    repo.write("lf.md", "one\r\ntwo\r\n");
    assert_eq!(repo.work(&repo.id("HEAD")).iter().filter(|(path, _)| path == "lf.md").count(), 0);
}

#[test]
fn a_conflict_is_one_changed_file() {
    let repo = Repo::new();
    repo.change("a.md", "one\n");
    repo.git(&["checkout", "-qb", "side"]);
    repo.change("a.md", "two\n");
    repo.git(&["checkout", "-q", "main"]);
    let head = repo.change("a.md", "three\n");
    let _ = Command::new("git").env("GIT_CONFIG_GLOBAL", "/dev/null").arg("-C").arg(repo.path()).args(["-c", "user.name=t", "-c", "user.email=t@t", "merge", "-q", "side"]).output().unwrap();
    assert!(fs::read_to_string(repo.path().join("a.md")).unwrap().contains("<<<<"));
    assert_eq!(repo.work(&head), listed(&[("a.md", State::Modified)]));
}

#[test]
fn a_comparison_of_two_branches_can_count_only_what_the_second_did() {
    let repo = Repo::new();
    let start = repo.change("a.md", "1");
    repo.git(&["checkout", "-qb", "side"]);
    let side = repo.change("b.md", "1");
    repo.git(&["checkout", "-q", "main"]);
    let main = repo.change("a.md", "2");
    let compare = |from: &Id, to: &Id, own| {
        let found = compare(&repo.turns, &repo.turn(), repo.path(), from, Some(to), own).unwrap();
        (found.files.into_iter().map(|file| (file.path, file.state)).collect::<Vec<_>>(), found.base, found.apart)
    };
    assert_eq!(compare(&main, &side, true), (listed(&[("b.md", State::Added)]), Some(start), false));
    assert_eq!(compare(&main, &side, false), (listed(&[("a.md", State::Modified), ("b.md", State::Added)]), Some(main.clone()), false));
    repo.git(&["checkout", "-q", "--orphan", "other"]);
    let other = repo.change("c.md", "1");
    assert_eq!(compare(&main, &other, true), (Vec::new(), None, true));
    assert_eq!(compare(&main, &other, false).0, listed(&[("c.md", State::Added)]));
}

#[test]
fn a_search_looks_into_messages_authors_ids_and_merges() {
    let repo = Repo::new();
    repo.change("a", "Erste ÄNDERUNG");
    repo.git(&["checkout", "-qb", "side"]);
    repo.commit("subject\n\nThe body says 合并单元格");
    repo.git(&["checkout", "-q", "main"]);
    repo.git(&["commit", "-q", "--allow-empty", "--author=Lin Xiaoman <l@l>", "-m", "x"]);
    repo.git(&["merge", "-q", "--no-ff", "-m", "merged", "side"]);
    let head = repo.id("HEAD");
    let find = |query: &str| {
        let found = search(&repo.turns, &repo.turn(), repo.path(), &head, query, 0, 10).unwrap();
        assert_eq!(found.next, None);
        found.commits.into_iter().map(|commit| commit.subject).collect::<Vec<_>>()
    };
    assert_eq!(find("änderung"), ["a: Erste ÄNDERUNG"]);
    assert_eq!(find("合并单元格"), ["subject"]);
    assert_eq!(find(" xiaoman "), ["x"]);
    assert_eq!(find(&head.0[..7].to_uppercase()), ["merged"]);
    // Nothing of it is an option or an expression.
    assert_eq!((find("--all").len(), find(".*").len()), (0, 0));
    let first = search(&repo.turns, &repo.turn(), repo.path(), &head, "作者", 0, 1).unwrap();
    let second = search(&repo.turns, &repo.turn(), repo.path(), &head, "作者", first.next.unwrap(), 9).unwrap();
    assert_eq!((first.commits.len() + second.commits.len(), second.next), (3, None));
}

#[test]
fn in_a_folder_of_a_larger_repository_only_that_counts() {
    let repo = Repo::new();
    repo.change("top.md", "1");
    repo.change("文档/a.md", "1");
    repo.change("top.md", "2");
    repo.write("top.md", "3");
    let both = repo.change("文档/a.md", "2");
    repo.git(&["checkout", "-qb", "side"]);
    repo.change("top.md", "4");
    repo.change("文档/b.md", "1");
    repo.git(&["checkout", "-q", "main"]);
    repo.change("top2.md", "1");
    repo.git(&["merge", "-q", "-m", "merged", "side"]);
    let merge = repo.id("HEAD");
    repo.change("文档x.md", "1");
    let folder = repo.path().join("文档");
    let line = repo.line_in("文档", None, None, 9);
    assert_eq!(subjects(&line.commits), ["merged", "文档/a.md: 2", "文档/a.md: 1"]);
    assert_eq!(merges(&repo.turns, &repo.turn(), &folder, &merge, None).unwrap()[&merge], 1);
    assert_eq!(subjects(&merged(&repo.turns, &repo.turn(), &folder, &merge, 0, 9).unwrap().commits), ["文档/b.md: 1"]);
    assert_eq!(subjects(&search(&repo.turns, &repo.turn(), &folder, &merge, "md", 0, 9).unwrap().commits), ["文档/b.md: 1", "文档/a.md: 2", "文档/a.md: 1"]);
    let names = |files: Vec<Entry>| files.into_iter().map(|file| file.path).collect::<Vec<_>>();
    assert_eq!(names(commit(&repo.turns, &repo.turn(), &folder, Some(&both), false, None).unwrap().files), ["a.md"]);
    assert_eq!(subjects(&repo.line_in("文档", None, Some("a.md"), 9).commits), ["文档/a.md: 2", "文档/a.md: 1"]);
    repo.write("top.md", "5");
    repo.write("文档/a.md", "5");
    repo.write("文档/new.md", "5");
    assert_eq!(names(compare(&repo.turns, &repo.turn(), &folder, &merge, None, false).unwrap().files), ["a.md", "new.md"]);
    assert!(!repository(&repo.turns, &repo.turn(), &folder).unwrap().unwrap().whole);
}

#[test]
fn how_a_repository_is() {
    let turns = Turns::default();
    let turn = Turn { of: "t".into(), no: 1 };
    let plain = tempfile::tempdir().unwrap();
    assert_eq!(repository(&turns, &turn, plain.path()).unwrap(), None);
    assert_eq!(repository(&turns, &turn, &plain.path().join("not there")).unwrap_err().code, "git");

    let repo = Repo::new();
    let now = || repository(&repo.turns, &repo.turn(), repo.path()).unwrap().unwrap();
    // No commit yet.
    assert_eq!(now(), Repository { branch: Some("main".into()), head: None, branches: Vec::new(), whole: true });
    let first = repo.change("a", "1");
    repo.git(&["branch", "功能/x"]);
    repo.git(&["update-ref", "refs/remotes/origin/main", &first.0]);
    repo.git(&["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"]);
    let branch = |name: &str, remote| Branch { name: name.into(), remote, id: first.clone(), time: repo.git(&["log", "-1", "--format=%ct"]).parse().unwrap() };
    assert_eq!(now(), Repository { branch: Some("main".into()), head: Some(first.clone()), branches: vec![branch("main", false), branch("功能/x", false), branch("origin/main", true)], whole: true });
    repo.git(&["checkout", "-q", "--detach"]);
    assert_eq!((now().branch, now().head), (None, Some(first.clone())));

    // Only a part of the history is there.
    repo.change("a", "2");
    let last = repo.change("a", "3");
    let clone = Repo::new();
    clone.git(&["fetch", "-q", "--depth=2", &format!("file://{}", repo.path().display()), &format!("{last}:refs/heads/copy")]);
    clone.git(&["checkout", "-q", "copy"]);
    let line = clone.line_in("", None, None, 9);
    assert_eq!((line.commits.len(), line.cut), (2, true));
    assert!(!clone.line_in("", None, None, 1).cut);
    let oldest = commit(&clone.turns, &clone.turn(), clone.path(), Some(&line.commits[1].id), false, None).unwrap();
    assert_eq!(oldest, Changed { files: Vec::new(), cut: true, shown: None });
    assert!(!commit(&clone.turns, &clone.turn(), clone.path(), Some(&last), false, None).unwrap().cut);
}

#[test]
fn thousands_of_branches() {
    let repo = Repo::new();
    let id = repo.change("a", "1");
    let refs: String = (0..5000).map(|i| format!("create refs/heads/topic/{i:04} {id}\n")).collect();
    git_with(repo.path(), &["update-ref", "--stdin"], refs.as_bytes());
    repo.git(&["pack-refs", "--all"]);
    let start = Instant::now();
    assert_eq!(repository(&repo.turns, &repo.turn(), repo.path()).unwrap().unwrap().branches.len(), 5001);
    assert!(start.elapsed() < Duration::from_secs(2), "{:?}", start.elapsed());
}

#[test]
fn a_submodule_is_only_said_to_be_another_commit() {
    let inner = Repo::new();
    inner.change("a.md", "1");
    let repo = Repo::new();
    repo.git(&["submodule", "add", "-q", &inner.path().to_string_lossy(), "inner"]);
    repo.commit("with");
    let inside = repo.path().join("inner");
    git(&inside, &["commit", "-q", "--allow-empty", "-m", "next"]);
    let head = repo.id("HEAD");
    let kinds = |files: Vec<Entry>| files.into_iter().map(|file| (file.path, file.state, file.kind)).collect::<Vec<_>>();
    let changed = [("inner".to_string(), State::Modified, Kind::Submodule)];
    assert_eq!(kinds(compare(&repo.turns, &repo.turn(), repo.path(), &head, None, false).unwrap().files), changed);
    let next = repo.commit("moved on");
    assert_eq!(kinds(commit(&repo.turns, &repo.turn(), repo.path(), Some(&next), false, None).unwrap().files), changed);
}

#[cfg(unix)]
#[test]
fn a_link_holds_where_it_leads() {
    let repo = Repo::new();
    std::os::unix::fs::symlink("/etc/passwd", repo.path().join("a.md")).unwrap();
    let id = repo.commit("link");
    let file = commit(&repo.turns, &repo.turn(), repo.path(), Some(&id), false, None).unwrap().files.remove(0);
    assert_eq!(file.kind, Kind::Link);
    assert_eq!(repo.versions("a.md", None, file.new.as_ref(), false).new, "/etc/passwd");
    assert_eq!(repo.versions("a.md", None, None, true).new, "/etc/passwd");
    fs::remove_file(repo.path().join("a.md")).unwrap();
    std::os::unix::fs::symlink("/etc/passwd", repo.path().join("a.md")).unwrap();
    assert_eq!(repo.work(&id), []);
}

/// Every file below, with when it was written.
fn every(dir: &Path, into: &mut BTreeMap<PathBuf, (Vec<u8>, std::time::SystemTime)>) {
    for entry in fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        let meta = fs::symlink_metadata(&path).unwrap();
        if meta.is_dir() {
            into.insert(path.clone(), (Vec::new(), meta.modified().unwrap()));
            every(&path, into);
        } else {
            into.insert(path.clone(), (fs::read(&path).unwrap_or_default(), meta.modified().unwrap()));
        }
    }
}

/// Asks everything there is to ask.
fn use_all(repo: &Repo) {
    let head = repository(&repo.turns, &repo.turn(), repo.path()).unwrap().unwrap().head.unwrap();
    let line = repo.line_in("", None, None, 100);
    merges(&repo.turns, &repo.turn(), repo.path(), &head, None).unwrap();
    search(&repo.turns, &repo.turn(), repo.path(), &head, "x", 0, 9).unwrap();
    for one in &line.commits {
        if one.parents.len() > 1 {
            merged(&repo.turns, &repo.turn(), repo.path(), &one.id, 0, 9).unwrap();
        }
        compare(&repo.turns, &repo.turn(), repo.path(), &one.id, Some(&head), true).unwrap();
        for own in [true, false] {
            for file in compare(&repo.turns, &repo.turn(), repo.path(), &one.id, None, own).unwrap().files {
                if file.state != State::Deleted {
                    repo.versions(&file.path, file.old.as_ref(), None, true);
                }
            }
        }
        for file in commit(&repo.turns, &repo.turn(), repo.path(), Some(&one.id), false, None).unwrap().files {
            repo.versions(&file.path, file.old.as_ref(), file.new.as_ref(), false);
            repo.line_in("", None, Some(&file.path), 9);
            if let Some(new) = &file.new {
                bytes(&repo.turns, &repo.turn(), repo.path(), new).unwrap();
            }
        }
    }
}

fn with_everything() -> Repo {
    let repo = Repo::new();
    repo.change("a.md", "one\n");
    repo.git(&["checkout", "-qb", "side"]);
    repo.change("b.x", "two\n");
    repo.git(&["checkout", "-q", "main"]);
    repo.change("a.md", "three\n");
    repo.git(&["merge", "-q", "-m", "merged", "side"]);
    std::thread::sleep(Duration::from_millis(20));
    // Written again as it was, changed, and new.
    repo.write("a.md", "three\n");
    repo.write("b.x", "changed\n");
    repo.write("c.md", "new\n");
    repo
}

#[test]
fn a_repository_is_byte_for_byte_the_same_after_all_of_it() {
    let repo = with_everything();
    let mut before = BTreeMap::new();
    every(repo.path(), &mut before);
    use_all(&repo);
    let mut after = BTreeMap::new();
    every(repo.path(), &mut after);
    assert_eq!(before.keys().collect::<Vec<_>>(), after.keys().collect::<Vec<_>>());
    for (path, was) in &before {
        assert!(was == &after[path], "{path:?} was written");
    }
    // The check notices what Git does on its own.
    repo.git(&["status"]);
    let mut other = BTreeMap::new();
    every(repo.path(), &mut other);
    assert!(before != other);
}

#[cfg(unix)]
#[test]
fn nothing_a_repository_is_set_to_runs_or_changes_what_is_answered() {
    let repo = with_everything();
    let plain = |repo: &Repo| {
        let head = repo.id("HEAD");
        (repo.line_in("", None, None, 9), commit(&repo.turns, &repo.turn(), repo.path(), Some(&head), false, None).unwrap(), repo.work(&head), repo.line_in("", None, Some("a.md"), 9))
    };
    let before = plain(&repo);
    let marker = repo.path().join(".git/ran");
    let script = repo.path().join(".git/script.sh");
    fs::write(&script, format!("#!/bin/sh\necho \"$0 $*\" >> '{}'\ncat\n", marker.display())).unwrap();
    fs::set_permissions(&script, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let script = script.to_string_lossy().into_owned();
    fs::write(repo.path().join(".git/info/attributes"), "* diff=run filter=run\n").unwrap();
    for (name, value) in [
        ("core.fsmonitor", script.as_str()),
        ("core.pager", &script),
        ("pager.log", "true"),
        ("diff.external", &script),
        ("diff.run.textconv", &script),
        ("diff.run.command", &script),
        ("filter.run.clean", &script),
        ("filter.run.smudge", &script),
        ("filter.run.process", &script),
        ("filter.run.required", "true"),
        ("gpg.program", &script),
        ("log.showSignature", "true"),
        ("log.showRoot", "false"),
        ("log.follow", "true"),
        ("log.decorate", "false"),
        ("log.excludeDecoration", "refs/tags/*"),
        ("log.diffMerges", "remerge"),
        ("log.date", "relative"),
        ("format.pretty", "oneline"),
        ("diff.orderFile", "/not/there"),
        ("diff.relative", "true"),
        ("diff.noprefix", "true"),
        ("diff.renames", "false"),
        ("diff.ignoreSubmodules", "all"),
        ("diff.wsErrorHighlight", "all"),
        ("color.ui", "always"),
        ("core.quotePath", "true"),
        ("core.abbrev", "5"),
        ("i18n.logOutputEncoding", "GBK"),
        ("alias.log", "!false"),
    ] {
        repo.git(&["config", name, value]);
    }
    // A signed commit asks for the program.
    let raw = repo.git(&["cat-file", "commit", "HEAD"]).replacen("\n\n", "\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n x\n -----END PGP SIGNATURE-----\n\n", 1) + "\n";
    let signed = lossy(&git_with(repo.path(), &["hash-object", "-t", "commit", "-w", "--stdin"], raw.as_bytes()));
    repo.git(&["update-ref", "HEAD", signed.trim()]);
    let _ = fs::remove_file(&marker);
    use_all(&repo);
    let mut after = plain(&repo);
    assert!(!marker.exists(), "ran: {}", fs::read_to_string(&marker).unwrap());
    // Only the id of the signed one is another.
    for line in [&mut after.0, &mut after.3] {
        for commit in &mut line.commits {
            if commit.id.0 == signed.trim() {
                commit.id = before.0.commits[0].id.clone();
            }
        }
    }
    assert_eq!(before, after);
    // The programs would run.
    let _ = Command::new("git").arg("-C").arg(repo.path()).args(["log", "-1", "-p"]).output().unwrap();
    let _ = Command::new("git").arg("-C").arg(repo.path()).arg("status").output().unwrap();
    let ran = fs::read_to_string(&marker).unwrap();
    assert!(ran.lines().count() > 2, "{ran}");
}

#[test]
fn only_full_ids_are_ids() {
    for wrong in ["", "HEAD", "--all", "abc", &"A".repeat(40), &"0".repeat(39), &format!("{}^", "0".repeat(40))] {
        assert!(serde_json::from_value::<Id>(wrong.into()).is_err(), "{wrong}");
    }
    assert!(serde_json::from_value::<Id>("0f".repeat(20).into()).is_ok() && serde_json::from_value::<Id>("0f".repeat(32).into()).is_ok());
}

#[test]
fn a_later_request_takes_the_turn_and_an_earlier_one_never_does() {
    let repo = Repo::new();
    let id = repo.change("a", "1");
    let turn = |no| Turn { of: "tab:commit".into(), no };
    assert!(commit(&repo.turns, &turn(2), repo.path(), Some(&id), false, None).is_ok());
    assert_eq!(commit(&repo.turns, &turn(1), repo.path(), Some(&id), false, None).unwrap_err().code, "stale");
    assert!(commit(&repo.turns, &turn(3), repo.path(), Some(&id), false, None).is_ok());
}

#[cfg(unix)]
#[test]
fn programs_of_a_request_nobody_waits_for_are_ended() {
    let turns = Turns::default();
    for by_stopping in [false, true] {
        let running = turns.take(&Turn { of: "tab:a".into(), no: 1 }).unwrap();
        let waits = running.clone();
        let (tell, told) = std::sync::mpsc::channel();
        let asked = std::thread::spawn(move || {
            waits.read(Command::new("sh").args(["-c", "echo $$; exec sleep 60"]), Vec::new(), |output| {
                let mut line = String::new();
                output.read_line(&mut line)?;
                tell.send(line.trim().to_string()).unwrap();
                Ok(((), output.read_line(&mut line)? > 0))
            })
        });
        let id = told.recv().unwrap();
        let since = Instant::now();
        if by_stopping {
            turns.stop("tab:");
        } else {
            turns.take(&Turn { of: "tab:a".into(), no: 2 }).unwrap();
            turns.stop("");
        }
        assert_eq!(asked.join().unwrap().unwrap_err().code, "stale");
        assert!(since.elapsed() < Duration::from_secs(5));
        assert!(!Command::new("kill").args(["-0", &id]).stderr(Stdio::null()).status().unwrap().success(), "{id} is still there");
        // What it would start next does not start.
        assert_eq!(running.output(&mut Command::new("true")).unwrap_err().code, "stale");
    }
}

/// The browser stand-in answers the same: tests/unit/git.test.js has the other half. Ids are written there as what they are of,
/// `@message` for a commit and `=text` for contents.
#[test]
fn the_cases_the_browser_stand_in_is_held_to() {
    use serde_json::Value;
    let cases: Vec<Value> = serde_json::from_str(include_str!("../../tests/git-cases.json")).unwrap();
    for case in &cases {
        let repo = Repo::new();
        let mut names: HashMap<String, String> = HashMap::new();
        let mut time = 1_700_000_000;
        let text = |value: &Value| value.as_str().unwrap().to_string();
        for step in case["do"].as_array().unwrap() {
            let write = |files: &Value, names: &mut HashMap<String, String>| {
                for (path, held) in files.as_object().unwrap() {
                    let Some(held) = held.as_str() else { fs::remove_file(repo.path().join(path)).unwrap(); continue };
                    repo.write(path, held);
                    names.insert(repo.git(&["hash-object", "--no-filters", path]), format!("={held}"));
                }
            };
            let mut commit = |args: &[&str], author: &str| {
                let status = Command::new("git").env("GIT_CONFIG_GLOBAL", "/dev/null").env("GIT_CONFIG_NOSYSTEM", "1")
                    .env("GIT_AUTHOR_DATE", format!("@{time} +0000")).env("GIT_COMMITTER_DATE", format!("@{time} +0000"))
                    .arg("-C").arg(repo.path()).args(["-c", &format!("user.name={author}"), "-c", "user.email=t@t"]).args(args).output().unwrap().status;
                assert!(status.success(), "{args:?}");
                time += 60;
            };
            let what = |at: usize| text(&step[at]);
            let mut made = None;
            match what(0).as_str() {
                "commit" => {
                    write(&step[2], &mut names);
                    repo.git(&["add", "-A"]);
                    commit(&["commit", "-q", "-m", &what(1)], step[3]["author"].as_str().unwrap_or("你"));
                    made = Some(what(1));
                }
                "merge" => {
                    let others: Vec<String> = step[1].as_array().unwrap().iter().map(text).collect();
                    commit(&[vec!["merge", "-q", "--no-ff", "-m", &what(2)], others.iter().map(String::as_str).collect()].concat(), "你");
                    made = Some(what(2));
                }
                "branch" => { repo.git(&["checkout", "-qb", &what(1)]); }
                "orphan" => { repo.git(&["checkout", "-q", "--orphan", &what(1)]); repo.git(&["rm", "-rqf", "."]); }
                "checkout" => { repo.git(&["checkout", "-q", &what(1)]); }
                "tag" => { repo.git(&["tag", &what(1)]); }
                "remote" => { repo.git(&["update-ref", &format!("refs/remotes/{}", what(1)), "HEAD"]); }
                "write" => write(&step[1], &mut names),
                "detach" => { let id = names.iter().find(|(_, name)| **name == what(1)).unwrap().0; repo.git(&["checkout", "-q", id]); }
                "shallow" => { let id = names.iter().find(|(_, name)| **name == what(1)).unwrap().0; repo.write(".git/shallow", format!("{id}\n")); }
                other => panic!("{other}"),
            }
            if let Some(message) = made { names.insert(repo.id("HEAD").0, format!("@{}", message.lines().next().unwrap())); }
        }
        for ask in case["ask"].as_array().unwrap() {
            let args = &ask["args"];
            let id = |of: &str| args[of].as_str().map(|name| Id::read(names.iter().find(|(_, known)| *known == name).unwrap().0).unwrap());
            let count = |of: &str| args[of].as_u64().unwrap() as usize;
            let (turns, turn, folder) = (&repo.turns, &repo.turn(), &repo.path().join(text(&ask["folder"])));
            let json = |value: Result<Value, serde_json::Error>| value.unwrap();
            let answer = match ask["command"].as_str().unwrap() {
                "git_repository" => json(serde_json::to_value(repository(turns, turn, folder).unwrap())),
                "git_line" => json(serde_json::to_value(line(turns, turn, folder, id("from").as_ref(), args["path"].as_str(), count("count")).unwrap())),
                "git_merges" => json(serde_json::to_value(merges(turns, turn, folder, &id("from").unwrap(), id("until").as_ref()).unwrap())),
                "git_merged" => json(serde_json::to_value(merged(turns, turn, folder, &id("commit").unwrap(), count("skip"), count("count")).unwrap())),
                "git_search" => json(serde_json::to_value(search(turns, turn, folder, &id("from").unwrap(), &text(&args["query"]), count("skip"), count("count")).unwrap())),
                "git_commit" => json(serde_json::to_value(super::commit(turns, turn, folder, id("commit").as_ref(), args["show"] == true, args["path"].as_str()).unwrap())),
                "git_compare" => json(serde_json::to_value(compare(turns, turn, folder, &id("from").unwrap(), id("to").as_ref(), args["own"].as_bool().unwrap()).unwrap())),
                "git_file" => json(serde_json::to_value(file(turns, turn, folder, &text(&args["path"]), id("old").as_ref(), id("new").as_ref(), args["disk"].as_bool().unwrap()).unwrap())),
                other => panic!("{other}"),
            };
            assert_eq!(told(answer, &names), ask["answer"], "{}: {ask}", case["why"]);
        }
    }
}

/// With what the ids are of in their place.
fn told(value: serde_json::Value, names: &HashMap<String, String>) -> serde_json::Value {
    use serde_json::Value;
    match value {
        Value::String(text) => Value::String(names.get(&text).cloned().unwrap_or(text)),
        Value::Array(list) => list.into_iter().map(|one| told(one, names)).collect(),
        Value::Object(map) => map.into_iter().map(|(key, one)| (names.get(&key).cloned().unwrap_or(key), told(one, names))).collect(),
        other => other,
    }
}

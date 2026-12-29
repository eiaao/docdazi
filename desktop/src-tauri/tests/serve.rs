//! `docdazi serve` as the macOS app runs it: a program of its own, asked in lines of JSON.
#![cfg(target_os = "macos")]

use serde_json::{json, Value};
use std::collections::VecDeque;
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::time::{Duration, Instant};

const CLI: &str = env!("CARGO_BIN_EXE_docdazi-cli");

/// `program` with these variables and no others: who runs the tests may be an AI itself, whose own would tell the
/// command line something about the caller.
fn bare(program: &str, home: &Path) -> Command {
    let mut command = Command::new(program);
    command.env_clear().env("HOME", home).env("PATH", "/usr/bin:/bin");
    command
}

struct Served {
    child: Child,
    input: Option<ChildStdin>,
    output: BufReader<ChildStdout>,
    /// What it said by itself while an answer was waited for.
    news: VecDeque<Value>,
}

impl Served {
    fn start(data: &Path) -> Served {
        let mut child = bare(CLI, data.parent().unwrap()).arg("serve").arg(data).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
        let (input, output) = (child.stdin.take(), BufReader::new(child.stdout.take().unwrap()));
        Served { child, input, output, news: VecDeque::new() }
    }

    fn read(&mut self) -> Value {
        let mut line = String::new();
        self.output.read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }

    fn write(&mut self, request: Value) {
        writeln!(self.input.as_mut().unwrap(), "{request}").unwrap();
    }

    fn ask(&mut self, request: Value) -> Value {
        self.write(request);
        self.answer()
    }

    fn answer(&mut self) -> Value {
        loop {
            let line = self.read();
            if line["event"].is_null() {
                return line;
            }
            self.news.push_back(line);
        }
    }

    /// Asks for a result that has to be there.
    fn get(&mut self, command: &str, mut fields: Value) -> Value {
        fields["id"] = 1.into();
        fields["command"] = command.into();
        let mut answer = self.ask(fields);
        assert!(answer["error"].is_null(), "{command}: {answer}");
        answer["result"].take()
    }

    fn hears(&mut self, event: &str) -> Value {
        loop {
            let line = match self.news.pop_front() {
                Some(line) => line,
                None => self.read(),
            };
            if line["event"] == event {
                return line;
            }
        }
    }

    fn overview(&mut self) -> Value {
        self.get("notes_overview", json!({ "lang": "en" }))
    }

    fn until(&mut self, what: &str, test: impl Fn(&Value) -> bool) -> Value {
        let since = Instant::now();
        loop {
            let now = self.overview();
            if test(&now) {
                return now;
            }
            assert!(since.elapsed() < Duration::from_secs(25), "{what}: {now}");
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    fn ends(&mut self) -> i32 {
        let since = Instant::now();
        loop {
            if let Some(status) = self.child.try_wait().unwrap() {
                return status.code().unwrap_or(-1);
            }
            assert!(since.elapsed() < Duration::from_secs(5), "it is still there");
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}

impl Drop for Served {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn names() -> Value {
    json!({ "extensions": ["md"], "names": [], "prefixes": [], "generated": [] })
}

#[test]
fn answers_and_ends_with_the_app() {
    let dir = tempfile::tempdir().unwrap();
    let (data, work) = (dir.path().join("data"), dir.path().join("work"));
    fs::create_dir(&work).unwrap();
    let file = work.join("a.md");
    fs::write(&file, "one\n").unwrap();
    let mut served = Served::start(&data);
    assert_eq!(served.read(), json!({ "ready": env!("CARGO_PKG_VERSION") }));

    let list = json!({ "id": 1, "command": "unseen_files", "folder": work, "names": names() });
    assert_eq!(served.ask(list.clone()), json!({ "id": 1, "result": { "files": [], "switched": false, "trouble": null } }));
    fs::write(&file, "two\n").unwrap();
    let found = served.ask(list.clone());
    assert_eq!((&found["result"]["files"][0]["state"], &found["result"]["files"][0]["count"]), (&json!("changed"), &json!(1)));
    let hash = served.ask(json!({ "id": 2, "command": "hash", "bytes": "dHdvCg==" }))["result"].clone();
    assert_eq!(found["result"]["files"][0]["hash"], hash);
    let compared = served.ask(json!({ "id": 3, "command": "compare_seen", "folder": work, "path": file, "hash": hash, "text": null }));
    assert_eq!((&compared["result"]["old"], &compared["result"]["changes"][0]), (&json!("one\n"), &json!({ "start": 0, "end": 1, "oldStart": 0, "oldEnd": 1 })));
    assert_eq!(served.ask(json!({ "id": 4, "command": "mark_seen", "folder": work, "files": [{ "path": file, "hash": hash, "text": null }] })), json!({ "id": 4, "result": 1 }));
    assert_eq!(served.ask(list.clone())["result"]["files"], json!([]));
    assert_eq!(served.ask(json!({ "id": 5, "command": "compare_seen", "folder": "here", "path": file, "hash": "", "text": null }))["error"]["code"], "invalid-argument");

    // One at a time has the data.
    let mut second = Served::start(&data);
    assert_eq!(second.read()["error"]["code"], "locked");
    assert_eq!(second.ends(), 1);

    // Saved, told, and gone at once: what was told is still noted.
    fs::write(&file, "mine\n").unwrap();
    served.write(json!({ "id": 6, "command": "saved", "path": file, "based": hash, "bytes": "bWluZQo=" }));
    served.input = None;
    assert_eq!(served.ends(), 0);
    let mut again = Served::start(&data);
    again.read();
    assert_eq!(again.ask(list.clone())["result"]["files"], json!([]));

    // A copy the app made is its own as well.
    fs::write(work.join("copy.md"), "mine\n").unwrap();
    assert_eq!(again.ask(json!({ "id": 7, "command": "made", "path": work.join("copy.md") })), json!({ "id": 7, "result": null }));
    assert_eq!(again.ask(list.clone())["result"]["files"], json!([]));

    // Killed in the middle: the next one has the data and all that was noted.
    fs::write(&file, "theirs\n").unwrap();
    again.child.kill().unwrap();
    again.ends();
    let mut last = Served::start(&data);
    last.read();
    assert_eq!(last.ask(list)["result"]["files"][0]["count"], 1);
}

#[test]
fn what_others_changed_goes_back_and_forth() {
    let dir = tempfile::tempdir().unwrap();
    let work = fs::canonicalize(dir.path()).unwrap().join("work");
    fs::create_dir(&work).unwrap();
    let (file, new) = (work.join("a.md"), work.join("new.md"));
    fs::write(&file, "one\r\n\r\ntwo\r\n").unwrap();
    let mut served = Served::start(&dir.path().join("data"));
    served.read();
    let list = json!({ "folder": work, "names": names() });
    let left = |served: &mut Served| served.get("unseen_files", list.clone())["files"].as_array().unwrap().iter().map(|f| (f["state"].as_str().unwrap().to_string(), f["count"].as_u64())).collect::<Vec<_>>();
    assert_eq!(left(&mut served), []);
    fs::write(&file, "ONE\r\n\r\nTWO\r\n").unwrap();
    fs::write(&new, "new\n").unwrap();
    let files = served.get("unseen_files", list.clone())["files"].clone();
    let asked = json!({ "folder": work, "path": file, "hash": files[0]["hash"], "encoding": "utf-8" });
    let compared = served.get("compare_seen", json!({ "folder": work, "path": file, "hash": files[0]["hash"], "text": null }));
    let mut place = asked.clone();
    place["place"] = compared["changes"][1].clone();
    let first = served.get("restore_place", place.clone());
    assert_eq!(fs::read_to_string(&file).unwrap(), "ONE\r\n\r\ntwo\r\n");
    assert_eq!((&first["path"], &first["document"]["text"], &first["document"]["lineEnding"]), (&json!(file), &json!("ONE\n\ntwo\n"), &json!("crlf")));
    assert_eq!((&first["compared"]["changes"], &first["compared"]["hash"]), (&json!([compared["changes"][0]]), &first["document"]["baseline"]["hash"]));
    // The hash is that of the text before.
    assert_eq!(served.ask(json!({ "id": 9, "command": "restore_file", "folder": work, "path": file, "hash": files[0]["hash"] }))["error"]["code"], "conflict");
    let second = served.get("restore_file", json!({ "folder": work, "path": file, "hash": first["document"]["baseline"]["hash"] }));
    assert_eq!((left(&mut served), second["compared"]["state"].as_str()), (vec![("new".to_string(), None)], Some("same")));

    // The app moves a new file to the Trash.
    assert_eq!(served.ask(json!({ "id": 9, "command": "restore_file", "folder": work, "path": new, "hash": files[1]["hash"] }))["error"]["code"], "invalid-argument");
    assert_eq!(served.get("is_still", json!({ "path": new, "hash": files[1]["hash"] })), json!(true));
    assert_eq!(served.get("is_still", json!({ "path": new, "hash": files[0]["hash"] })), json!(false));
    let trash = dir.path().join("trash.md");
    fs::rename(&new, &trash).unwrap();
    let third = served.get("removed", json!({ "path": new, "hash": files[1]["hash"] }));
    assert_eq!(left(&mut served), []);
    fs::rename(&trash, &new).unwrap();
    assert_eq!(served.get("undo_step", json!({ "step": third })), json!({ "path": new, "document": null }));

    let undone = served.get("undo_step", json!({ "step": second["step"] }));
    assert_eq!((&undone["path"], &undone["document"]["text"]), (&json!(file), &json!("ONE\n\ntwo\n")));
    served.get("undo_step", json!({ "step": first["step"] }));
    assert_eq!(fs::read_to_string(&file).unwrap(), "ONE\r\n\r\nTWO\r\n");
    assert_eq!(left(&mut served), [("changed".to_string(), Some(2)), ("new".to_string(), None)]);
    assert_eq!(served.ask(json!({ "id": 9, "command": "undo_step", "step": first["step"] }))["error"]["code"], "stale");
}

/// The app with a folder open, and the command line beside it.
struct Room {
    dir: tempfile::TempDir,
    data: PathBuf,
    work: PathBuf,
    file: PathBuf,
}

const TEXT: &str = "# Plan\n\nfirst\n\nTea costs 331\n";

impl Room {
    fn new() -> Room {
        let dir = tempfile::tempdir().unwrap();
        // As the system names it, and as an AI in it does.
        let root = fs::canonicalize(dir.path()).unwrap();
        let (data, work) = (root.join("data"), root.join("my work"));
        fs::create_dir(&work).unwrap();
        fs::write(work.join("plan.md"), TEXT).unwrap();
        fs::write(work.join(".env"), "KEY=hush\n").unwrap();
        fs::write(root.join("other.md"), "x\n").unwrap();
        Room { file: work.join("plan.md"), dir, data, work }
    }

    fn app(&self) -> Served {
        let mut served = Served::start(&self.data);
        served.read();
        served.get("folders", json!({ "folders": [self.work] }));
        served.get("unseen_files", json!({ "folder": self.work, "names": { "extensions": ["md"], "names": [], "prefixes": [".env"], "generated": [] } }));
        served.overview();
        served
    }

    fn cli(&self) -> Command {
        self.with(CLI)
    }

    /// In the folder that is open, and the same data as the app.
    fn with(&self, program: &str) -> Command {
        let mut command = bare(program, self.data.parent().unwrap());
        command.env("DOCDAZI_DATA", &self.data).current_dir(&self.work);
        command
    }

    fn runs(&self, args: &[&str]) -> Result<String, String> {
        let done = self.cli().args(args).output().unwrap();
        let text = |bytes: Vec<u8>| String::from_utf8(bytes).unwrap();
        if done.status.success() { Ok(text(done.stdout)) } else { Err(text(done.stderr)) }
    }

    /// Claude Code runs this when it starts and when it is done, with the variables it gives its hooks.
    fn hook(&self, id: &str, source: &str) -> Child {
        let input = json!({ "session_id": id, "cwd": self.work, "hook_event_name": "SessionStart", "source": source });
        let mut child = self.cli().arg("hook").envs([("CLAUDECODE", "1"), ("CLAUDE_CODE_ENTRYPOINT", "cli")]).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn().unwrap();
        child.stdin.take().unwrap().write_all(input.to_string().as_bytes()).unwrap();
        child
    }

    fn note(&self, served: &mut Served, words: &str) -> u64 {
        served.get("begin_note", json!({ "path": self.file, "text": TEXT, "place": { "start": 4, "end": 5, "quote": "331" } }));
        served.get("add_note", json!({ "words": words }))["id"].as_u64().unwrap()
    }
}

fn presence(book: &Value) -> &Value {
    &book["sessions"][0]["presence"]
}

/// From the remark to the answer, with the app and the command line as they are.
#[test]
fn an_idle_ai_is_woken_and_answers() {
    let room = Room::new();
    let mut app = room.app();
    let hook = room.hook("one", "startup");
    let book = app.until("it waits", |book| presence(book) == "waiting");
    let key = book["sessions"][0]["key"].as_str().unwrap().to_string();
    assert!(key.starts_with(&format!("mac-{}-", std::process::id())), "{key}");
    assert_eq!(book["sessions"][0]["name"], json!("Claude Code · my work"));

    let ids = [room.note(&mut app, "make it 313"), room.note(&mut app, "in euros")];
    app.get("hand_over", json!({ "ids": ids, "to": key, "lang": "en" }));
    let woken = hook.wait_with_output().unwrap();
    assert_eq!(woken.status.code(), Some(2), "this is what wakes Claude Code");
    let said = String::from_utf8(woken.stderr).unwrap();
    assert!(said.contains(r#""user_comment":"make it 313""#) && said.contains(r#""file":"plan.md""#) && said.contains("comments --got 1 2"), "{said}");
    // It has them and works; that it received them it has not said.
    let book = app.until("it works", |book| presence(book) == "busy");
    assert_eq!((&book["notes"][0]["state"], &book["untaken"]), (&json!("sent"), &json!([])));

    assert_eq!(room.runs(&["comments", "--got", "1", "2"]).unwrap(), "Confirmed: 1 2\n");
    app.until("received", |book| book["notes"][1]["state"] == "got");
    assert_eq!(room.runs(&["reply", "1", "now <b>313</b>"]).unwrap(), "Answered. Still to answer: 2\n");
    let book = app.until("answered", |book| book["notes"][0]["state"] == "replied");
    assert_eq!(book["notes"][0]["messages"][1]["text"], "now <b>313</b>");
    // Closed in between, it is told of what came meanwhile.
    drop(app);
    assert_eq!(room.runs(&["reply", "2", "done"]).unwrap(), "Answered. Nothing is left.\n");
    let mut app = room.app();
    app.until("answered while it was closed", |book| book["notes"][1]["state"] == "replied");

    // What the user does with an answer.
    app.get("solve_note", json!({ "note": 1, "solved": true }));
    app.get("solve_note", json!({ "note": 1, "solved": false }));
    app.get("ask_again", json!({ "note": 2, "words": "in dollars" }));
    app.get("edit_note", json!({ "note": 2, "words": "in pounds" }));
    let book = app.overview();
    assert_eq!((&book["notes"][0]["state"], &book["notes"][1]["state"], &book["notes"][1]["round"]), (&json!("replied"), &json!("draft"), &json!(2)));
    assert_eq!(book["notes"][1]["messages"].as_array().unwrap().last().unwrap()["text"], "in pounds");
    let note = app.get("remove_note", json!({ "note": 2 }));
    app.get("restore_note", json!({ "note": note }));
    assert_eq!(app.overview()["notes"], book["notes"]);

    // Done with its work it waits again; after /clear another one waits in its place.
    let first = room.hook("one", "");
    app.until("it waits again", |book| presence(book) == "waiting");
    let mut second = room.hook("two", "clear");
    assert!(first.wait_with_output().unwrap().status.success(), "the one before ends without a word");
    let book = app.until("the new conversation", |book| book["sessions"][0]["id"] == "two");
    assert_eq!((book["sessions"].as_array().unwrap().len(), &book["sessions"][0]["key"]), (1, &json!(key)));
    // Ended by force it is soon known not to wait any more.
    second.kill().unwrap();
    second.wait().unwrap();
    let id = room.note(&mut app, "one more");
    app.get("hand_over", json!({ "ids": [id], "to": key, "lang": "en" }));
    let book = app.until("away", |book| presence(book) == "away");
    assert_eq!((&book["notes"][2]["state"], book["untaken"].as_array().unwrap().len()), (&json!("sent"), 1), "the remark is still there");
}

/// What waits ends with the AI it belongs to.
#[test]
fn what_waits_ends_with_its_ai() {
    let room = Room::new();
    let mut app = room.app();
    // Not a shell: this is the AI.
    let mut ai = room.with("/usr/bin/perl").args(["-e", "system(@ARGV)", CLI, "wait"]).spawn().unwrap();
    let book = app.until("it waits", |book| presence(book) == "waiting");
    let key = book["sessions"][0]["key"].as_str().unwrap().to_string();
    assert!(key.starts_with(&format!("mac-{}-", ai.id())), "{key}");
    assert_eq!(book["sessions"][0]["name"], json!("AI · my work"), "nothing says which one it is");
    let owner = fs::read_to_string(room.data.join("inbox/sessions").join(&key).join("owner")).unwrap();
    ai.kill().unwrap();
    ai.wait().unwrap();
    let since = Instant::now();
    app.until("it is gone", |book| book["sessions"].as_array().unwrap().is_empty());
    assert!(since.elapsed() < Duration::from_secs(4), "{:?}", since.elapsed());
    let there = Command::new("/bin/kill").args(["-0", owner.trim()]).stderr(Stdio::null()).status().unwrap();
    assert!(!there.success(), "nothing of it is left");
}

#[test]
fn an_ai_reaches_only_the_folder_that_is_open() {
    let room = Room::new();
    let mut app = room.app();
    fs::write(&room.file, TEXT.replace("331", "313 whispered")).unwrap();
    fs::write(room.work.join(".env"), "KEY=hush hush\n").unwrap();
    let changes = room.runs(&["changes"]).unwrap();
    assert!(changes.contains("plan.md  1 place(s), line 5") && changes.contains(".env  changed (it may hold keys") && !changes.contains("hush") && !changes.contains("whispered"), "{changes}");
    assert!(room.runs(&["open", "../other.md"]).unwrap_err().contains("not in the folder"));
    std::os::unix::fs::symlink(room.dir.path().join("other.md"), room.work.join("link.md")).unwrap();
    assert!(room.runs(&["open", "link.md"]).unwrap_err().contains("not in the folder"));

    // The app shows it, and says so.
    let asked = room.cli().args(["open", "plan.md"]).stdout(Stdio::piped()).spawn().unwrap();
    let open = app.hears("open");
    assert_eq!((&open["path"], &open["folder"]), (&json!(room.file), &json!(room.work)));
    app.get("opened", json!({ "name": open["name"], "opened": true }));
    let done = asked.wait_with_output().unwrap();
    assert!(String::from_utf8(done.stdout).unwrap().starts_with("Opened in DocDazi: "));

    // Closed: the same folder, and no more.
    drop(app);
    assert!(room.runs(&["changes"]).unwrap().contains("plan.md  1 place(s)"));
    assert!(room.runs(&["open", "../other.md"]).unwrap_err().contains("not in the folder"));
    // The setting holds there as well.
    let mut off = Served::start(&room.data);
    off.read();
    off.get("track_changes", json!({ "on": false }));
    drop(off);
    assert!(room.runs(&["changes"]).unwrap_err().contains("switched off"));
}

/// The macOS app asks without waiting for the answer about the list.
#[test]
fn the_files_an_app_lists_are_filtered_found_and_counted() {
    let dir = tempfile::tempdir().unwrap();
    let mut app = Served::start(&dir.path().join("data"));
    app.read();
    let all = json!({ "types": [], "extensions": [], "rule": "", "regex": false, "hidden": [] });
    let with = |key: &str, value: Value| { let mut filter = all.clone(); filter[key] = value; filter };
    let files: Vec<String> = (0..20_000).map(|i| format!("src/{i}.rs")).chain(["docs/计划 plan.md".into(), "plan.csv".into()]).collect();
    app.write(json!({ "id": 7, "command": "list_files", "list": "w", "version": 3, "files": files }));
    app.write(json!({ "id": 8, "command": "filter_files", "list": "w", "version": 3, "filter": with("types", json!(["documents", "tables"])) }));
    assert_eq!([app.answer(), app.answer()], [json!({ "id": 7, "result": null }), json!({ "id": 8, "result": { "files": [20_000, 20_001] } })]);

    let mut find = |filter: &Value, query: &str, regex: bool| app.get("find_files", json!({ "list": "w", "version": 3, "filter": filter, "query": query, "regex": regex }));
    assert_eq!(find(&all, "plan", false), json!({ "hits": [[20_000, [3, 4], []], [20_001, [0, 4], []]] }));
    assert_eq!(find(&with("rule", "!*.csv".into()), "^docs/计划", true), json!({ "hits": [[20_000, [0, 2], [0, 4]]] }));
    assert_eq!(find(&all, "^docs/(", true), json!({ "wrong": "query" }));
    let unfinished = json!({ "types": [], "extensions": [], "rule": "(", "regex": true, "hidden": [] });
    assert_eq!(find(&unfinished, "plan", false), json!({ "wrong": "rule" }));
    assert_eq!(app.get("filter_files", json!({ "list": "w", "version": 3, "filter": unfinished })), json!({ "wrong": "rule" }));
    assert_eq!(app.get("count_files", json!({ "list": "w", "version": 3, "filters": [all, unfinished] })), json!({
        "types": [["documents", 1], ["tables", 1], ["code", 20_000], ["pictures", 0], ["pdf", 0], ["media", 0]],
        "extensions": [["rs", 20_000], ["csv", 1], ["md", 1]],
        "filters": [20_002, null],
    }));

    app.get("forget_files", json!({ "list": "w" }));
    let gone = app.ask(json!({ "id": 9, "command": "filter_files", "list": "w", "version": 3, "filter": all }));
    assert_eq!(gone["error"]["code"], "unknown-list");
}

#[test]
fn answers_about_git_history() {
    let dir = tempfile::tempdir().unwrap();
    let (data, work) = (dir.path().join("data"), dir.path().join("work"));
    fs::create_dir(&work).unwrap();
    let git = |args: &[&str]| {
        let mut command = bare("git", dir.path());
        command.args(["-c", "user.name=t", "-c", "user.email=t@t", "-C"]).arg(&work).args(args);
        assert!(command.status().unwrap().success(), "{args:?}");
    };
    let mut served = Served::start(&data);
    served.read();
    let mut no = 0;
    let mut ask = |command: &str, mut fields: Value| {
        no += 1;
        fields["turn"] = json!({ "of": "tab", "no": no });
        fields["folder"] = json!(work);
        served.get(command, fields)
    };
    assert_eq!(ask("git_repository", json!({})), Value::Null);
    git(&["init", "-q"]);
    fs::write(work.join("a.md"), "one\n").unwrap();
    git(&["add", "."]);
    git(&["commit", "-qm", "first"]);
    fs::write(work.join("a.md"), "two\n").unwrap();
    git(&["commit", "-qam", "second"]);
    let repository = ask("git_repository", json!({}));
    let head = &repository["head"];
    let line = ask("git_line", json!({ "from": null, "path": null, "count": 1 }));
    assert_eq!((&line["commits"][0]["id"], &line["commits"][0]["subject"], &line["cut"]), (head, &json!("second"), &json!(false)));
    let first = &ask("git_line", json!({ "from": line["next"]["from"], "path": "a.md", "count": 1 }))["commits"][0]["id"];
    assert_eq!(ask("git_merges", json!({ "from": head, "until": null })), json!({}));
    assert_eq!(ask("git_search", json!({ "from": head, "query": "FIRST", "skip": 0, "count": 5 }))["commits"][0]["id"], *first);
    let file = &ask("git_commit", json!({ "commit": head }))["files"][0];
    assert_eq!((&file["path"], &file["from"], &file["state"], &file["kind"]), (&json!("a.md"), &Value::Null, &json!("modified"), &json!("file")));
    let versions = ask("git_file", json!({ "path": "a.md", "old": file["old"], "new": file["new"], "disk": false }));
    assert_eq!(versions, json!({ "why": null, "old": "one\n", "new": "two\n", "changes": [{ "start": 0, "end": 1, "oldStart": 0, "oldEnd": 1 }], "rewritten": false }));
    assert_eq!(ask("git_compare", json!({ "from": first, "to": head, "own": true }))["base"], *first);
    assert_eq!(ask("git_bytes", json!({ "object": file["old"] })), json!("b25lCg=="));
    let to = dir.path().join("a 1.md");
    served.get("git_save_version", json!({ "folder": work, "object": file["old"], "to": to }));
    assert_eq!(fs::read_to_string(&to).unwrap(), "one\n");
    let late = served.ask(json!({ "id": 5, "command": "git_commit", "turn": { "of": "tab", "no": 1 }, "folder": work, "commit": head }));
    assert_eq!(late["error"]["code"], "stale");
    served.get("git_stop", json!({ "of": "tab" }));
}

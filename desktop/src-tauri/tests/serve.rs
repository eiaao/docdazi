//! `docdazi serve` as the macOS app runs it: a program of its own, asked in lines of JSON.
#![cfg(unix)]

use serde_json::{json, Value};
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::time::{Duration, Instant};

struct Served {
    child: Child,
    input: Option<ChildStdin>,
    output: BufReader<ChildStdout>,
}

impl Served {
    fn start(data: &Path) -> Served {
        let mut child = Command::new(env!("CARGO_BIN_EXE_docdazi-cli")).arg("serve").arg(data).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
        let (input, output) = (child.stdin.take(), BufReader::new(child.stdout.take().unwrap()));
        Served { child, input, output }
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
        self.read()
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
    assert_eq!(served.ask(json!({ "id": 4, "command": "mark_seen", "folder": work, "files": [{ "path": file, "hash": hash, "text": null }] })), json!({ "id": 4, "result": null }));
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

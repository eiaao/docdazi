//! The command line an AI uses: `docdazi open`, `changes`, `comments`, `reply` and `wait`; `connect` once
//! (connect.rs). It and the app talk by files on this computer only (inbox.rs). It reaches no more than
//! the folder that is open in the app and the remarks that were handed to the AI that asks.
//!
//! In WSL it is called by docdazi.sh, which says who asks and does the waiting there.

use crate::connect;
use crate::error::{AppError, AppResult};
use crate::inbox::{self, Book, Event, Lang, Session};
use crate::pathkey;
use crate::seen::{self, Seen, State, Unseen};
use crate::services::{follows_changes, lock_data_dir, DataLock};
use crate::session::SessionData;
use crate::store::{self, Prefs};
use crate::wsl::Wsl;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

/// How long the app has for an answer.
const PATIENCE: Duration = Duration::from_secs(10);
/// Of this many files the lines are told; of more only how many there are.
const DETAILS: usize = 100;

const HELP_ZH: &str = "文档搭子的命令行：
  docdazi open 文件              在文档搭子里打开给用户看
  docdazi changes [文件夹]       用户还没看过的改动
  docdazi comments               交给你的意见
  docdazi comments --got 3 4     确认收到第 3、4 条
  docdazi reply 3 '改了什么'     回复第 3 条（文字用 - 表示从标准输入读）
  docdazi wait                   等到有意见为止
  docdazi connect                接入 Claude Code：先显示要写什么，加 --yes 才写
  docdazi disconnect             撤销接入，同样先显示";
const HELP_EN: &str = "The command line of DocDazi:
  docdazi open FILE              open it in DocDazi for the user
  docdazi changes [FOLDER]       changes the user has not looked at
  docdazi comments               remarks handed to you
  docdazi comments --got 3 4     say that you received remarks 3 and 4
  docdazi reply 3 'what changed' answer remark 3 (- reads the text from standard input)
  docdazi wait                   wait until there are remarks
  docdazi connect                connect Claude Code: shows what it would write, writes with --yes
  docdazi disconnect             undo that, in the same way";

/// Who asks, and from where.
#[derive(Debug, Default)]
pub struct Caller {
    pub wsl: Option<Wsl>,
    /// The Windows way.
    pub cwd: String,
    pub home: String,
    pub session: Option<String>,
    pub tool: String,
    /// What runs docdazi.sh inside WSL.
    pub script: String,
    /// Where Claude Code keeps its settings, when that is not in the home folder.
    pub claude: String,
}

impl Caller {
    fn path(&self, path: &str) -> AppResult<PathBuf> {
        let path = self.wsl.as_ref().map_or_else(|| path.to_string(), |wsl| wsl.to_windows(path));
        // Absolute paths replace the folder.
        pathkey::normalize(&Path::new(&self.cwd).join(path).to_string_lossy())
    }

    pub fn shown(&self, path: &str) -> String {
        self.wsl.as_ref().map_or_else(|| path.to_string(), |wsl| wsl.to_unix(path))
    }
}

/// The options before the command. Without any it is called from Windows itself.
fn caller(args: &mut std::iter::Peekable<impl Iterator<Item = String>>) -> AppResult<Caller> {
    let (mut caller, mut distro, mut mount) = (Caller::default(), None, "/mnt/".to_string());
    while let Some(option) = args.next_if(|arg| ["--wsl", "--mount", "--cwd", "--home", "--session", "--tool", "--script", "--claude"].contains(&arg.as_str())) {
        let value = args.next().ok_or_else(|| AppError::invalid(option.clone()))?;
        match option.as_str() {
            "--wsl" => distro = Some(value),
            "--mount" => mount = value,
            "--cwd" => caller.cwd = value,
            "--home" => caller.home = value,
            "--session" => caller.session = Some(value),
            "--tool" => caller.tool = value,
            "--claude" => caller.claude = value,
            _ => caller.script = value,
        }
    }
    if let Some(distro) = distro {
        let wsl = Wsl { distro, mount };
        (caller.cwd, caller.home, caller.claude) = (wsl.to_windows(&caller.cwd), wsl.to_windows(&caller.home), wsl.to_windows(&caller.claude));
        caller.wsl = Some(wsl);
        return Ok(caller);
    }
    if caller.cwd.is_empty() {
        caller.cwd = std::env::current_dir()?.to_string_lossy().into_owned();
    }
    if caller.home.is_empty() {
        let name = if cfg!(windows) { "USERPROFILE" } else { "HOME" };
        caller.home = std::env::var(name).map_err(|_| AppError::invalid(name))?;
    }
    if caller.claude.is_empty() {
        caller.claude = std::env::var("CLAUDE_CONFIG_DIR").unwrap_or_default();
    }
    #[cfg(any(windows, target_os = "macos"))]
    if caller.session.is_none() {
        (caller.session, caller.tool) = native::ai()?;
    }
    Ok(caller)
}

/// Where Tauri puts the app's data, or where `DOCDAZI_DATA` says.
fn data_dir() -> AppResult<PathBuf> {
    if let Some(dir) = std::env::var_os("DOCDAZI_DATA") {
        return Ok(dir.into());
    }
    let missing = |name: &str| AppError::invalid(format!("{name} is not set"));
    let base = if cfg!(windows) {
        std::env::var_os("APPDATA").map(PathBuf::from).ok_or_else(|| missing("APPDATA"))?
    } else if cfg!(target_os = "macos") {
        // Where the macOS app has it (AppData.swift). One built to try things out has a name of its own.
        let home = std::env::var_os("HOME").ok_or_else(|| missing("HOME"))?;
        return Ok(Path::new(&home).join("Library/Application Support").join(option_env!("DOCDAZI_FOLDER").unwrap_or("DocDazi")));
    } else {
        match std::env::var_os("XDG_DATA_HOME") {
            Some(dir) => dir.into(),
            None => PathBuf::from(std::env::var_os("HOME").ok_or_else(|| missing("HOME"))?).join(".local/share"),
        }
    };
    Ok(base.join(env!("DOCDAZI_IDENTIFIER")))
}

pub fn main() -> i32 {
    let mut args = std::env::args().skip(1).peekable();
    #[cfg(target_os = "macos")]
    if args.next_if(|arg| arg == "serve").is_some() {
        return crate::serve::main(args);
    }
    // Before anything is known the text is in both languages.
    let mut lang = None;
    let result = (|| {
        let caller = caller(&mut args)?;
        let data = data_dir()?;
        let desk: inbox::Desk = match inbox::read(&inbox::root(&data).join("app.json")) {
            Ok(text) => serde_json::from_str(&text).map_err(|e| AppError::new("io", format!("app.json: {e}")))?,
            Err(err) if err.kind() == io::ErrorKind::NotFound => return Err(AppError::new("closed", "请先打开一次文档搭子。 / Open DocDazi once first.")),
            Err(err) => return Err(AppError::io_at(err, "app.json")),
        };
        lang = Some(desk.lang);
        Line { inbox: inbox::root(&data), data, desk, caller }.run(args.collect())
    })();
    match result {
        Ok(text) => {
            if !text.is_empty() {
                println!("{}", text.trim_end());
            }
            0
        }
        Err(err) => {
            // What was written for the reader needs no code.
            if err.code == "told" || err.code == "closed" { eprintln!("docdazi: {}", err.message) } else { eprintln!("docdazi: {err}") }
            1
        }
    }
}

fn told(text: impl Into<String>) -> AppError {
    AppError::new("told", text)
}

struct Line {
    data: PathBuf,
    inbox: PathBuf,
    desk: inbox::Desk,
    caller: Caller,
}

impl Line {
    fn say(&self, zh: &'static str, en: &'static str) -> &'static str {
        self.desk.lang.pick(zh, en)
    }

    fn run(&self, args: Vec<String>) -> AppResult<String> {
        let args: Vec<&str> = args.iter().map(String::as_str).collect();
        match args[..] {
            ["open", file] => self.open(file),
            ["changes"] => self.changes(&self.caller.cwd),
            ["changes", folder] => self.changes(&self.caller.path(folder)?.to_string_lossy()),
            ["comments"] => self.comments(),
            ["comments", "--got", ..] if args.len() > 2 => self.got(&args[2..]),
            ["reply", number, "-"] => {
                let mut text = String::new();
                io::stdin().read_to_string(&mut text)?;
                self.reply(number, &text)
            }
            ["reply", number, text] => self.reply(number, text),
            ["hook"] => self.hook(),
            ["wait"] => self.wait(),
            ["connect"] | ["disconnect"] => connect::run(&self.caller, self.desk.lang, args[0] == "connect", false),
            ["connect", "--yes"] | ["disconnect", "--yes"] => connect::run(&self.caller, self.desk.lang, args[0] == "connect", true),
            #[cfg(any(windows, target_os = "macos"))]
            ["busy", dir, me, ai] => native::busy(Path::new(dir), me, ai).map(|()| String::new()),
            [] | ["help" | "--help" | "-h"] => Ok(self.say(HELP_ZH, HELP_EN).to_string()),
            _ => Err(told(self.say(HELP_ZH, HELP_EN))),
        }
    }

    /// The app holds its data while it runs; none: it is closed, and nobody else changes the data now.
    fn hold(&self) -> AppResult<Option<DataLock>> {
        match lock_data_dir(&self.data) {
            Ok(lock) => Ok(Some(lock)),
            Err(err) if err.code == "locked" => Ok(None),
            Err(err) => Err(err),
        }
    }

    fn ask(&self, event: &Event) -> AppResult<Value> {
        let name = inbox::leave(&self.inbox, event)?;
        let path = self.inbox.join("out").join(&name);
        let since = Instant::now();
        while since.elapsed() < PATIENCE {
            match inbox::read(&path) {
                Ok(text) => {
                    fs::remove_file(&path)?;
                    return serde_json::from_str(&text).map_err(|e| AppError::new("io", e.to_string()));
                }
                Err(err) if err.kind() == io::ErrorKind::NotFound => std::thread::sleep(Duration::from_millis(50)),
                Err(err) => return Err(err.into()),
            }
        }
        // It is not to happen later, when nobody expects it any more.
        match fs::remove_file(self.inbox.join("in").join(&name)) {
            Err(err) if err.kind() != io::ErrorKind::NotFound => Err(err.into()),
            _ => Err(told(self.say("文档搭子没有回答，请看看它是不是卡住了。", "DocDazi does not answer. Is it stuck?"))),
        }
    }

    /// The folders open in the app when it was closed.
    fn folders(&self) -> AppResult<Vec<String>> {
        match inbox::read(&self.data.join("session.json")) {
            Ok(text) => Ok(folders(&serde_json::from_str(&text).map_err(|e| AppError::new("io", format!("session.json: {e}")))?)),
            Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(Vec::new()),
            Err(err) => Err(err.into()),
        }
    }

    fn open(&self, file: &str) -> AppResult<String> {
        let path = self.caller.path(file)?;
        pathkey::require_file(&path)?;
        let path = path.to_string_lossy().into_owned();
        let shown = self.caller.shown(&path);
        let elsewhere = || {
            let zh = format!("{shown} 不在文档搭子当前打开的文件夹里。请用户先打开那个文件夹。");
            told(if self.desk.lang == Lang::Zh { zh } else { format!("{shown} is not in the folder that is open in DocDazi. Ask the user to open that folder first.") })
        };
        let Some(lock) = self.hold()? else {
            let answer = self.ask(&Event::Open { path })?;
            return match answer["opened"].as_bool() {
                Some(true) => Ok(format!("{}{shown}", self.say("已在文档搭子里打开：", "Opened in DocDazi: "))),
                _ => Err(elsewhere()),
            };
        };
        if folder_of(&self.folders()?, &path).is_none() {
            return Err(elsewhere());
        }
        drop(lock);
        // Behind what the user is doing.
        launch(&self.desk.exe, &path).map_err(|e| AppError::io_at(e, &self.desk.exe))?;
        Ok(format!("{}{shown}", self.say("正在启动文档搭子并打开：", "Starting DocDazi to open ")))
    }

    fn changes(&self, folder: &str) -> AppResult<String> {
        let report = match self.hold()? {
            None => serde_json::from_value(self.ask(&Event::Changes { folder: folder.to_string() })?).map_err(|e| AppError::new("io", e.to_string()))?,
            Some(_lock) => {
                let prefs: Prefs = store::load_json(&self.data.join("prefs.json"))?;
                changes(&Seen::open(&self.data, follows_changes(&prefs)), &self.desk, &self.folders()?, folder)
            }
        };
        self.tell(&report)
    }

    fn tell(&self, report: &Report) -> AppResult<String> {
        if let Some(problem) = &report.problem {
            return Err(told(match problem.as_str() {
                "elsewhere" => self.say("这个文件夹没有在文档搭子里打开。请用户先打开它。", "This folder is not open in DocDazi. Ask the user to open it first."),
                "off" => self.say("用户关掉了“跟踪改动”。", "The user has switched off following changes."),
                other => return Err(told(other)),
            }));
        }
        if report.files.is_empty() {
            return Ok(self.say("没有用户还没看的改动。", "There are no changes the user has not looked at.").to_string());
        }
        let zh = self.desk.lang == Lang::Zh;
        let mut out = format!("{}\n", if zh { format!("用户还没看的改动，{} 个文件：", report.files.len()) } else { format!("Changes the user has not looked at, in {} file(s):", report.files.len()) });
        for file in &report.files {
            let what = match (file.state.as_str(), zh) {
                ("new", true) => "新文件".to_string(),
                ("new", false) => "new".into(),
                ("deleted", true) => "已删除".into(),
                ("deleted", false) => "deleted".into(),
                ("renamed", true) => format!("改名，原来是 {}", file.from.as_deref().unwrap_or("?")),
                ("renamed", false) => format!("renamed from {}", file.from.as_deref().unwrap_or("?")),
                _ if file.secret && zh => "改过（可能含密钥，不显示内容）".into(),
                _ if file.secret => "changed (it may hold keys, so nothing of it is shown)".into(),
                _ if !file.lines.is_empty() => {
                    let lines: Vec<String> = file.lines.iter().map(|&(start, end)| if start >= end { format!("{}{}", start.max(1), if zh { " 行后有删除" } else { " (removed after it)" }) } else if end == start + 1 { end.to_string() } else { format!("{}–{end}", start + 1) }).collect();
                    if zh { format!("改了 {} 处：第 {} 行", lines.len(), lines.join("、")).replace("删除 行", "删除") } else { format!("{} place(s), line {}", lines.len(), lines.join(", ")) }
                }
                (_, true) => "改过".into(),
                (_, false) => "changed".into(),
            };
            out += &format!("{}  {what}\n", self.caller.shown(&file.path));
        }
        Ok(out)
    }

    fn session(&self) -> AppResult<&str> {
        self.caller.session.as_deref().ok_or_else(|| told(self.say("认不出是哪个 AI 在运行这条命令。", "It cannot be told which AI runs this.")))
    }

    /// The remarks as they are with what was left for the app and not read yet.
    fn book(&self) -> AppResult<Book> {
        let mut book = Book::load(&self.inbox)?;
        for (name, event) in inbox::events(&self.inbox)? {
            book.take(&name, &event);
        }
        Ok(book)
    }

    fn comments(&self) -> AppResult<String> {
        let key = self.session()?;
        let book = self.book()?;
        let notes = book.pending(key);
        let Some(session) = inbox::sessions(&self.inbox)?.into_iter().find(|s| s.key == key).filter(|_| !notes.is_empty()) else {
            return Ok(self.say("没有交给你的意见。", "There are no remarks for you.").to_string());
        };
        // It has them now; what waits need not bring them again.
        let dir = inbox::session_dir(&self.inbox, key)?;
        for batch in notes.iter().filter_map(|note| note.batch.as_ref()) {
            match fs::rename(dir.join(format!("batch-{batch}.txt")), dir.join(format!("batch-{batch}.taken"))) {
                Err(err) if err.kind() != io::ErrorKind::NotFound => return Err(err.into()),
                _ => {}
            }
        }
        Ok(inbox::message(&notes, &session, self.desk.lang))
    }

    fn refused(&self, number: &str, why: &str) -> AppError {
        let zh = match why {
            "other" => format!("第 {number} 条是交给另一个 AI 的。"),
            _ => format!("没有交出过编号 {number} 的意见。"),
        };
        let en = match why {
            "other" => format!("Remark {number} was handed to another AI."),
            _ => format!("No remark {number} was handed on."),
        };
        told(if self.desk.lang == Lang::Zh { zh } else { en })
    }

    fn got(&self, numbers: &[&str]) -> AppResult<String> {
        let key = self.session()?;
        let mut book = self.book()?;
        for number in numbers {
            if let Some(why) = book.refuses(number, Some(key)) {
                return Err(self.refused(number, why));
            }
        }
        inbox::leave(&self.inbox, &Event::Got { notes: numbers.iter().map(|n| n.to_string()).collect(), session: Some(key.to_string()) })?;
        Ok(format!("{}{}", self.say("已确认收到：", "Confirmed: "), numbers.join(" ")))
    }

    fn reply(&self, number: &str, text: &str) -> AppResult<String> {
        let text = text.trim();
        if text.is_empty() {
            return Err(told(self.say("回复是空的。", "The answer is empty.")));
        }
        let key = self.session()?;
        let mut book = self.book()?;
        if let Some(why) = book.refuses(number, Some(key)) {
            return Err(self.refused(number, why));
        }
        let event = Event::Reply { note: number.to_string(), text: text.to_string(), session: Some(key.to_string()) };
        let name = inbox::leave(&self.inbox, &event)?;
        book.take(&name, &event);
        let left: Vec<String> = book.pending(key).iter().map(|note| note.number()).collect();
        let done = self.say("已回复。", "Answered.");
        Ok(if left.is_empty() { format!("{done}{}", self.say("交给你的都回复了。", " Nothing is left.")) } else { format!("{done}{}{}", self.say("还没回复：", " Still to answer: "), left.join(" ")) })
    }

    /// Writes down that this AI can be told, and gives the folder it is told in.
    fn enter(&self, id: String, title: String, cwd: Option<String>) -> AppResult<PathBuf> {
        let key = self.session()?.to_string();
        let dir = inbox::session_dir(&self.inbox, &key)?;
        let cwd = cwd.map_or_else(|| self.caller.cwd.clone(), |cwd| self.caller.wsl.as_ref().map_or(cwd.clone(), |wsl| wsl.to_windows(&cwd)));
        let command = connect::command(&self.caller)?;
        let now = inbox::now();
        // The same program as before, maybe with another conversation.
        let since = inbox::sessions(&self.inbox)?.into_iter().find(|s| s.key == key).map_or(now, |s| s.since);
        let session = Session { key, tool: self.caller.tool.clone(), id, title, cwd, command, wsl: self.caller.wsl.clone(), at: now, since };
        inbox::write(&dir.join("session.json"), &serde_json::to_vec(&session).expect("a session serializes"))?;
        Ok(dir)
    }

    /// What Claude Code runs when it starts and whenever it has done its work. Inside WSL the script does
    /// the waiting, in the folder it is told here.
    fn hook(&self) -> AppResult<String> {
        #[derive(Deserialize)]
        struct Input {
            session_id: String,
            cwd: String,
            #[serde(default)]
            session_title: Option<String>,
            #[serde(default)]
            source: Option<String>,
        }
        #[cfg(any(windows, target_os = "macos"))]
        if self.caller.wsl.is_none() && std::env::var("CLAUDE_CODE_ENTRYPOINT").is_ok_and(|entry| entry.starts_with("sdk")) {
            return Ok(String::new());
        }
        let mut text = String::new();
        io::stdin().read_to_string(&mut text)?;
        let input: Input = serde_json::from_str(&text).map_err(|e| AppError::invalid(format!("hook: {e}")))?;
        // In the middle of its work, and what waited goes on waiting.
        if input.source.as_deref() == Some("compact") {
            return Ok(String::new());
        }
        let dir = self.enter(input.session_id, input.session_title.unwrap_or_default(), Some(input.cwd))?;
        if self.caller.wsl.is_some() {
            return Ok(self.caller.shown(&dir.to_string_lossy()));
        }
        #[cfg(any(windows, target_os = "macos"))]
        if let Some(text) = native::wait(&dir)? {
            eprintln!("{text}");
            // This is what wakes Claude Code.
            std::process::exit(2);
        }
        Ok(String::new())
    }

    fn wait(&self) -> AppResult<String> {
        let dir = self.enter(String::new(), String::new(), None)?;
        if self.caller.wsl.is_some() {
            return Ok(self.caller.shown(&dir.to_string_lossy()));
        }
        #[cfg(any(windows, target_os = "macos"))]
        return Ok(native::wait(&dir)?.unwrap_or_default());
        #[cfg(not(any(windows, target_os = "macos")))]
        Err(told(self.say("这个系统上还不能等。", "Waiting does not work on this system yet.")))
    }
}

/// Starts the app to show a file.
fn launch(exe: &str, path: &str) -> io::Result<()> {
    #[cfg(target_os = "macos")]
    {
        let done = Command::new("/usr/bin/open").args(["-g", "-a", exe, path, "--args", "--background"]).output()?;
        return if done.status.success() { Ok(()) } else { Err(io::Error::other(String::from_utf8_lossy(&done.stderr).trim().to_string())) };
    }
    #[cfg(not(target_os = "macos"))]
    start(Command::new(exe).args(["--background", path]))
}

/// Starts a program that outlives this one. On Windows it would be given this one's own output as well,
/// and whoever reads that would wait for it to end.
fn start(program: &mut Command) -> io::Result<()> {
    use std::process::Stdio;
    #[cfg(windows)]
    {
        use std::os::windows::{io::AsRawHandle, process::CommandExt};
        use windows_sys::Win32::Foundation::{SetHandleInformation, HANDLE_FLAG_INHERIT};
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
        for handle in [io::stdin().as_raw_handle(), io::stdout().as_raw_handle(), io::stderr().as_raw_handle()] {
            // SAFETY: only a flag of a handle this process has; one that is not there is refused.
            unsafe { SetHandleInformation(handle, HANDLE_FLAG_INHERIT, 0) };
        }
        program.creation_flags(CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP);
    }
    // What ends the AI's own programs does not end it.
    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(program, 0);
    program.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn().map(drop)
}

/// The working folders of the windows.
pub fn folders(session: &SessionData) -> Vec<String> {
    session.windows.iter().filter_map(|w| Some(w.snapshot.rest.get("workspace")?.as_str()?.to_string())).collect()
}

/// The open folder this file is really in, whatever links lead there.
pub fn folder_of<'a>(folders: &'a [String], path: &str) -> Option<&'a String> {
    let path = fs::canonicalize(path).ok()?;
    folders.iter().find(|folder| fs::canonicalize(folder).is_ok_and(|folder| path.starts_with(folder)))
}

/// What the user has not looked at. Never any text of the files.
#[derive(Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Report {
    /// Why there is no answer.
    pub problem: Option<String>,
    pub files: Vec<Changed>,
}

#[derive(Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Changed {
    pub path: String,
    pub state: String,
    pub from: Option<String>,
    /// Lines from 0, the last not included.
    pub lines: Vec<(usize, usize)>,
    pub secret: bool,
}

pub fn changes(seen: &Seen, desk: &inbox::Desk, folders: &[String], asked: &str) -> Report {
    let problem = |text: String| Report { problem: Some(text), files: Vec::new() };
    let Some(names) = desk.names.as_ref().filter(|_| !folders.is_empty()) else { return problem("elsewhere".into()) };
    if !seen.is_on() {
        return problem("off".into());
    }
    let (Ok(asked), Ok(real)) = (pathkey::normalize(asked), fs::canonicalize(asked)) else { return problem("elsewhere".into()) };
    let mut found = Vec::new();
    let mut open = false;
    for folder in folders {
        let Ok(root) = fs::canonicalize(folder) else { continue };
        // The whole folder from inside or above it: an AI at the top of a project is asked about its documents.
        if !real.starts_with(&root) && !root.starts_with(&real) {
            continue;
        }
        open = true;
        match seen.unlooked(folder, names) {
            Ok(unlooked) => {
                let many = unlooked.files.len() > DETAILS;
                found.extend(unlooked.files.into_iter().map(|file| changed(seen, folder, file, many)));
            }
            Err(err) => return problem(err.to_string()),
        }
    }
    if !open {
        return problem(if asked.exists() { "elsewhere".into() } else { asked.display().to_string() });
    }
    Report { problem: None, files: found }
}

fn changed(seen: &Seen, folder: &str, file: Unseen, brief: bool) -> Changed {
    let secret = seen::is_secret(&file.path.replace('\\', "/"));
    let state = match file.state {
        State::New => "new",
        State::Deleted => "deleted",
        State::Renamed => "renamed",
        _ => "changed",
    };
    // Lines are only a help: without them the file is still named.
    let lines = match &file.hash {
        Some(hash) if state == "changed" && !secret && !brief => seen.compare(folder, &file.path, hash, None).map(|c| c.changes.iter().map(|c| (c.change.start, c.change.end)).collect()).unwrap_or_else(|err| {
            eprintln!("DocDazi: {}: {err}", file.path);
            Vec::new()
        }),
        _ => Vec::new(),
    };
    Changed { path: file.path, state: state.into(), from: file.from, lines, secret }
}

/// Waiting on Windows itself and on macOS; docdazi.sh does the same inside WSL.
#[cfg(any(windows, target_os = "macos"))]
mod native {
    use super::*;
    #[cfg(target_os = "macos")]
    use mac::{above, started, KIND};
    #[cfg(windows)]
    use win::{above, started, KIND};

    #[cfg(windows)]
    mod win {
        use std::collections::HashMap;
        use std::io;
        use windows_sys::Win32::Foundation::{CloseHandle, FILETIME, INVALID_HANDLE_VALUE};
        use windows_sys::Win32::System::Diagnostics::ToolHelp::{CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS};
        use windows_sys::Win32::System::Threading::{GetProcessTimes, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION};

        pub const KIND: &str = "win";
        const SHELLS: &[&str] = &["bash.exe", "sh.exe", "cmd.exe", "powershell.exe", "pwsh.exe", "zsh.exe", "dash.exe", "env.exe", "winpty.exe"];

        /// Each process with the one that started it and its program.
        fn processes() -> io::Result<HashMap<u32, (u32, String)>> {
            let mut found = HashMap::new();
            // SAFETY: the snapshot is closed below; the entry says its own size, as asked for.
            unsafe {
                let snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
                if snapshot == INVALID_HANDLE_VALUE {
                    return Err(io::Error::last_os_error());
                }
                let mut entry = PROCESSENTRY32W { dwSize: size_of::<PROCESSENTRY32W>() as u32, ..std::mem::zeroed() };
                let mut more = Process32FirstW(snapshot, &mut entry);
                while more != 0 {
                    let end = entry.szExeFile.iter().position(|&c| c == 0).unwrap_or(entry.szExeFile.len());
                    found.insert(entry.th32ProcessID, (entry.th32ParentProcessID, String::from_utf16_lossy(&entry.szExeFile[..end]).to_lowercase()));
                    more = Process32NextW(snapshot, &mut entry);
                }
                CloseHandle(snapshot);
            }
            Ok(found)
        }

        /// When a process started; none when it is gone. Numbers are used again, times are not.
        pub fn started(pid: u32) -> Option<u64> {
            // SAFETY: the handle is closed again, and the times are written into places of our own.
            unsafe {
                let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
                if process.is_null() {
                    return None;
                }
                let (mut start, mut end, mut kernel, mut user): (FILETIME, FILETIME, FILETIME, FILETIME) = std::mem::zeroed();
                let known = GetProcessTimes(process, &mut start, &mut end, &mut kernel, &mut user) != 0;
                CloseHandle(process);
                let ended = end.dwLowDateTime != 0 || end.dwHighDateTime != 0;
                (known && !ended).then_some((u64::from(start.dwHighDateTime) << 32) | u64::from(start.dwLowDateTime))
            }
        }

        /// The nearest program above this one that is not a shell.
        pub fn above() -> io::Result<Option<(u32, String)>> {
            let processes = processes()?;
            let mut pid = std::process::id();
            while let Some((parent, _)) = processes.get(&pid) {
                let Some((_, name)) = processes.get(parent) else { break };
                pid = *parent;
                if !SHELLS.contains(&name.as_str()) {
                    return Ok(Some((pid, name.clone())));
                }
            }
            Ok(None)
        }
    }

    #[cfg(target_os = "macos")]
    mod mac {
        use std::io;

        pub const KIND: &str = "mac";
        const SHELLS: &[&str] = &["sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "csh", "env"];

        /// `struct proc_bsdinfo` of <sys/proc_info.h>.
        #[repr(C)]
        #[derive(Clone, Copy, Default)]
        struct Info {
            flags: u32,
            status: u32,
            xstatus: u32,
            pid: u32,
            ppid: u32,
            users: [u32; 7],
            comm: [u8; 16],
            name: [u8; 32],
            files: u32,
            group: [u32; 4],
            nice: i32,
            start: [u64; 2],
        }
        const ALL: i32 = 3; // PROC_PIDTBSDINFO
        const ZOMBIE: u32 = 5; // SZOMB

        extern "C" {
            fn proc_pidinfo(pid: i32, flavor: i32, arg: u64, buffer: *mut std::ffi::c_void, size: i32) -> i32;
        }

        /// None when it is gone, or not ours to ask about.
        fn info(pid: u32) -> Option<Info> {
            let mut info = Info::default();
            let size = size_of::<Info>() as i32;
            // SAFETY: it writes no more than the size it is told, and says how much that was.
            let written = unsafe { proc_pidinfo(pid as i32, ALL, 0, (&raw mut info).cast(), size) };
            (written == size && info.status != ZOMBIE).then_some(info)
        }

        /// When a process started, in microseconds. Numbers are used again, times are not.
        pub fn started(pid: u32) -> Option<u64> {
            info(pid).map(|info| info.start[0] * 1_000_000 + info.start[1])
        }

        /// The nearest program above this one that is not a shell.
        pub fn above() -> io::Result<Option<(u32, String)>> {
            let mut pid = std::os::unix::process::parent_id();
            while let Some(info) = info(pid).filter(|_| pid > 1) {
                let name = if info.name[0] == 0 { &info.comm[..] } else { &info.name[..] };
                let end = name.iter().position(|&c| c == 0).unwrap_or(name.len());
                // A login shell has a dash before its name.
                let name = String::from_utf8_lossy(&name[..end]).trim_start_matches('-').to_lowercase();
                if !SHELLS.contains(&name.as_str()) {
                    return Ok(Some((pid, name)));
                }
                pid = info.ppid;
            }
            Ok(None)
        }
    }

    /// The nearest program above this one that is not a shell, as a session, and what it is called.
    pub fn ai() -> AppResult<(Option<String>, String)> {
        let Some((pid, name)) = above()? else { return Ok((None, String::new())) };
        let claude = std::env::var_os("CLAUDECODE").is_some() || name.contains("claude");
        let tool = if claude { "Claude Code" } else if name.contains("codex") { "Codex" } else { "AI" };
        Ok((started(pid).map(|at| format!("{KIND}-{pid}-{at}")), tool.into()))
    }

    fn alive(ai: &str) -> bool {
        let mut parts = ai.split('-').skip(1);
        let pid = parts.next().and_then(|pid| pid.parse().ok());
        pid.and_then(started).is_some_and(|at| parts.next() == Some(at.to_string().as_str()))
    }

    fn owns(dir: &Path, me: &str) -> bool {
        inbox::read(&dir.join("owner")).is_ok_and(|owner| owner.trim() == me)
    }

    fn gone(dir: &Path) -> AppResult<()> {
        match fs::remove_file(dir.join("beat")) {
            Err(err) if err.kind() != io::ErrorKind::NotFound => Err(err.into()),
            _ => Ok(()),
        }
    }

    /// Until something came. None: the AI is gone, or another one waits for it now.
    pub fn wait(dir: &Path) -> AppResult<Option<String>> {
        let me = std::process::id().to_string();
        let ai = dir.file_name().expect("a session has a name").to_string_lossy().into_owned();
        fs::write(dir.join("owner"), &me)?;
        for count in 0u64.. {
            if !alive(&ai) {
                gone(dir)?;
                break;
            }
            if !owns(dir, &me) {
                break;
            }
            for entry in fs::read_dir(dir)? {
                let path = entry?.path();
                let batch = path.extension().is_some_and(|e| e == "txt") && path.file_name().is_some_and(|n| n.to_string_lossy().starts_with("batch-"));
                let taken = path.with_extension("taken");
                if batch && fs::rename(&path, &taken).is_ok() {
                    // While it is at work nothing waits, but it is there.
                    start(Command::new(std::env::current_exe()?).arg("busy").args([dir.as_os_str(), me.as_ref(), ai.as_ref()]))?;
                    return Ok(Some(inbox::read(&taken)?));
                }
            }
            if count % 5 == 0 {
                fs::write(dir.join("beat"), "waiting")?;
            }
            std::thread::sleep(Duration::from_secs(1));
        }
        Ok(None)
    }

    pub fn busy(dir: &Path, me: &str, ai: &str) -> AppResult<()> {
        while owns(dir, me) {
            if !alive(ai) {
                return gone(dir);
            }
            fs::write(dir.join("beat"), "busy")?;
            std::thread::sleep(Duration::from_secs(5));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::folder::Names;
    use crate::inbox::{Desk, Inbox};
    use crate::place::Place;

    struct Room {
        dir: tempfile::TempDir,
        docs: PathBuf,
        inbox: Inbox,
    }

    /// The app was closed with `docs` open.
    fn room() -> Room {
        let dir = tempfile::tempdir().unwrap();
        let docs = dir.path().join("docs");
        for (name, text) in [("docs/a.md", "one\n\ntwo\n\nthree\n"), ("docs/.env", "KEY=old\n"), ("other.md", "x\n")] {
            inbox::write(&dir.path().join(name), text.as_bytes()).unwrap();
        }
        let data = dir.path().join("data");
        let inbox = Inbox::open(&data).unwrap();
        let list = |items: &[&str]| items.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        inbox.know(|desk| *desk = Desk { exe: "missing.exe".into(), lang: Lang::En, names: Some(Names { extensions: list(&["md"]), names: list(&[]), prefixes: list(&[".env"]), generated: list(&[]) }) }).unwrap();
        let snapshot = serde_json::json!({ "panes": [], "workspace": docs });
        fs::write(data.join("session.json"), serde_json::json!({ "windows": [{ "label": "doc-1", "seq": 1, "snapshot": snapshot }] }).to_string()).unwrap();
        Room { docs, dir, inbox }
    }

    impl Room {
        fn line(&self, session: &str) -> Line {
            let caller = Caller { cwd: self.docs.to_string_lossy().into_owned(), session: Some(session.into()), tool: "Claude Code".into(), ..Caller::default() };
            let data = self.dir.path().join("data");
            Line { inbox: inbox::root(&data), data, desk: self.inbox.desk(), caller }
        }

        fn runs(&self, session: &str, args: &[&str]) -> Result<String, String> {
            self.line(session).run(args.iter().map(|arg| arg.to_string()).collect()).map_err(|err| err.message)
        }
    }

    #[test]
    fn reaches_only_the_open_folder() {
        let room = room();
        let outside = room.dir.path().join("other.md").to_string_lossy().into_owned();
        for path in ["../other.md", outside.as_str()] {
            assert!(room.runs("s", &["open", path]).unwrap_err().contains("not in the folder"), "{path}");
        }
        // This one would be opened, by a program that is not there.
        assert!(room.runs("s", &["open", "a.md"]).unwrap_err().contains("missing.exe"));
        let elsewhere = room.dir.path().join("data").to_string_lossy().into_owned();
        assert!(room.runs("s", &["changes", &elsewhere]).unwrap_err().contains("not open"));
        assert!(room.runs("s", &["changes", "../nowhere"]).is_err());
    }

    #[test]
    fn changes_name_files_and_lines_but_no_text() {
        let room = room();
        assert!(room.runs("s", &["changes"]).unwrap().contains("no changes"));
        fs::write(room.docs.join("a.md"), "one\n\ntwo, longer\n\nthree\n").unwrap();
        fs::write(room.docs.join(".env"), "KEY=hush\n").unwrap();
        fs::write(room.docs.join("new.md"), "secretly new\n").unwrap();
        for folder in [".", ".."] {
            let told = room.runs("s", &["changes", folder]).unwrap();
            assert!(told.contains("a.md  1 place(s), line 3\n") && told.contains("new.md  new\n") && told.contains(".env  changed (it may hold keys"), "{told}");
            assert!(!told.contains("hush") && !told.contains("longer") && !told.contains("secretly"), "{told}");
        }
    }

    #[test]
    fn an_ai_gets_and_answers_what_was_handed_to_it() {
        let room = room();
        let one = room.line("one");
        one.enter("id".into(), String::new(), None).unwrap();
        let file = room.docs.join("a.md").to_string_lossy().into_owned();
        let write = |words: &&str| {
            room.inbox.begin(&file, "one\n\ntwo\n\nthree\n", Place { start: 2, end: 3, quote: "two".into(), ..Place::default() }).unwrap();
            room.inbox.add(words).unwrap().id
        };
        let ids: Vec<u32> = ["x", "y"].iter().map(write).collect();
        assert!(room.runs("one", &["comments"]).unwrap().contains("no remarks"));
        assert!(room.runs("one", &["reply", "1", "early"]).is_err());
        room.inbox.hand_over(&ids, "one", Lang::En).unwrap();
        assert!(room.runs("two", &["comments"]).unwrap().contains("no remarks"));
        assert!(room.runs("two", &["reply", "1", "me"]).unwrap_err().contains("another AI"));
        assert!(room.runs("one", &["comments"]).unwrap().contains(r#""user_comment":"y""#));
        assert!(room.inbox.overview().unwrap().untaken.is_empty(), "it does not come a second time by itself");
        assert_eq!(room.runs("one", &["comments", "--got", "1", "2"]).unwrap(), "Confirmed: 1 2");
        // What was said counts before the app has read it.
        assert_eq!(room.runs("one", &["reply", "1", "done"]).unwrap(), "Answered. Still to answer: 2");
        let left = room.runs("one", &["comments"]).unwrap();
        assert!(left.contains(r#""id":"2""#) && !left.contains(r#""id":"1""#));
        assert_eq!(room.runs("one", &["reply", "2", "done"]).unwrap(), "Answered. Nothing is left.");
        assert!(room.runs("one", &["reply", "2", "  "]).is_err());
        room.inbox.receive().unwrap();
        assert!(room.inbox.overview().unwrap().book.notes.iter().all(|note| note.state == inbox::State::Replied));
    }

    #[test]
    fn options_say_who_asks() {
        let mut args = ["--wsl", "U", "--mount", "/mnt/", "--cwd", "/mnt/d/w", "--home", "/home/x", "--session", "k", "open", "a b.md"].map(String::from).into_iter().peekable();
        let caller = caller(&mut args).unwrap();
        assert_eq!((caller.cwd.as_str(), caller.home.as_str(), caller.session.as_deref()), (r"D:\w", r"\\wsl.localhost\U\home\x", Some("k")));
        assert_eq!(args.collect::<Vec<_>>(), ["open", "a b.md"]);
        #[cfg(windows)]
        for (path, whole) in [("a.md", r"D:\w\a.md"), ("/mnt/c/a.md", r"C:\a.md"), ("/home/a.md", r"\\wsl.localhost\U\home\a.md"), ("../b/a.md", r"D:\b\a.md")] {
            assert_eq!(caller.path(path).unwrap().to_string_lossy(), whole);
        }
    }
}

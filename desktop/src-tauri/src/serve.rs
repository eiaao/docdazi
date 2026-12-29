//! `docdazi serve DATA [off]`: what the macOS app asks for. The app starts it, writes one request a line and reads
//! one answer a line; the commands and their fields are those of the Windows app (commands.rs). `off`: changes are
//! not followed. It ends when its input does, so never later than the app.
//!
//! `{"id":1,"command":"seen_size"}` → `{"id":1,"result":0}` or `{"id":1,"error":{"code":"io","message":"…"}}`
//!
//! It says by itself `{"event":"notes-changed"}`, and `{"event":"open","name":"…","path":"…","folder":"…"}` when an AI
//! wants a file shown in the window of that folder, which the app answers with `opened`.
//!
//! What notes something is done in the order it was asked for. The rest may take long and runs beside that; a list
//! of files is there for every request after it.

use crate::cli;
use crate::compare::Change;
use crate::connect;
use crate::ear;
use crate::error::{AppError, AppResult};
use crate::filter::{FileFilter, Lists};
use crate::folder::Names;
use crate::git_log::{self, Id, Turn, Turns};
use crate::inbox::{Event, Inbox, Lang, Note};
use crate::pathkey;
use crate::place::Place;
use crate::seen::{Asked, Based, Looked, Seen};
use crate::services::lock_data_dir;
use crate::session::{SessionData, Snapshot, WindowLayout};
use crate::store::{self, Prefs};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::{self, BufRead, Write};
use std::path::{Path, PathBuf};
use std::sync::mpsc::channel;
use std::sync::{Arc, Mutex};
use std::thread;

#[derive(Deserialize)]
struct Request {
    id: u64,
    #[serde(flatten)]
    command: Command,
}

#[derive(Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
enum Command {
    UnseenFiles { folder: String, names: Names },
    CompareSeen { folder: String, path: String, hash: String, text: Option<String> },
    /// Answers the step, for `undo_step`.
    MarkSeen { files: Vec<Looked> },
    /// Puts a place back, or one of its rows, in a file that is on screen as it is on disk.
    RestorePlace { #[serde(flatten)] asked: Asked, place: Change },
    /// Puts a whole file back that changed, is gone or has another name. One that is new the app moves to the Trash itself.
    RestoreFile { #[serde(flatten)] asked: Asked },
    /// Whether a file is still the one with this hash, before it is moved to the Trash.
    IsStill { path: String, hash: String },
    /// The app has moved it there. Answers the step; before that is taken back the app moves the file back.
    Removed { path: String, hash: String },
    UndoStep { step: u64 },
    SeenSize,
    ClearSeen,
    /// The setting. Switched on again it goes on from what was seen before.
    TrackChanges { on: bool },
    /// What names a file with these bytes, in base64.
    Hash { bytes: String },
    /// The app has written a file. `based`: the hash its document was read or saved with last; none when all of it was made in the app.
    Saved { path: String, based: Option<String>, bytes: String },
    /// The app has put a file there that no document holds: a picture, a copy, a page that was exported.
    Made { path: String },
    /// The working folders of the windows, whenever they change: what an AI may reach, now and while the app is closed.
    Folders { folders: Vec<String> },
    /// Whether a file an AI asked for is shown now.
    Opened { name: String, opened: bool },
    NotesOverview { lang: Lang },
    BeginNote { path: String, text: String, place: Place },
    KeepNoteDraft { words: String },
    DropNoteDraft,
    AddNote { words: String },
    // `id` is that of the request.
    EditNote { note: u32, words: String },
    AskAgain { note: u32, words: String },
    SolveNote { note: u32, solved: bool },
    RemoveNote { note: u32 },
    RestoreNote { note: Note },
    ChooseAi { folder: String, session: String },
    LocateNotes { path: String, text: String },
    HandOver { ids: Vec<u32>, to: String, lang: Lang },
    NotesAsText { ids: Vec<u32>, lang: Lang },
    NotesCopied { ids: Vec<u32> },
    HowToConnect,
    /// The files the app would show without a filter, in its order, for the requests below (filter.rs).
    ListFiles { list: String, version: u64, files: Vec<String> },
    ForgetFiles { list: String },
    FilterFiles { list: String, version: u64, filter: FileFilter },
    FindFiles { list: String, version: u64, filter: FileFilter, query: String, regex: bool },
    CountFiles { list: String, version: u64, filters: Vec<FileFilter> },
    /// Git history (git_log.rs), as commands.rs has it.
    GitRepository { turn: Turn, folder: String },
    GitLine { turn: Turn, folder: String, from: Option<Id>, path: Option<String>, count: usize },
    GitMerges { turn: Turn, folder: String, from: Id, until: Option<Id> },
    GitMerged { turn: Turn, folder: String, commit: Id, skip: usize, count: usize },
    GitSearch { turn: Turn, folder: String, from: Id, query: String, skip: usize, count: usize },
    /// `show`: with both versions of the file `path`, or of the first.
    GitCommit { turn: Turn, folder: String, commit: Option<Id>, #[serde(default)] show: bool, path: Option<String> },
    GitCompare { turn: Turn, folder: String, from: Id, to: Option<Id>, own: bool },
    GitFile { turn: Turn, folder: String, path: String, old: Option<Id>, new: Option<Id>, disk: bool },
    /// Answers in base64.
    GitBytes { turn: Turn, folder: String, object: Id },
    /// Whether it may replace a file, and that this one is not open, is for the app to see to.
    GitSaveVersion { folder: String, object: Id, to: String },
    GitStop { of: String },
}

struct Served {
    data: PathBuf,
    seen: Seen,
    inbox: Inbox,
    folders: Mutex<Vec<String>>,
    lists: Lists,
    turns: Turns,
}

impl Served {
    /// For the command line while the app is closed, where the Windows app leaves the same (session.rs).
    fn keep_folders(&self, folders: Vec<String>) -> AppResult<()> {
        let mut own = self.folders.lock().expect("folders");
        let windows = folders.iter().enumerate().map(|(at, folder)| {
            let rest = serde_json::Map::from_iter([("workspace".to_string(), Value::from(folder.clone()))]);
            WindowLayout { label: format!("doc-{}", at + 1), seq: 1, snapshot: Snapshot { panes: Vec::new(), rest } }
        });
        let path = self.data.join("session.json");
        store::save_json(&path, &SessionData { windows: windows.collect(), pending_opens: Vec::new() }).map_err(|e| AppError::io_at(e, path.display()))?;
        *own = folders;
        Ok(())
    }

    /// The setting, for the command line as well.
    fn keep_switch(&self, on: bool) -> AppResult<()> {
        let path = self.data.join("prefs.json");
        let mut prefs: Prefs = store::load_json(&path)?;
        if crate::services::follows_changes(&prefs) != on {
            prefs.values.insert("trackChanges".into(), on.into());
            store::save_json(&path, &prefs).map_err(|e| AppError::io_at(e, path.display()))?;
        }
        Ok(())
    }

    /// Takes in what came for the app, and answers what the command line asks.
    fn hear(self: &Arc<Self>) -> AppResult<ear::News> {
        for (name, event) in self.inbox.receive()? {
            let served = self.clone();
            // A look at a large folder does not hold up the rest.
            thread::spawn(move || {
                let folders = served.folders.lock().expect("folders").clone();
                let answer = match event {
                    Event::Open { path } => match cli::folder_of(&folders, &path) {
                        Some(folder) => return say(json!({ "event": "open", "name": name, "path": path, "folder": folder })),
                        None => json!({ "opened": false }),
                    },
                    Event::Changes { folder } => serde_json::to_value(cli::changes(&served.seen, &served.inbox.desk(), &folders, &folder)).expect("a report serializes"),
                    Event::Got { .. } | Event::Reply { .. } => Value::Null,
                };
                if let Err(err) = served.inbox.answer(&name, &answer) {
                    eprintln!("DocDazi: {name}: {err}");
                }
            });
        }
        ear::news(&self.inbox)
    }
}

fn tell() {
    say(json!({ "event": "notes-changed" }));
}

impl Command {
    fn notes(&self) -> bool {
        !matches!(
            self,
            Command::UnseenFiles { .. } | Command::CompareSeen { .. } | Command::IsStill { .. } | Command::SeenSize | Command::Hash { .. } | Command::NotesOverview { .. } | Command::LocateNotes { .. } | Command::NotesAsText { .. } | Command::HowToConnect
                | Command::FilterFiles { .. } | Command::FindFiles { .. } | Command::CountFiles { .. }
                | Command::GitRepository { .. } | Command::GitLine { .. } | Command::GitMerges { .. } | Command::GitMerged { .. } | Command::GitSearch { .. } | Command::GitCommit { .. }
                | Command::GitCompare { .. } | Command::GitFile { .. } | Command::GitBytes { .. } | Command::GitStop { .. }
        )
    }

    /// Done before the next request is read: that may already ask about the list.
    fn lists(&self) -> bool {
        matches!(self, Command::ListFiles { .. } | Command::ForgetFiles { .. })
    }

    fn run(self, served: &Served) -> AppResult<Value> {
        fn of(found: impl Serialize) -> AppResult<Value> {
            serde_json::to_value(found).map_err(|e| AppError::new("io", e.to_string()))
        }
        /// Every window is told when a remark changes.
        fn changed(found: AppResult<impl Serialize>) -> AppResult<Value> {
            let found = found?;
            tell();
            of(found)
        }
        let read = |bytes: String| STANDARD.decode(bytes).map_err(|e| AppError::invalid(e.to_string()));
        let at = |folder: String| pathkey::normalize(&folder);
        let Served { seen, inbox, lists, turns, .. } = served;
        match self {
            Command::UnseenFiles { folder, names } => {
                let found = seen.unlooked(&folder, &names)?;
                // For `docdazi changes` while the app is closed.
                inbox.know(|desk| desk.names = Some(names))?;
                of(found)
            }
            Command::CompareSeen { folder, path, hash, text } => of(seen.compare(&folder, &path, &hash, text.as_deref())?),
            Command::MarkSeen { files } => of(seen.see(files)?),
            // The app has kept the present text as a version before it asks (History.swift).
            Command::RestorePlace { asked, place } => of(seen.restore_place(&asked, &place, |_| Ok(()))?),
            Command::RestoreFile { asked } => {
                let restored = seen.restore_file(&asked, inbox, |_| Ok(()), |path| Err(AppError::invalid(format!("{} is new: the app moves it to the Trash", path.display()))))?;
                tell();
                of(restored)
            }
            Command::IsStill { path, hash } => of(seen.is_still(&pathkey::normalize(&path)?, &hash)?),
            Command::Removed { path, hash } => of(seen.removed(&pathkey::normalize(&path)?, &hash)),
            Command::UndoStep { step } => {
                let undone = seen.undo_step(step, inbox, |_| Ok(()))?;
                tell();
                of(undone)
            }
            Command::SeenSize => of(seen.size()?),
            Command::ClearSeen => of(seen.clear()?),
            Command::TrackChanges { on } => {
                served.keep_switch(on)?;
                seen.switch(on);
                of(())
            }
            Command::Hash { bytes } => of(crate::disk::hash(&read(bytes)?)),
            Command::Made { path } => of(seen.saving(&pathkey::normalize(&path)?, Based::Own, None, || Ok(()))?),
            Command::Saved { path, based, bytes } => of(seen.saved(&pathkey::normalize(&path)?, based.as_deref().map_or(Based::Own, Based::On), &read(bytes)?)),
            Command::Folders { folders } => of(served.keep_folders(folders)?),
            Command::Opened { name, opened } => of(inbox.answer(&name, &json!({ "opened": opened }))?),
            Command::NotesOverview { lang } => {
                inbox.know(|desk| desk.lang = lang)?;
                of(inbox.overview()?)
            }
            Command::BeginNote { path, text, place } => changed(inbox.begin(&path, &text, place)),
            Command::KeepNoteDraft { words } => of(inbox.keep_draft(Some(&words))?),
            Command::DropNoteDraft => changed(inbox.keep_draft(None)),
            Command::AddNote { words } => changed(inbox.add(&words)),
            Command::EditNote { note, words } => changed(inbox.edit(note, &words)),
            Command::AskAgain { note, words } => changed(inbox.more(note, &words)),
            Command::SolveNote { note, solved } => changed(inbox.solve(note, solved)),
            Command::RemoveNote { note } => changed(inbox.remove(note)),
            Command::RestoreNote { note } => changed(inbox.restore(note)),
            Command::ChooseAi { folder, session } => changed(inbox.choose(&folder, &session)),
            Command::LocateNotes { path, text } => of(inbox.locate(&path, &text)?),
            Command::HandOver { ids, to, lang } => changed(inbox.hand_over(&ids, &to, lang)),
            Command::NotesAsText { ids, lang } => of(inbox.clipboard(&ids, lang)?),
            Command::NotesCopied { ids } => changed(inbox.copied(&ids)),
            Command::HowToConnect => of(json!({ "command": format!("{} connect", connect::command(&cli::Caller::default())?), "stays": connect::stays()? })),
            Command::ListFiles { list, version, files } => of(lists.set(list, version, files)),
            Command::ForgetFiles { list } => of(lists.forget(&list)),
            Command::FilterFiles { list, version, filter } => of(lists.get(&list, version)?.filter(&filter)),
            Command::FindFiles { list, version, filter, query, regex } => of(lists.get(&list, version)?.find(&filter, &query, regex)),
            Command::CountFiles { list, version, filters } => of(lists.get(&list, version)?.count(&filters)),
            Command::GitRepository { turn, folder } => of(git_log::repository(turns, &turn, &at(folder)?)?),
            Command::GitLine { turn, folder, from, path, count } => of(git_log::line(turns, &turn, &at(folder)?, from.as_ref(), path.as_deref(), count)?),
            Command::GitMerges { turn, folder, from, until } => of(git_log::merges(turns, &turn, &at(folder)?, &from, until.as_ref())?),
            Command::GitMerged { turn, folder, commit, skip, count } => of(git_log::merged(turns, &turn, &at(folder)?, &commit, skip, count)?),
            Command::GitSearch { turn, folder, from, query, skip, count } => of(git_log::search(turns, &turn, &at(folder)?, &from, &query, skip, count)?),
            Command::GitCommit { turn, folder, commit, show, path } => of(git_log::commit(turns, &turn, &at(folder)?, commit.as_ref(), show, path.as_deref())?),
            Command::GitCompare { turn, folder, from, to, own } => of(git_log::compare(turns, &turn, &at(folder)?, &from, to.as_ref(), own)?),
            Command::GitFile { turn, folder, path, old, new, disk } => of(git_log::file(turns, &turn, &at(folder)?, &path, old.as_ref(), new.as_ref(), disk)?),
            Command::GitBytes { turn, folder, object } => of(STANDARD.encode(git_log::bytes(turns, &turn, &at(folder)?, &object)?)),
            Command::GitSaveVersion { folder, object, to } => {
                let to = pathkey::normalize(&to)?;
                of(seen.saving(&to, Based::Own, None, || git_log::save(&at(folder)?, &object, &to))?)
            }
            Command::GitStop { of: tab } => of(turns.stop(&tab)),
        }
    }
}

/// The app is gone when nobody reads: the end of the input says so too.
fn say(line: Value) {
    let _ = writeln!(io::stdout().lock(), "{line}");
}

fn answer(id: u64, result: AppResult<Value>) {
    say(match result {
        Ok(result) => json!({ "id": id, "result": result }),
        Err(error) => json!({ "id": id, "error": error }),
    });
}

/// What starts the app: what this program is inside of.
fn app() -> io::Result<String> {
    let exe = std::env::current_exe()?;
    let bundle = exe.ancestors().find(|path| path.extension().is_some_and(|e| e == "app"));
    Ok(bundle.unwrap_or(&exe).to_string_lossy().into_owned())
}

pub fn main(mut args: impl Iterator<Item = String>) -> i32 {
    let Some(data) = args.next().map(PathBuf::from) else {
        eprintln!("docdazi serve DATA [off]");
        return 2;
    };
    match serve(&data, args.next().as_deref() != Some("off")) {
        Ok(()) => 0,
        Err(err) => {
            // The app shows it.
            println!("{}", json!({ "error": err }));
            1
        }
    }
}

fn serve(data: &Path, on: bool) -> AppResult<()> {
    let _lock = lock_data_dir(data)?;
    // Until the app says which are open, those it had last: it decides itself what it can show.
    let last: SessionData = store::load_json(&data.join("session.json"))?;
    let served = Arc::new(Served { data: data.into(), seen: Seen::open(data, on), inbox: Inbox::open(data)?, folders: Mutex::new(cli::folders(&last)), lists: Lists::default(), turns: Turns::default() });
    served.keep_switch(on)?;
    let app = app()?;
    served.inbox.know(|desk| desk.exe = app)?;
    say(json!({ "ready": env!("CARGO_PKG_VERSION") }));
    let hears = served.clone();
    if let Err(err) = ear::listen(served.inbox.dir(), move || hears.hear(), tell) {
        eprintln!("DocDazi: inbox: {err}");
    }
    let (notes, waiting) = channel::<Request>();
    let noting = {
        let served = served.clone();
        thread::spawn(move || waiting.into_iter().for_each(|request| answer(request.id, request.command.run(&served))))
    };
    for line in io::stdin().lock().lines() {
        let request: Request = serde_json::from_str(&line?).map_err(|e| AppError::invalid(e.to_string()))?;
        if request.command.lists() {
            answer(request.id, request.command.run(&served));
        } else if request.command.notes() {
            notes.send(request).expect("the other end lives as long");
        } else {
            let served = served.clone();
            thread::spawn(move || answer(request.id, request.command.run(&served)));
        }
    }
    // The app wrote what it asked to note: that is still done, and nothing else waited for.
    drop(notes);
    noting.join().expect("a panic ends the program");
    Ok(())
}
